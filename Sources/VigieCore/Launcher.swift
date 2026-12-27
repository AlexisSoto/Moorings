import Darwin
import Foundation

public struct LaunchError: LocalizedError {
    public var message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Launcher {
    /// Apps launched on their own have a log each.
    public static func logURL(for worktree: String, target: String? = nil) -> URL {
        fileURL(for: worktree, target: target, suffix: ".log")
    }

    /// Log of the launch before the current one: what a crashed server said survives relaunching it.
    public static func previousLogURL(for worktree: String, target: String? = nil) -> URL {
        fileURL(for: worktree, target: target, suffix: ".previous.log")
    }

    /// Written by the server's shell when it exits: the only trace left once Vigie is no longer its parent.
    static func exitURL(for worktree: String, target: String? = nil) -> URL {
        fileURL(for: worktree, target: target, suffix: ".exit")
    }

    /// Exit code of the last launch; nil while it runs or when it was killed outright.
    public static func lastExitCode(for worktree: String, target: String? = nil) -> Int32? {
        (try? String(contentsOf: exitURL(for: worktree, target: target), encoding: .utf8))
            .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Whether a server died on its own. Exit by signal is not a failure: someone else (terminal, agent) stopped it.
    public static func isFailure(_ code: Int32) -> Bool { ![0, 130, 137, 143].contains(code) }

    /// The log written last for this worktree, whichever app it belongs to.
    public static func latestLog(for worktree: String, targets: [Target]) -> URL? {
        func date(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        return ([nil] + targets.map(\.name)).map { logURL(for: worktree, target: $0) }
            .compactMap { url in date(url).map { (url, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    private static func fileURL(for worktree: String, target: String?, suffix: String) -> URL {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Vigie")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = NSHomeDirectory() + "/"
        let name = (worktree.hasPrefix(home) ? String(worktree.dropFirst(home.count)) : worktree)
            .split(separator: "/").joined(separator: "_")
        return folder.appendingPathComponent(name + (target.map { "@" + $0 } ?? "") + suffix)
    }

    public static func lastLogLines(for worktree: String, target: String? = nil, count: Int = 6) -> String {
        lastLines(of: logURL(for: worktree, target: target), count: count)
    }

    public static func lastLines(of log: URL, count: Int = 6) -> String {
        guard let file = try? FileHandle(forReadingFrom: log), let end = try? file.seekToEnd() else { return "" }
        defer { try? file.close() }
        let length = UInt64(max(8192, count * 400))
        try? file.seek(toOffset: end > length ? end - length : 0)
        let data = (try? file.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .suffix(count).joined(separator: "\n")
    }

    /// Explains why a server exited. The port is only looked at now: two servers can share a number when one listens on
    /// 127.0.0.1 and the other on ::1, so a holder is a clue, not a reason to refuse launching.
    public static func failure(code: Int32, _ project: Project, target: Target?, worktree: String) -> String {
        let needed = target.map { Set($0.ports) } ?? Set([project.port].compactMap { $0 })
        let holders = ProcessSnapshot.current().procs.values.filter { !needed.isDisjoint(with: $0.ports) }.map {
            "Port \($0.ports.filter(needed.contains).map(String.init).joined(separator: ", ")) déjà pris par « \(($0.cwd as NSString).lastPathComponent) » (\($0.name), pid \($0.pid))."
        }
        return (["Arrêté (code \(code))."] + holders + [lastLogLines(for: worktree, target: target?.name)])
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Serve

    /// Servers of the project that launching `target` (nil: the whole project) replaces: the ones holding a port it
    /// needs. Other ports of the project (an agent's tests, a preview, another app) are left alone.
    public static func replaced(by target: Target?, of project: Project, among servers: [DevServer]) -> [DevServer] {
        let needed = target.map { Set($0.ports) } ?? project.reservedPorts
        return servers.filter { server in
            guard server.ports.isEmpty else { return !needed.isDisjoint(with: server.ports) }
            // Still starting: its ports are not known yet.
            return !needed.isEmpty && server.origin == .vigie
                && (target == nil || server.target == nil || server.target == target?.name)
        }
    }

    /// The server of an agent still at work that launching `target` would stop.
    /// - Parameter restarted: the one being restarted, whose own case is already settled.
    public static func obstacle(
        to target: Target?, of project: Project, among servers: [DevServer], restarting restarted: DevServer? = nil
    ) -> DevServer? {
        replaced(by: target, of: project, among: servers).first { $0.needsConfirmation && $0.id != restarted?.id }
    }

    /// Serves `worktree`, replacing the servers in the way only once it is ready to run: a failed install leaves the
    /// current one up.
    /// - Parameter reinstall: runs `install` even though `node_modules` is there (see `Dependencies.areStale`).
    /// - Returns: pid to pass to `waitForExit`.
    public static func serve(
        _ project: Project, target: Target? = nil, worktree: Worktree, checkouts: [String], reinstall: Bool = false
    ) async throws -> Int32 {
        let log = logURL(for: worktree.path, target: target?.name)
        let command = target?.command ?? project.command
        let previous = previousLogURL(for: worktree.path, target: target?.name)
        if FileManager.default.fileExists(atPath: log.path) {
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: log, to: previous)
        }
        try Data("▶ \(worktree.name) (\(worktree.branch)) — \(command)\n".utf8).write(to: log)
        try await prepare(project, worktree: worktree, log: log, reinstall: reinstall)

        let servers = Detector.servers(in: .current(), worktrees: checkouts, scanRoots: [])
        for server in replaced(by: target, of: project, among: servers) { try await stop(server) }
        var markers = [ProcessSnapshot.marker: worktree.path]
        markers[ProcessSnapshot.targetMarker] = target?.name
        let exit = exitURL(for: worktree.path, target: target?.name)
        try? FileManager.default.removeItem(at: exit)
        markers[exitVariable] = exit.path
        return try spawn("trap 'echo $? > \"$\(exitVariable)\"' EXIT\n" + useNvmrc + command, in: worktree.path, log: log, markers: markers)
    }

    private static let exitVariable = "SERVER_BAR_EXIT"
    private static let useNvmrc = "if [ -f .nvmrc ] && type nvm >/dev/null 2>&1; then nvm use >/dev/null; fi\n"

    /// Gives a worktree the ignored files it lacks (`.env`, certificates).
    public static func link(_ project: Project, into worktree: Worktree) throws {
        let files = FileManager.default
        let main = project.root
        guard worktree.path != main else { return }
        for link in project.links ?? [] {
            let source = main + "/" + link
            let target = worktree.path + "/" + link
            // attributesOfItem does not follow links: a dangling one counts as present and is not replaced.
            guard files.fileExists(atPath: source), (try? files.attributesOfItem(atPath: target)) == nil,
                  files.fileExists(atPath: (target as NSString).deletingLastPathComponent) else { continue }
            // An untracked link would end up in an agent's `git add -A`.
            guard Git.isIgnored(link, in: worktree.path) else {
                throw LaunchError(message: "« \(link) » manque dans \(worktree.name) et n'y est pas ignoré par git : lien non créé pour qu'un agent ne le commite pas. Mets la branche à jour ou ajoute-le à .git/info/exclude.")
            }
            try files.createSymbolicLink(atPath: target, withDestinationPath: source)
        }
    }

    private static func prepare(_ project: Project, worktree: Worktree, log: URL, reinstall: Bool) async throws {
        try link(project, into: worktree)
        let files = FileManager.default
        let modules = worktree.path + "/node_modules"
        // Left by a failed install, whose half-filled node_modules would otherwise pass for a complete one.
        let incomplete = modules + "/.serverbar-incomplete"
        if let install = project.install, reinstall || !files.fileExists(atPath: modules) || files.fileExists(atPath: incomplete) {
            let status = await waitForExit(try spawn(useNvmrc + install, in: worktree.path, log: log, markers: [:]))
            if status == 0 {
                try? files.removeItem(atPath: incomplete)
                Dependencies.recordInstall(in: worktree.path)
            }
            guard status == 0 else {
                files.createFile(atPath: incomplete, contents: nil)
                throw LaunchError(message: "« \(install) » a échoué (code \(status)).\n" + lastLines(of: log))
            }
        }
    }

    /// Runs through the user's login shell, the only place nvm and PATH are set up, in its own session so that the
    /// server outlives Vigie. The environment starts clean: nothing leaks from whatever launched the app.
    private static func spawn(_ command: String, in directory: String, log: URL, markers: [String: String]) throws -> Int32 {
        let user = getpwuid(getuid()).pointee
        let shell = String(cString: user.pw_shell)
        var env = [
            "HOME": String(cString: user.pw_dir), "USER": String(cString: user.pw_name),
            "LOGNAME": String(cString: user.pw_name), "SHELL": shell,
            "PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
            "LANG": "fr_FR.UTF-8", "TERM": "dumb", "NO_COLOR": "1"
        ]
        env.merge(markers) { $1 }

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

        let arguments: [String] = [shell, "-ilc", command]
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
