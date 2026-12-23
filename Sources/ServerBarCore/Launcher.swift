import Darwin
import Foundation

public struct LaunchError: LocalizedError {
    public var message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Launcher {
    public static func logURL(for worktree: String) -> URL {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ServerBar")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = NSHomeDirectory() + "/"
        let name = (worktree.hasPrefix(home) ? String(worktree.dropFirst(home.count)) : worktree)
            .split(separator: "/").joined(separator: "_")
        return folder.appendingPathComponent(name + ".log")
    }

    public static func lastLogLines(for worktree: String, count: Int = 6) -> String {
        guard let data = try? Data(contentsOf: logURL(for: worktree)) else { return "" }
        return String(decoding: data.suffix(8192), as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .suffix(count).joined(separator: "\n")
    }

    // MARK: Serve

    /// Serves `worktree`. On a fixed-port project, whatever checkout holds the port is stopped, but only once this one
    /// is ready to run: a failed install leaves the current server up.
    /// - Returns: pid to pass to `waitForExit`.
    public static func serve(_ project: Project, worktree: Worktree, checkouts: [String]) async throws -> Int32 {
        let log = logURL(for: worktree.path)
        try Data("▶ \(worktree.name) (\(worktree.branch)) — \(project.command)\n".utf8).write(to: log)
        try await prepare(project, worktree: worktree, log: log)

        if let port = project.port {
            let servers = Detector.servers(in: .current(), worktrees: checkouts, scanRoots: [])
            // Other ports of the project (an agent's tests, a preview) are left alone.
            for server in servers where server.ports.contains(port) || (server.ports.isEmpty && server.origin == .serverBar) {
                try await stop(server)
            }
            if let holder = ProcessSnapshot.current().procs.values.first(where: { $0.ports.contains(port) }) {
                throw LaunchError(message: "Port \(port) occupé par « \(holder.name) » (pid \(holder.pid)), hors de ce projet.")
            }
        }
        return try spawn(project.command, in: worktree.path, log: log, marked: true)
    }

    private static func prepare(_ project: Project, worktree: Worktree, log: URL) async throws {
        let files = FileManager.default
        let main = project.root
        if worktree.path != main {
            for link in project.links ?? [] {
                let source = main + "/" + link
                let target = worktree.path + "/" + link
                // attributesOfItem does not follow links: a dangling one counts as present and is not replaced.
                guard files.fileExists(atPath: source), (try? files.attributesOfItem(atPath: target)) == nil else { continue }
                // An untracked link would end up in an agent's `git add -A`.
                guard Git.isIgnored(link, in: worktree.path) else {
                    throw LaunchError(message: "« \(link) » manque dans \(worktree.name) et n'y est pas ignoré par git : lien non créé pour qu'un agent ne le commite pas. Mets la branche à jour ou ajoute-le à .git/info/exclude.")
                }
                try files.createSymbolicLink(atPath: target, withDestinationPath: source)
            }
        }
        if let install = project.install, !files.fileExists(atPath: worktree.path + "/node_modules") {
            let status = await waitForExit(try spawn(install, in: worktree.path, log: log, marked: false))
            guard status == 0 else {
                throw LaunchError(message: "« \(install) » a échoué (code \(status)).\n" + lastLogLines(for: worktree.path))
            }
        }
    }

    /// Runs through the user's login shell, the only place nvm and PATH are set up, in its own session so that the
    /// server outlives ServerBar. The environment starts clean: nothing leaks from whatever launched the app.
    private static func spawn(_ command: String, in directory: String, log: URL, marked: Bool) throws -> Int32 {
        let user = getpwuid(getuid()).pointee
        let shell = String(cString: user.pw_shell)
        var env = [
            "HOME": String(cString: user.pw_dir), "USER": String(cString: user.pw_name),
            "LOGNAME": String(cString: user.pw_name), "SHELL": shell,
            "PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
            "LANG": "fr_FR.UTF-8", "TERM": "dumb", "NO_COLOR": "1"
        ]
        if marked { env[ProcessSnapshot.marker] = directory }
        let useNvmrc = "if [ -f .nvmrc ] && type nvm >/dev/null 2>&1; then nvm use >/dev/null; fi\n"

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addchdir_np(&actions, directory)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let arguments: [String] = [shell, "-ilc", useNvmrc + command]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { (argv + envp).forEach { free($0) } }

        var pid: Int32 = 0
        let status = posix_spawn(&pid, shell, &actions, &attributes, &argv, &envp)
        guard status == 0 else { throw LaunchError(message: "Lancement impossible : \(String(cString: strerror(status)))") }
        return pid
    }

    /// Exit code, or 128 + signal as a shell reports it.
    public static func waitForExit(_ pid: Int32) async -> Int32 {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                let signal = status & 0x7f
                continuation.resume(returning: signal == 0 ? (status >> 8) & 0xff : 128 + signal)
            }
        }
    }

    // MARK: Stop

    /// Stops exactly this server's process tree. Never signals a process group: agents share theirs with the editor.
    public static func stop(_ server: DevServer) async throws {
        let snapshot = ProcessSnapshot.current()
        guard snapshot.isAlive(server.root) else { return }
        let targets = snapshot.tree(of: server.root.pid).filter { !Detector.isProtected($0) }
        send(SIGTERM, to: targets)
        if await waitUntilGone(targets, seconds: 5) { return }
        send(SIGKILL, to: targets)
        guard await waitUntilGone(targets, seconds: 2) else {
            throw LaunchError(message: "Le serveur (pid \(server.root.pid)) refuse de s'arrêter.")
        }
    }

    private static func isAlive(_ proc: Proc) -> Bool {
        guard let info = ProcessSnapshot.basicInfo(proc.pid), info.pbi_status != UInt32(SZOMB) else { return false }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6) == proc.start
    }

    private static func send(_ signal: Int32, to targets: [Proc]) {
        for proc in targets where isAlive(proc) { kill(proc.pid, signal) }
    }

    private static func waitUntilGone(_ targets: [Proc], seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while targets.contains(where: isAlive) {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return true
    }
}
