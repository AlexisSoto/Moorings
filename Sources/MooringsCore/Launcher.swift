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

    /// Written by the server's shell when it exits: the only trace left once Moorings is no longer its parent.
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
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Moorings")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = NSHomeDirectory() + "/"
        let name = (worktree.hasPrefix(home) ? String(worktree.dropFirst(home.count)) : worktree) + (target.map { "@" + $0 } ?? "")
        return folder.appendingPathComponent(name.split(separator: "/").joined(separator: "_") + suffix)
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
        let needed = target.map { Set($0.ports) } ?? Set([project.port(in: worktree)].compactMap { $0 })
        let holders = ProcessSnapshot.current().procs.values.filter { !needed.isDisjoint(with: $0.ports) }.map {
            tr("Port \($0.ports.filter(needed.contains).map(String.init).joined(separator: ", ")) déjà pris par « \(($0.cwd as NSString).lastPathComponent) » (\($0.name), pid \(String($0.pid))).")
        }
        return ([tr("Arrêté (code \(code)).")] + holders + [lastLogLines(for: worktree, target: target?.name)])
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Serve

    /// Servers of the project that launching `target` (nil: the whole project) replaces: the ones holding a port it
    /// needs, and what was launched along with them. Other ports of the project (an agent's tests, a preview, another app)
    /// are left alone.
    /// - Parameter checkout: where it is to run; nil when it is not known yet.
    public static func replaced(
        by target: Target?, of project: Project, in checkout: String?, among servers: [DevServer]
    ) -> [DevServer] {
        let hasOwnPort = target == nil && project.hasPortPerWorktree
        let needed = target.map { Set($0.ports) } ?? checkout.map { project.running(in: $0).reservedPorts }
            ?? (hasOwnPort ? Set(project.ports ?? []) : project.reservedPorts)
        // The project itself has no reason to take the port of a command of its own.
        let isCommand = target?.isCommand == true
        let found = servers.filter { server in
            // The same thing in the same place: a worker has no port to be told by.
            if checkout != nil, server.origin == .moorings, server.worktree == checkout, server.target == target?.name { return true }
            guard !server.isUp else { return !needed.isDisjoint(with: server.ports) }
            // Still starting: its ports are not known yet.
            return !needed.isEmpty && server.origin == .moorings && (!hasOwnPort || server.worktree == checkout)
                && (target == nil || server.target == nil && !isCommand || server.target == target?.name)
        }
        return target == nil ? withCompanions(found, of: project, among: servers) : found
    }

    /// `stopped`, and the commands launched along with the project in the worktrees it stops running from.
    public static func withCompanions(_ stopped: [DevServer], of project: Project, among servers: [DevServer]) -> [DevServer] {
        let names = Set(project.companions.map(\.name))
        let (leaving, staying) = (Set(stopped.map(\.id)), servers.filter { $0.runs(nil, of: project, among: []) })
        let left = Set(stopped.filter { $0.runs(nil, of: project, among: []) }.compactMap(\.worktree))
            // Another one still runs the project there.
            .subtracting(staying.filter { !leaving.contains($0.id) }.compactMap(\.worktree))
        return stopped + servers.filter { server in
            guard server.origin == .moorings, let worktree = server.worktree, let name = server.target else { return false }
            return left.contains(worktree) && names.contains(name) && !leaving.contains(server.id)
        }
    }

    /// The commands still to launch along with the project. They never replace anything: one whose port is taken, or that
    /// has a port and already runs from another worktree, is shared.
    public static func companions(of project: Project, in worktree: Worktree, checkouts: [String]) -> [Target] {
        guard !project.companions.isEmpty else { return [] }
        return missing(of: project, in: worktree.path, among: Detector.servers(in: .current(), worktrees: checkouts, scanRoots: []))
    }

    static func missing(of project: Project, in worktree: String, among servers: [DevServer]) -> [Target] {
        project.companions.filter { companion in
            !servers.contains {
                !Set(companion.ports).isDisjoint(with: $0.ports)
                    || $0.target == companion.name && ($0.worktree == worktree || !companion.isWorker)
            }
        }
    }

    /// The server of an agent still at work that launching `target` would stop.
    /// - Parameter restarted: the one being restarted, whose own case is already settled.
    public static func obstacle(
        to target: Target?, of project: Project, in checkout: String, among servers: [DevServer],
        restarting restarted: DevServer? = nil
    ) -> DevServer? {
        replaced(by: target, of: project, in: checkout, among: servers).first { $0.needsConfirmation && $0.id != restarted?.id }
    }

    /// Serves `worktree`, replacing the servers in the way only once it is ready to run: a failed install leaves the
    /// current one up.
    /// - Parameters:
    ///   - reinstall: runs `install` even though it was done already (see `Dependencies.areStale`).
    ///   - replaces: false for a companion, launched next to a project whose ports are not known yet.
    /// - Returns: pid to pass to `waitForExit`.
    public static func serve(
        _ project: Project, target: Target? = nil, worktree: Worktree, checkouts: [String], reinstall: Bool = false,
        replaces: Bool = true
    ) async throws -> Int32 {
        let log = logURL(for: worktree.path, target: target?.name)
        let project = project.running(in: worktree.path)
        let command = target?.command ?? project.command
        let previous = previousLogURL(for: worktree.path, target: target?.name)
        if FileManager.default.fileExists(atPath: log.path) {
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: log, to: previous)
        }
        try Data("▶ \(worktree.name) (\(worktree.branchLabel)) — \(command)\n".utf8).write(to: log)
        try await prepare(project, worktree: worktree, log: log, reinstall: reinstall)

        if replaces {
            let servers = Detector.servers(in: .current(), worktrees: checkouts, scanRoots: [])
            try await stop(replaced(by: target, of: project, in: worktree.path, among: servers))
        }
        var markers = [ProcessSnapshot.marker: worktree.path]
        markers[ProcessSnapshot.targetMarker] = target?.name
        if target == nil, project.hasPortPerWorktree { markers["PORT"] = project.port.map(String.init) }
        if target?.isWorker == true { markers[ProcessSnapshot.workerMarker] = "1" }
        if target?.isCommand == true, let port = target?.ports.first { markers[ProcessSnapshot.portMarker] = String(port) }
        let exit = exitURL(for: worktree.path, target: target?.name)
        try? FileManager.default.removeItem(at: exit)
        markers[exitVariable] = exit.path
        return try spawn("trap 'echo $? > \"$\(exitVariable)\"' EXIT\n" + command, of: project, in: worktree.path, log: log, markers: markers)
    }

    private static let exitVariable = "SERVER_BAR_EXIT"

    /// Gives a worktree the ignored files it lacks (`.env`, certificates).
    public static func link(_ project: Project, into worktree: Worktree) throws {
        let files = FileManager.default
        let main = project.root
        guard worktree.path != main else { return }
        for link in (project.links ?? []).filter(Paths.staysInside) {
            let source = main + "/" + link
            let target = worktree.path + "/" + link
            // attributesOfItem does not follow links: a dangling one counts as present and is not replaced.
            guard files.fileExists(atPath: source), (try? files.attributesOfItem(atPath: target)) == nil,
                  files.fileExists(atPath: (target as NSString).deletingLastPathComponent) else { continue }
            // An untracked link would end up in an agent's `git add -A`.
            guard Git.isIgnored(link, in: worktree.path) else {
                throw LaunchError(message: tr("« \(link) » manque dans \(worktree.name) et n'y est pas ignoré par git : lien non créé pour qu'un agent ne le commite pas. Mets la branche à jour ou ajoute-le à .git/info/exclude."))
            }
            try files.createSymbolicLink(atPath: target, withDestinationPath: source)
        }
    }

    private static func prepare(_ project: Project, worktree: Worktree, log: URL, reinstall: Bool) async throws {
        try link(project, into: worktree)
        if let subfolder = project.subfolder, !FileManager.default.fileExists(atPath: project.workplace(in: worktree.path)) {
            throw LaunchError(message: tr("Le dossier « \(subfolder) » n'existe pas dans \(worktree.name)."))
        }
        guard let install = project.install, reinstall || Dependencies.areMissing(project, in: worktree.path) else { return }
        let status = await waitForExit(try spawn(install, of: project, in: worktree.path, log: log, markers: [:]))
        guard status == 0 else {
            Dependencies.failed(project, in: worktree.path)
            throw LaunchError(message: tr("« \(install) » a échoué (code \(status)).") + "\n" + lastLines(of: log))
        }
        Dependencies.installed(project, in: worktree.path)
    }

    /// Runs through the user's login shell, in its own session so that the server outlives Moorings.
    private static func spawn(
        _ command: String, of project: Project, in checkout: String, log: URL, markers: [String: String]
    ) throws -> Int32 {
        let directory = project.workplace(in: checkout)
        let usesNvmrc = Paths.ancestors(of: directory, upTo: checkout)
            .contains { FileManager.default.fileExists(atPath: $0 + "/.nvmrc") }
        let shell = LoginShell()
        let env = shell.environment.merging([
            "PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
            "LANG": LoginShell.language(), "NO_COLOR": "1"
        ]) { $1 }.merging(markers) { $1 }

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

        let arguments = [shell.path] + shell.arguments(command, usesNvmrc: usesNvmrc)
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { (argv + envp).forEach { free($0) } }

        var pid: Int32 = 0
        let status = posix_spawn(&pid, shell.path, &actions, &attributes, &argv, &envp)
        guard status == 0 else { throw LaunchError(message: tr("Lancement impossible : \(String(cString: strerror(status)))")) }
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

    /// All at once: each may take its time. The first failure is thrown once all have been asked.
    public static func stop(_ servers: [DevServer]) async throws {
        let failure = await withTaskGroup(of: Error?.self) { group in
            for server in servers {
                group.addTask { do { try await stop(server); return nil } catch { return error } }
            }
            return await group.reduce(nil) { $0 ?? $1 }
        }
        if let failure { throw failure }
    }

    /// Stops exactly this server's process tree. Never signals a process group: agents share theirs with the editor.
    public static func stop(_ server: DevServer) async throws {
        let snapshot = ProcessSnapshot.current()
        guard snapshot.isAlive(server.root) else { return }
        let targets = snapshot.tree(of: server.root.pid).filter { !Detector.isProtected($0) }
        send(SIGTERM, to: targets)
        // Killed before its containers have stopped, compose would leave them running.
        let runsContainers = targets.contains(where: Detector.isContainerClient)
        if await waitUntilGone(targets, seconds: runsContainers ? 15 : 5) { return }
        send(SIGKILL, to: targets)
        guard await waitUntilGone(targets, seconds: 2) else {
            throw LaunchError(message: tr("Le serveur (pid \(String(server.root.pid))) refuse de s'arrêter."))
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
