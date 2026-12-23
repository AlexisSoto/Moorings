import ServerBarCore
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    struct Confirmation {
        var message: String
        var button: String
        var action: () -> Void
        /// Second way to go on, next to "Annuler".
        var alternative: (button: String, action: () -> Void)?
    }

    /// What was launched, kept across restarts of the app.
    struct Launch: Hashable, Codable {
        var worktree: String
        var target: String?
    }

    /// What a server consumes, rounded so that the menu is not redrawn for nothing.
    struct Load: Equatable {
        var memory: UInt64
        /// Percentage of one core; nil until two readings.
        var processor: Int?
    }

    /// Something the search field can launch or open.
    struct Choice: Identifiable {
        var project: Project
        var worktree: Worktree
        var target: Target?
        var server: DevServer?
        var id: String { [project.path, worktree.path, target?.name ?? ""].joined(separator: "\n") }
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
    /// Server id → what it consumes, read while the menu is open.
    @Published private(set) var loads: [String: Load] = [:]
    /// Project path → last launch from this app, the one a click repeats.
    @Published private(set) var lastLaunches = Stored.lastLaunches
    /// Servers that were running when the Mac restarted.
    @Published private(set) var restorable: [Launch] = []
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    var isMenuOpen = false {
        didSet { if isMenuOpen && !oldValue { Task { await refresh(git: true) } } }
    }
    /// Shows the menu, for a question asked while it is closed.
    var openMenu: () -> Void = {}
    var openSettings: (_ project: String?) -> Void = { _ in }
    /// Nil outside of the menu bar app: a command line must neither notify nor touch what the app remembers.
    private var notifier: Notifier?

    /// Processes launched by this app instance, watched to report a crash.
    private var watched: [Int32: Launch] = [:]
    /// Watched processes stopped on purpose.
    private var stopped: Set<Int32> = []
    /// Every process launched by this app instance: `watch` reports their exit, not `noticeCrashes`.
    private var launched: Set<Int32> = []
    /// Ids of the servers being stopped on purpose.
    private var expected: Set<String> = []
    /// Launched servers that do not listen yet, by pid.
    private var awaited: [Int32: Launch] = [:]
    private var readings: [String: (date: Date, cpuTime: Double)] = [:]
    /// Unlike the other messages in `configError`, this one goes away once the file is fixed.
    private var isConfigUnreadable = false
    private var lastGitRefresh = Date.distantPast

    func startPolling() {
        // macOS refuses notifications to a bare binary, as `swift run` starts.
        if Bundle.main.bundleIdentifier != nil { notifier = Notifier(self) }
        if Stored.bootSession != Stored.currentBootSession { restorable = Stored.running }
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
        let isMeasuring = isMenuOpen
        let (found, usages) = await Task.detached {
            let snapshot = ProcessSnapshot.current()
            let servers = Detector.servers(in: snapshot, worktrees: paths, scanRoots: roots.map(Paths.real))
            let usages = isMeasuring ? servers.map { ($0.id, Usage.read(snapshot.tree(of: $0.root.pid))) } : []
            return (servers, Dictionary(uniqueKeysWithValues: usages))
        }.value
        let previous = servers
        publish(found, to: \.servers)
        if isMeasuring { measure(usages) }
        noticeReady()
        noticeCrashes(since: previous)
        remember()
        if Date().timeIntervalSince(now) > 20 { now = Date() }
    }

    /// Assigning a @Published property redraws the whole menu even when nothing changed.
    private func publish<T: Equatable>(_ value: T, to property: ReferenceWritableKeyPath<AppModel, T>) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    private func measure(_ usages: [String: Usage]) {
        let date = Date()
        publish(Dictionary(uniqueKeysWithValues: usages.map { id, usage in
            let step: UInt64 = usage.memory > 1_000_000_000 ? 100_000_000 : 10_000_000
            var load = Load(memory: (usage.memory + step / 2) / step * step)
            if let last = readings[id], date.timeIntervalSince(last.date) > 0.5 {
                let share = max(0, usage.cpuTime - last.cpuTime) / date.timeIntervalSince(last.date)
                load.processor = Int((share * 20).rounded()) * 5
            } else {
                load.processor = loads[id]?.processor
            }
            return (id, load)
        }), to: \.loads)
        readings = usages.mapValues { (date, $0.cpuTime) }
    }

    private func noticeReady() {
        for (pid, launch) in awaited {
            guard let server = servers.first(where: { $0.root.pid == pid && !$0.ports.isEmpty }) else { continue }
            awaited[pid] = nil
            guard !isMenuOpen, let (project, worktree) = owner(of: launch.worktree),
                  let url = url(of: server, port: Format.mainPort(server, project), project: project) else { continue }
            notifier?.ready(launch, title: title(project, launch.target), worktree: worktree.name, url: url)
        }
    }

    /// Servers launched before this app instance started are not its children: what their shell wrote tells how they ended.
    private func noticeCrashes(since previous: [DevServer]) {
        let alive = Set(servers.map(\.id))
        for server in previous where !alive.contains(server.id) {
            guard expected.remove(server.id) == nil, server.origin == .serverBar, !launched.contains(server.root.pid),
                  let worktree = server.worktree, let (project, _) = owner(of: worktree),
                  let code = Launcher.lastExitCode(for: worktree, target: server.target), Launcher.isFailure(code)
            else { continue }
            crashed(code, project, targets[project.path]?.first { $0.name == server.target }, worktree)
        }
    }

    private func crashed(_ code: Int32, _ project: Project, _ target: Target?, _ worktree: String) {
        errors[worktree] = Launcher.failure(code: code, project, target: target, worktree: worktree)
        guard !isMenuOpen else { return }
        let last = Launcher.lastLogLines(for: worktree, target: target?.name, count: 2)
        notifier?.crashed(
            Launch(worktree: worktree, target: target?.name), title: title(project, target?.name),
            detail: last.isEmpty ? "Arrêté avec le code \(code)" : last)
    }

    private func title(_ project: Project, _ target: String?) -> String {
        project.name + (target.map { " · " + $0 } ?? "")
    }

    /// Keeps the list of running servers for the next restart of the Mac.
    private func remember() {
        guard notifier != nil, !isConfigUnreadable else { return }
        if !restorable.isEmpty {
            // Until the user decides, the list from before the restart is kept, minus what is back or can no longer be.
            publish(restorable.filter { launch in
                guard let choice = choice(launch) else { return false }
                return !isRunning(choice.target, in: choice.worktree, of: choice.project)
                    && replaced(by: choice.target, of: choice.project).isEmpty
            }, to: \.restorable)
        }
        guard restorable.isEmpty else { return }
        Stored.running = servers.compactMap { server in
            guard server.origin == .serverBar, let worktree = server.worktree else { return nil }
            return Launch(worktree: worktree, target: server.target)
        }
        Stored.bootSession = Stored.currentBootSession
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

    var orphans: [DevServer] { servers.filter(\.isOrphan) }

    private func owner(of worktree: String) -> (Project, Worktree)? {
        for project in config.followed {
            if let found = worktrees[project.path]?.first(where: { $0.path == worktree }) { return (project, found) }
        }
        return nil
    }

    /// What a click on the project's button launches: the last choice, unless it already runs or is gone.
    func lastChoice(of project: Project) -> Choice? {
        guard let last = lastLaunches[project.path].flatMap(choice), last.project.path == project.path,
              !isRunning(last.target, in: last.worktree, of: project) else { return nil }
        return last
    }

    /// Nil when the worktree or the app no longer exists.
    private func choice(_ launch: Launch) -> Choice? {
        guard let (project, worktree) = owner(of: launch.worktree) else { return nil }
        let target = targets[project.path]?.first { $0.name == launch.target }
        guard launch.target == nil || target != nil else { return nil }
        return Choice(project: project, worktree: worktree, target: target)
    }

    /// Everything that can be launched or opened and matches every word, last launches first.
    func choices(matching search: String) -> [Choice] {
        let words = search.split(separator: " ")
        let all = config.followed.flatMap { project in
            (worktrees[project.path] ?? []).flatMap { worktree in
                ([nil] + (targets[project.path] ?? []).map(Optional.some)).map { target in
                    Choice(project: project, worktree: worktree, target: target,
                           server: server(of: target, in: worktree, project))
                }
            }
        }
        let found = all.filter { choice in
            let text = [choice.project.name, choice.target?.name ?? "", choice.worktree.name, choice.worktree.branch]
                .joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        func isLast(_ choice: Choice) -> Bool {
            lastLaunches[choice.project.path] == Launch(worktree: choice.worktree.path, target: choice.target?.name)
        }
        return Array((found.filter(isLast) + found.filter { !isLast($0) }).prefix(12))
    }

    private func server(of target: Target?, in worktree: Worktree, _ project: Project) -> DevServer? {
        guard isRunning(target, in: worktree, of: project) else { return nil }
        return servers.first { server in
            guard server.worktree == worktree.path, !server.ports.isEmpty else { return false }
            guard let target else { return self.target(of: server, project) == nil }
            return server.target == target.name || server.apps.values.contains(target.name)
        }
    }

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

    func pick(_ choice: Choice) {
        guard let server = choice.server else {
            if !isBusy(choice.project) { serve(choice.worktree, target: choice.target, of: choice.project) }
            return
        }
        let port = choice.target.flatMap { target in server.ports.first { server.apps[$0] == target.name } }
        open(server, port: port ?? Format.mainPort(server, choice.project), project: choice.project)
    }

    /// Repeats a launch from a notification.
    func relaunch(_ launch: Launch) {
        guard let choice = choice(launch) else { return }
        errors[launch.worktree] = nil
        serve(choice.worktree, target: choice.target, of: choice.project)
    }

    /// One after the other: two apps of the same worktree must not install it at the same time.
    func restoreSession() {
        let launches = restorable
        restorable = []
        Task {
            for launch in launches {
                guard let choice = choice(launch) else { continue }
                await start(choice.target, choice.worktree, of: choice.project, stopping: [], "préparation…")?.value
            }
        }
    }

    func forgetSession() {
        restorable = []
        remember()
    }

    func stopOrphans() {
        for (key, servers) in Dictionary(grouping: orphans, by: { $0.worktree ?? $0.id }) {
            run(key, "arrêt…") {
                try await self.expectingExit(of: servers) { for server in servers { try await Launcher.stop(server) } }
            }
        }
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
            let go: @MainActor (Bool) -> Void = { reinstall in
                self.start(target, worktree, of: project, stopping: stopping, first: first, reinstall: reinstall, label)
            }
            guard project.install != nil, Dependencies.areStale(in: worktree.path) else { return go(false) }
            let isUsed = servers.contains { $0.worktree == worktree.path && $0.id != first?.id }
            ask(project.path, Confirmation(
                message: "Les dépendances de « \(worktree.name) » ont changé depuis la dernière installation."
                    + (isUsed ? " Un serveur y tourne : réinstaller peut le perturber." : ""),
                button: "Réinstaller et lancer", action: { go(true) },
                alternative: ("Lancer sans", { go(false) })))
        }
    }

    @discardableResult
    private func start(
        _ target: Target?, _ worktree: Worktree, of project: Project, stopping: [DevServer], first: DevServer? = nil,
        reinstall: Bool = false, _ label: String
    ) -> Task<Void, Never>? {
        notifier?.requestPermission()
        lastLaunches[project.path] = Launch(worktree: worktree.path, target: target?.name)
        Stored.lastLaunches = lastLaunches
        return run(worktree.path, reinstall ? "installation…" : label) {
            let paths = (self.worktrees[project.path] ?? []).map(\.path)
            let pid = try await self.expectingExit(of: stopping) {
                if let first { try await Launcher.stop(first) }
                return try await Launcher.serve(
                    project, target: target, worktree: worktree, checkouts: paths, reinstall: reinstall)
            }
            self.watch(pid, project, target, worktree.path)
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
        ask(section, Confirmation(
            message: "Le serveur de « \(name) » a été lancé par un agent Claude encore actif. L'arrêter peut interrompre ses tests.",
            button: button, action: action))
    }

    private func ask(_ section: String, _ confirmation: Confirmation) {
        confirmations[section] = confirmation
        if !isMenuOpen { openMenu() }
    }

    @discardableResult
    private func run(_ key: String, _ label: String, _ work: @escaping () async throws -> Void) -> Task<Void, Never>? {
        guard busy[key] == nil else { return nil }
        busy[key] = label
        errors[key] = nil
        return Task {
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
        let ids = Set(servers.map(\.id))
        expected.formUnion(ids)
        do {
            return try await Task.detached { try await work() }.value
        } catch {
            // The current server may have been kept: its next exit counts again.
            stopped.subtract(pids)
            expected.subtract(ids)
            throw error
        }
    }

    /// Reports a server that dies on its own.
    private func watch(_ pid: Int32, _ project: Project, _ target: Target?, _ worktree: String) {
        watched[pid] = Launch(worktree: worktree, target: target?.name)
        launched.insert(pid)
        awaited[pid] = watched[pid]
        Task {
            let code = await Launcher.waitForExit(pid)
            watched[pid] = nil
            awaited[pid] = nil
            if stopped.remove(pid) == nil && Launcher.isFailure(code) { crashed(code, project, target, worktree) }
            await refresh()
        }
    }

    func url(of server: DevServer, port: Int, project: Project?) -> URL? {
        // The custom address is the main server's; an agent's test server on another port has no reason to answer there.
        let custom = project.flatMap { $0.port == nil || $0.port == port ? $0.url(port: port) : nil }
        return custom ?? URL(string: "http://localhost:\(port)")
    }

    func open(_ server: DevServer, port: Int, project: Project?) {
        if let url = url(of: server, port: port, project: project) { NSWorkspace.shared.open(url) }
    }

    /// The log written last for this worktree.
    func latestLog(of worktree: String, project: Project) -> URL? {
        Launcher.latestLog(for: worktree, targets: targets[project.path] ?? [])
    }

    /// The one before `latestLog`: what a server said before it was relaunched.
    func previousLog(of worktree: String, project: Project) -> URL? {
        ([nil] + (targets[project.path] ?? []).map(\.name))
            .first { Launcher.logURL(for: worktree, target: $0) == latestLog(of: worktree, project: project) }
            .map { Launcher.previousLogURL(for: worktree, target: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    func openLog(_ log: URL?) {
        guard let log else { return }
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
        move(from: [index], to: offset > 0 ? index + offset + 1 : index + offset)
    }

    /// Positions among the followed projects, as a list's `onMove` gives them.
    func move(from: IndexSet, to: Int) {
        var followed = config.followed
        followed.move(fromOffsets: from, toOffset: to)
        edit { config in
            let known = Set(followed.map(\.path))
            config.projects = followed.compactMap { project in config.projects.first { $0.path == project.path } }
                + config.projects.filter { !known.contains($0.path) }
        }
    }

    func update(_ project: Project) {
        edit { config in
            guard let index = config.projects.firstIndex(where: { $0.path == project.path }) else { return }
            config.projects[index] = project
        }
    }

    func setScanRoots(_ roots: [String]) {
        edit { $0.scanRoots = roots }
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

    func revealConfig() {
        if !FileManager.default.fileExists(atPath: Config.fileURL.path) { try? config.save() }
        NSWorkspace.shared.activateFileViewerSelecting([Config.fileURL])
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
