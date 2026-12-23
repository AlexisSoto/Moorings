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
    @Published private(set) var servers: [DevServer] = []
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
    /// Worktree → process launched by this app instance, watched to report a crash.
    private var watched: [String: Int32] = [:]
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
        let projects = config.projects
        if git || projects.contains(where: { worktrees[$0.path] == nil }) {
            lastGitRefresh = Date()
            publish(await Task.detached { await Self.readWorktrees(projects) }.value, to: \.worktrees)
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

    /// The server that launching another worktree would replace.
    func portHolder(of project: Project) -> DevServer? {
        guard let port = project.port else { return nil }
        return servers(of: project).first { $0.ports.contains(port) }
    }

    // MARK: Actions

    func serve(_ worktree: Worktree, of project: Project) {
        let holder = portHolder(of: project)
        confirmIfNeeded(holder, section: project.path, button: "Basculer") { [self] in
            run(worktree.path, "préparation…") {
                let paths = (self.worktrees[project.path] ?? []).map(\.path)
                let pid = try await self.expectingExit(of: project.port == nil ? [] : paths) {
                    try await Launcher.serve(project, worktree: worktree, checkouts: paths)
                }
                self.watch(pid, worktree.path)
            }
        }
    }

    func stop(_ server: DevServer, section: String) {
        confirmIfNeeded(server, section: section, button: "Arrêter") { [self] in
            run(server.worktree ?? server.id, "arrêt…") {
                try await self.expectingExit(of: [server.worktree].compactMap { $0 }) { try await Launcher.stop(server) }
            }
        }
    }

    func restart(_ server: DevServer, _ worktree: Worktree, of project: Project) {
        confirmIfNeeded(server, section: project.path, button: "Redémarrer") { [self] in
            run(worktree.path, "redémarrage…") {
                let paths = (self.worktrees[project.path] ?? []).map(\.path)
                let pid = try await self.expectingExit(of: project.port == nil ? [worktree.path] : paths) {
                    try await Launcher.stop(server)
                    return try await Launcher.serve(project, worktree: worktree, checkouts: paths)
                }
                self.watch(pid, worktree.path)
            }
        }
    }

    private func confirmIfNeeded(
        _ server: DevServer?, section: String, button: String, _ action: @escaping () -> Void
    ) {
        guard let server, server.needsConfirmation else { return action() }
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

    /// Runs `work` off the main thread; servers of `paths` that stop meanwhile are not reported as crashed.
    private func expectingExit<T: Sendable>(
        of paths: [String], _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let pids = Set(paths.compactMap { watched[$0] })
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
    private func watch(_ pid: Int32, _ worktree: String) {
        watched[worktree] = pid
        Task {
            let code = await Launcher.waitForExit(pid)
            if watched[worktree] == pid { watched[worktree] = nil }
            if stopped.remove(pid) == nil && ![0, 130, 137, 143].contains(code) {
                errors[worktree] = "Arrêté (code \(code)).\n" + Launcher.lastLogLines(for: worktree)
            }
            await refresh()
        }
    }

    func open(_ server: DevServer, port: Int, project: Project?) {
        guard let url = project?.url(port: port) ?? URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    func openLog(of worktree: String) {
        NSWorkspace.shared.open(
            [Launcher.logURL(for: worktree)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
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

    func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Ajouter"
        panel.message = "Dossier principal du projet (ses worktrees sont trouvés automatiquement)"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { addProject(at: url.path) }
    }

    func addProject(at folder: String) {
        guard !isConfigUnreadable else { return }
        configError = nil
        let main = Git.worktrees(of: Paths.real(folder)).first?.path ?? folder
        guard let project = Project.detect(at: main) ?? Project.detect(at: folder) else {
            configError = "Aucun script dev/start dans \((folder as NSString).lastPathComponent). Ajoute-le à la main dans la config."
            return
        }
        guard !config.projects.contains(where: { $0.root == project.root }) else { return }
        config.projects.append(project)
        do { try config.save() } catch { configError = error.localizedDescription }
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
