import AppKit
import ServerBarCore
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    struct Confirmation {
        var message: String
        var button: String
        var action: () -> Void
    }

    @Published private(set) var config = Config()
    @Published var configError: String?
    @Published private(set) var worktrees: [String: [Worktree]] = [:]
    /// Project path → apps that can be launched on their own.
    @Published private(set) var targets: [String: [Target]] = [:]
    @Published private(set) var servers: [DevServer] = []
    /// Repositories offered by the follow page.
    @Published private(set) var candidates: [Candidate] = []
    /// Worktree or server id → what is being done to it.
    @Published private(set) var busy: [String: String] = [:]
    /// Same keys as `busy`.
    @Published var errors: [String: String] = [:]
    /// Project path (or "" for other servers) → question shown in its section.
    @Published var confirmations: [String: Confirmation] = [:]
    @Published private(set) var now = Date()
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    var isMenuOpen = false {
        didSet { if isMenuOpen && !oldValue { Task { await refresh(git: true) } } }
    }
    private struct Launch: Hashable {
        var worktree: String
        var target: String?
    }
    /// Processes launched by this app instance, watched to report a crash.
    private var watched: [Int32: Launch] = [:]
    /// Watched processes stopped on purpose.
    private var stopped: Set<Int32> = []
    /// Unlike the other messages in `configError`, this one goes away once the file is fixed.
    private var isConfigUnreadable = false
    private var lastGitRefresh = Date.distantPast

    func startPolling() {
        Task {
            while true {
                await refresh(git: isMenuOpen && Date().timeIntervalSince(lastGitRefresh) > 15)
                let isWaiting = !busy.isEmpty || servers.contains { $0.ports.isEmpty }
                try? await Task.sleep(for: .seconds(isWaiting ? 0.7 : isMenuOpen ? 2 : 8))
            }
        }
    }

    func refresh(git: Bool = false) async {
        do {
            publish(try Config.load(), to: \.config)
            if isConfigUnreadable { configError = nil }
            isConfigUnreadable = false
        } catch {
            isConfigUnreadable = true
            publish("Config illisible : \(error.localizedDescription)", to: \.configError)
        }
        let projects = config.followed
        if git || projects.contains(where: { worktrees[$0.path] == nil }) {
            lastGitRefresh = Date()
            publish(await Task.detached { await Self.readWorktrees(projects) }.value, to: \.worktrees)
            publish(await Task.detached {
                Dictionary(projects.map { ($0.path, Discovery.targets(of: $0.root)) }) { first, _ in first }
            }.value, to: \.targets)
        }
        let paths = projects.flatMap { worktrees[$0.path] ?? [] }.map(\.path)
        let roots = config.scanRoots
        publish(await Task.detached {
            Detector.servers(in: .current(), worktrees: paths, scanRoots: roots.map(Paths.real))
        }.value, to: \.servers)
        if Date().timeIntervalSince(now) > 20 { now = Date() }
    }

    /// Assigning a @Published property redraws the whole menu even when nothing changed.
    private func publish<T: Equatable>(_ value: T, to property: ReferenceWritableKeyPath<AppModel, T>) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    nonisolated private static func readWorktrees(_ projects: [Project]) async -> [String: [Worktree]] {
        await withTaskGroup(of: (String, Worktree).self) { group in
            for project in projects {
                for worktree in Git.worktrees(of: project.root) {
                    group.addTask { (project.path, Git.details(worktree)) }
                }
            }
            var result: [String: [Worktree]] = [:]
            for await (path, worktree) in group { result[path, default: []].append(worktree) }
            // Main checkout first, then the ones agents touched last.
            return result.mapValues {
                $0.sorted {
                    $0.isMain != $1.isMain ? $0.isMain
                        : ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
                }
            }
        }
    }

    // MARK: Reading

    func servers(of project: Project) -> [DevServer] {
        let paths = Set((worktrees[project.path] ?? []).map(\.path))
        return servers.filter { $0.worktree.map(paths.contains) ?? false }
    }

    var otherServers: [DevServer] { servers.filter { $0.worktree == nil } }

    func isBusy(_ project: Project) -> Bool {
        (worktrees[project.path] ?? []).contains { busy[$0.path] != nil }
    }

    /// What launching `target` (nil: the whole project) would stop.
    func replaced(by target: Target?, of project: Project) -> [DevServer] {
        Launcher.replaced(by: target, of: project, among: servers(of: project))
    }

    /// What `server` runs: the app it was launched for, or the only one listening (an agent's `pnpm --filter`).
    func target(of server: DevServer, _ project: Project) -> Target? {
        let apps = Set(server.apps.values)
        let name = server.target ?? (server.origin != .serverBar && apps.count == 1 ? apps.first : nil)
        return targets[project.path]?.first { $0.name == name }
    }

    /// Side servers (tests, preview) on other ports do not count.
    func isRunning(_ target: Target?, in worktree: Worktree, of project: Project) -> Bool {
        servers.contains { server in
            guard server.worktree == worktree.path else { return false }
            if let target { return server.target == target.name || server.apps.values.contains(target.name) }
            guard self.target(of: server, project) == nil else { return false }
            let ports = project.reservedPorts
            return server.ports.isEmpty || ports.isEmpty || !ports.isDisjoint(with: server.ports)
        }
    }

    // MARK: Actions

    func serve(_ worktree: Worktree, target: Target? = nil, of project: Project) {
        launch(target, worktree, of: project, stopping: replaced(by: target, of: project), button: "Basculer", "préparation…")
    }

    func restart(_ server: DevServer, _ worktree: Worktree, of project: Project) {
        let target = target(of: server, project)
        let others = replaced(by: target, of: project).filter { $0.id != server.id }
        launch(target, worktree, of: project, stopping: [server] + others, first: server, button: "Redémarrer", "redémarrage…")
    }

    private func launch(
        _ target: Target?, _ worktree: Worktree, of project: Project, stopping: [DevServer], first: DevServer? = nil,
        button: String, _ label: String
    ) {
        confirmIfNeeded(stopping, section: project.path, button: button) { [self] in
            run(worktree.path, label) {
                let paths = (self.worktrees[project.path] ?? []).map(\.path)
                let pid = try await self.expectingExit(of: stopping) {
                    if let first { try await Launcher.stop(first) }
                    return try await Launcher.serve(project, target: target, worktree: worktree, checkouts: paths)
                }
                self.watch(pid, project, target, worktree.path)
            }
        }
    }

    func stop(_ server: DevServer, section: String) {
        confirmIfNeeded([server], section: section, button: "Arrêter") { [self] in
            run(server.worktree ?? server.id, "arrêt…") {
                try await self.expectingExit(of: [server]) { try await Launcher.stop(server) }
            }
        }
    }

    private func confirmIfNeeded(
        _ servers: [DevServer], section: String, button: String, _ action: @escaping () -> Void
    ) {
        guard let server = servers.first(where: \.needsConfirmation) else { return action() }
        let name = server.worktree.map { ($0 as NSString).lastPathComponent } ?? Format.title(of: server)
        confirmations[section] = Confirmation(
            message: "Le serveur de « \(name) » a été lancé par un agent Claude encore actif. L'arrêter peut interrompre ses tests.",
            button: button, action: action)
    }

    private func run(_ key: String, _ label: String, _ work: @escaping () async throws -> Void) {
        guard busy[key] == nil else { return }
        busy[key] = label
        errors[key] = nil
        Task {
            do { try await work() } catch { errors[key] = error.localizedDescription }
            await refresh()
            busy[key] = nil
        }
    }

    /// Runs `work` off the main thread; `servers` that stop meanwhile are not reported as crashed.
    private func expectingExit<T: Sendable>(
        of servers: [DevServer], _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let launches = Set(servers.compactMap { server in server.worktree.map { Launch(worktree: $0, target: server.target) } })
        let pids = Set(watched.filter { launches.contains($0.value) }.keys)
        stopped.formUnion(pids)
        do {
            return try await Task.detached { try await work() }.value
        } catch {
            // The current server may have been kept: its next exit counts again.
            stopped.subtract(pids)
            throw error
        }
    }

    /// Reports a server that dies on its own. Exit by signal is not a failure: someone else (terminal, agent) stopped it.
    private func watch(_ pid: Int32, _ project: Project, _ target: Target?, _ worktree: String) {
        watched[pid] = Launch(worktree: worktree, target: target?.name)
        Task {
            let code = await Launcher.waitForExit(pid)
            watched[pid] = nil
            if stopped.remove(pid) == nil && ![0, 130, 137, 143].contains(code) {
                errors[worktree] = Launcher.failure(code: code, project, target: target, worktree: worktree)
            }
            await refresh()
        }
    }

    func open(_ server: DevServer, port: Int, project: Project?) {
        // The custom address is the main server's; an agent's test server on another port has no reason to answer there.
        let custom = project.flatMap { $0.port == nil || $0.port == port ? $0.url(port: port) : nil }
        guard let url = custom ?? URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The log of `target`, by default the last one written for this worktree.
    func openLog(of worktree: String, project: Project, target: String?? = .none) {
        let logs = target.map { [Launcher.logURL(for: worktree, target: $0)] }
            ?? ([nil] + (targets[project.path] ?? []).map(\.name)).map { Launcher.logURL(for: worktree, target: $0) }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        guard let log = logs.max(by: { date($0) < date($1) }) else { return }
        NSWorkspace.shared.open(
            [log], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
            configuration: NSWorkspace.OpenConfiguration())
    }

    func openInEditor(_ path: String) {
        let folder = URL(fileURLWithPath: path)
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") {
            NSWorkspace.shared.open([folder], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    // MARK: Config

    func loadCandidates() async {
        let roots = config.scanRoots
        publish(await Task.detached { Discovery.candidates(in: roots, snapshot: .current()) }.value, to: \.candidates)
    }

    func isFollowed(_ candidate: Candidate) -> Bool {
        config.followed.contains { $0.root == candidate.project.path }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Suivre"
        panel.message = "Dossier du projet (ses worktrees sont trouvés automatiquement)"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { follow(url.path) }
    }

    func follow(_ folder: String) {
        edit { try $0.follow(folder) }
    }

    /// Its servers keep running and move to "Autres serveurs".
    func unfollow(_ path: String) {
        edit { $0.unfollow(path) }
    }

    func canMove(_ project: Project, by offset: Int) -> Bool {
        guard let index = config.followed.firstIndex(of: project) else { return false }
        return config.followed.indices.contains(index + offset)
    }

    func move(_ project: Project, by offset: Int) {
        guard canMove(project, by: offset), let index = config.followed.firstIndex(of: project) else { return }
        let neighbour = config.followed[index + offset]
        edit { config in
            guard let from = config.projects.firstIndex(of: project),
                  let to = config.projects.firstIndex(of: neighbour) else { return }
            config.projects.insert(config.projects.remove(at: from), at: to)
        }
    }

    private func edit(_ change: (inout Config) throws -> Void) {
        guard !isConfigUnreadable else { return }
        configError = nil
        do {
            // The file may have been edited since the last read.
            var edited = try Config.load()
            try change(&edited)
            try edited.save()
            publish(edited, to: \.config)
        } catch {
            configError = error.localizedDescription
        }
        Task { await refresh(git: true) }
    }

    func openConfig() {
        if !FileManager.default.fileExists(atPath: Config.fileURL.path) { try? config.save() }
        NSWorkspace.shared.open(Config.fileURL)
    }

    func toggleOpenAtLogin() {
        do {
            if opensAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            configError = "Ouverture au login : \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
