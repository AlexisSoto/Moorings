import ServiceManagement
import SwiftUI
import MooringsCore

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
        /// Worth a restart.
        var isHigh: Bool { memory >= 3_000_000_000 || (processor ?? 0) >= 150 }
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
    /// Project path → what else its servers run from.
    @Published private(set) var annexes: [String: [Annex]] = [:]
    /// Project path → what agents did on each feature, read for the activity page.
    @Published private(set) var features: [String: [Feature]] = [:]
    /// Worktree path → whether it can be removed, read for the activity page.
    @Published private(set) var cleanups: [String: Cleanup] = [:]
    /// Agent sessions running now, on any project.
    @Published private(set) var agents: [LiveSession] = []
    private var agentsReadAt = Date()
    /// Ids of the ones that finished or need their user, who has not gone back to them.
    @Published var calling: Set<String> = []
    /// Among them, the ones that called since the menu was last looked at.
    @Published private(set) var unseen: Set<String> = []
    /// Project path → why its pull or merge requests are missing or old.
    @Published private(set) var requestProblems: [String: String] = [:]
    /// Project path → apps that can be launched on their own.
    @Published private(set) var targets: [String: [Target]] = [:]
    /// Project path → what its `.moorings.json` proposes, waiting for an answer.
    @Published private(set) var proposals: [String: SharedSettings] = [:]
    /// Of Docker Compose, wherever they were started from.
    @Published private(set) var containers: [Container] = []
    @Published private(set) var servers: [DevServer] = []
    /// By project path, read when a worktree is about to be added.
    @Published private(set) var branches: [String: BranchList] = [:]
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
    /// What the subscriptions have left, as last read. `quota(of:)` tells what it is worth now.
    @Published private(set) var quotas = Quota.saved()
    /// Why the last reading failed.
    @Published private(set) var quotaProblems: [Quota.Service: String] = [:]
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    var isMenuOpen = false {
        didSet {
            if !isMenuOpen { publish([], to: \.unseen) }
            guard isMenuOpen, !oldValue else { return }
            Task {
                await refresh(git: true)
                await loadRequests(of: config.followed, maxAge: 600)
            }
            Task { await loadQuotas() }
        }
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
    /// Worktrees seen so far, removed ones included → their project.
    private var known: [String: String] = [:]
    /// Last time each service was asked, whatever it answered.
    private var quotaReadings: [Quota.Service: Date] = [:]
    /// What `cleanups` describes, and since when.
    private var inspection: (worktrees: [Worktree.ID], date: Date)?
    private var containerReading: Task<[Container], Never>?
    private let index = ActivityIndex()
    private let forge = Forge()
    /// Repository folder → its pull or merge requests.
    private var answers: [String: Forge.Answer] = [:]
    /// Project path → its repository folders.
    private var repositories: [String: [String]] = [:]

    func startPolling() {
        // macOS refuses notifications to a bare binary, as `swift run` starts.
        if Bundle.main.bundleIdentifier != nil { notifier = Notifier(self) }
        if Stored.bootSession != Stored.currentBootSession { restorable = Stored.running }
        // Agents delete their old transcripts: what they say is noted now and then, not only when someone looks at it.
        Task.detached(priority: .utility) { [index] in
            while true {
                _ = await index.history()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
        Task {
            while true {
                await refresh(git: isMenuOpen && Date().timeIntervalSince(lastGitRefresh) > 15)
                Task { await loadQuotas() }
                // Some never listen (`tsc --watch`): past a minute, the usual pace is enough.
                let isWaiting = !busy.isEmpty
                    || servers.contains { !$0.isUp && Date().timeIntervalSince($0.root.start) < 60 }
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
            publish(tr("Config illisible : \(error.localizedDescription)"), to: \.configError)
        }
        let projects = config.followed
        let readsGit = git || projects.contains { worktrees[$0.path] == nil }
        if readsGit {
            lastGitRefresh = Date()
            let answers = answers
            publish(await Task.detached { await Self.readWorktrees(projects, answers) }.value, to: \.worktrees)
            let checkouts = projects.map { (project: $0, worktrees: worktrees[$0.path] ?? []) }
            let (annexes, known) = await Task.detached { Annex.all(of: checkouts) }.value
            publish(annexes, to: \.annexes)
            self.known = known
            let (targets, proposals) = await Task.detached {
                (Dictionary(projects.map { ($0.path, Discovery.targets(of: $0)) }) { first, _ in first },
                 // One that cannot be used is told in the settings of the project.
                 Dictionary(projects.compactMap { project in
                     (try? SharedSettings.proposal(for: project)).map { (project.path, $0) }
                 }) { first, _ in first })
            }.value
            publish(targets, to: \.targets)
            publish(proposals, to: \.proposals)
        }
        let paths = projects.flatMap { (worktrees[$0.path] ?? []).map(\.path) + (annexes[$0.path] ?? []).map(\.path) }
        let roots = config.scanRoots
        let isMeasuring = isMenuOpen
        let (found, usages, live) = await Task.detached {
            let snapshot = ProcessSnapshot.current()
            let servers = Detector.servers(in: snapshot, worktrees: paths, scanRoots: roots.map(Paths.real))
            let usages = isMeasuring ? servers.map { ($0.id, Usage.read(snapshot.tree(of: $0.root.pid))) } : []
            let off = Stored.disabledAgents
            let sessions = LiveSession.all(in: snapshot).filter { !off.contains($0.agent.lowercased()) }
            return (servers, Dictionary(uniqueKeysWithValues: usages), sessions)
        }.value
        noticeAgents(live)
        let previous = servers
        // A server that just appeared may run from a worktree created since git was last asked.
        if !readsGit, Date().timeIntervalSince(lastGitRefresh) > 5, !Set(found.map(\.id)).isSubset(of: previous.map(\.id)) {
            return await refresh(git: true)
        }
        publish(found, to: \.servers)
        if isMeasuring { measure(usages) }
        noticeReady()
        noticeCrashes(since: previous)
        remember()
        if Date().timeIntervalSince(now) > 20 { now = Date() }
        // On its own: Docker can be slow to answer, and nothing else depends on it.
        if readsGit, isMenuOpen { Task { await loadContainers() } }
    }

    func loadContainers() async {
        let reading = containerReading ?? Task { await Docker.containers() }
        containerReading = reading
        publish(await reading.value, to: \.containers)
        containerReading = nil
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
            guard let server = servers.first(where: { $0.root.pid == pid && $0.isUp }) else { continue }
            awaited[pid] = nil
            guard !isMenuOpen, !server.ports.isEmpty, let (project, worktree) = owner(of: launch.worktree),
                  let url = url(of: server, port: Format.mainPort(server, project), project: project) else { continue }
            notifier?.ready(launch, title: title(project, launch.target), worktree: Format.place(worktree), url: url)
        }
    }

    private func noticeAgents(_ live: [LiveSession]) {
        let now = Date()
        let new = LiveSession.finished(from: agents, to: live) + LiveSession.asking(live, after: agentsReadAt, now: now)
        let needs = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.need) })
        // Prompted again, answered, closed, or left for long: no longer news.
        let waiting = Set(live.filter { $0.isWaiting(now: now) && needs[$0.id] == $0.need }.map(\.id))
        let answered = calling.subtracting(waiting)
        agentsReadAt = now
        publish(live, to: \.agents)
        publish(calling.intersection(waiting).union(new.map(\.id)), to: \.calling)
        publish(unseen.intersection(waiting).union(new.map(\.id)), to: \.unseen)
        if !answered.isEmpty { notifier?.withdraw(agents: answered) }
        guard !isMenuOpen else { return }
        for agent in new {
            let time = agent.turn.map { tr("a travaillé \(Format.duration(Int($0)))") }
            let name = Format.title(of: agent)
            let title = switch agent.need {
            case .permission: tr("« \(name) » attend ta permission")
            case .answer: tr("« \(name) » attend ta réponse")
            case nil: tr("« \(name) » a fini")
            }
            notifier?.called(by: agent, title: title, detail: [place(of: agent), time].compactMap { $0 }.joined(separator: " · "))
        }
    }

    /// `shop · feat-x`, or the folder when it is in no followed project.
    func place(of agent: LiveSession) -> String {
        let cwd = Paths.real(agent.cwd)
        let checkouts = config.followed.flatMap { project in (worktrees[project.path] ?? []).map { (project: project, worktree: $0) } }
        guard let (project, worktree) = Paths.deepest(checkouts, holding: cwd, folder: \.worktree.path) else {
            return (cwd as NSString).lastPathComponent
        }
        return worktree.isMain ? project.name : "\(project.name) · \(worktree.name)"
    }

    /// The ones to go back to: those that cannot go on first, then the latest.
    var callingAgents: [LiveSession] {
        agents.filter { calling.contains($0.id) }.sorted {
            ($0.need != nil ? 1 : 0, $0.since ?? .distantPast) > ($1.need != nil ? 1 : 0, $1.since ?? .distantPast)
        }
    }

    func dismiss(agents ids: Set<String>) {
        publish(calling.subtracting(ids), to: \.calling)
        publish(unseen.subtracting(ids), to: \.unseen)
        notifier?.withdraw(agents: ids)
    }

    /// Brings back the window an agent runs in, on its tab: its terminal or its editor is one of its parents.
    func show(agent id: String) {
        guard let agent = agents.first(where: { $0.id == id }) else { return openMenu() }
        dismiss(agents: [id])
        Task {
            let (parents, window) = await Task.detached {
                let snapshot = ProcessSnapshot.current()
                return (snapshot.ancestors(of: agent.pid), EditorWindow.of(agent, in: snapshot))
            }.value
            let app = parents.lazy.compactMap(NSRunningApplication.init(processIdentifier:)).first { $0.activationPolicy == .regular }
            guard let app else { return openMenu() }
            let family = Editor.all.first { $0.id == app.bundleIdentifier }?.family
            let path = await Task.detached { family.flatMap { window?.path(storage: $0.storage) } }.value
            // In a window that cannot be told from the others: a new one would be worse than the last one used.
            guard let family, let editor = app.bundleURL, window == nil || path != nil else {
                app.activate()
                return
            }
            func open(_ url: URL) async {
                _ = try? await NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            }
            await open(URL(fileURLWithPath: path ?? agent.cwd))
            guard agent.isInEditorTab, let tab = family.tab(of: agent.id) else { return }
            // The editor hands links to its front window: leave it the time to change.
            try? await Task.sleep(for: .milliseconds(600))
            await open(tab)
        }
    }

    /// Servers launched before this app instance started are not its children: what their shell wrote tells how they ended.
    private func noticeCrashes(since previous: [DevServer]) {
        let alive = Set(servers.map(\.id))
        for server in previous where !alive.contains(server.id) {
            guard expected.remove(server.id) == nil, server.origin == .moorings, !launched.contains(server.root.pid),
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
            detail: last.isEmpty ? tr("Arrêté avec le code \(code)") : last)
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
                    && replaced(by: choice.target, of: choice.project, in: choice.worktree).isEmpty
            }, to: \.restorable)
        }
        guard restorable.isEmpty else { return }
        Stored.running = servers.compactMap { server in
            guard server.origin == .moorings, let worktree = server.worktree else { return nil }
            return Launch(worktree: worktree, target: server.target)
        }
        Stored.bootSession = Stored.currentBootSession
    }

    nonisolated private static func readWorktrees(_ projects: [Project], _ answers: [String: Forge.Answer]) async -> [String: [Worktree]] {
        await withTaskGroup(of: (String, Worktree).self) { group in
            for project in projects {
                for worktree in Git.worktrees(of: project.root) {
                    group.addTask { (project.path, Git.details(worktree, requests: answers[project.root]?.requests ?? [])) }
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

    // MARK: Quotas

    func quota(of service: Quota.Service) -> Quota? { quotas.first { $0.service == service }?.current(now: now) }

    /// The ones kept up to date while the menu is closed: all that are shown somewhere, unless the menu bar shows none.
    var watchedServices: [Quota.Service] {
        let bar = Stored.barQuota.services
        return Quota.Service.allCases.filter { bar.contains($0) || !bar.isEmpty && Stored.quotaServices.contains($0) }
    }

    /// The settings are not published by the model: the menu bar has to be told.
    func quotaSettingsChanged() {
        objectWillChange.send()
        Task { await loadQuotas() }
    }

    /// Asks the services whose figures may have changed. Each reading starts a command for a few seconds: seldom while
    /// nobody looks, even less when no agent works.
    func loadQuotas() async {
        let date = Date()
        let maxAge: TimeInterval = isMenuOpen ? 120 : agents.contains(where: \.isWorking) ? 600 : 1800
        await withTaskGroup(of: (Quota.Service, Result<Quota, Quota.Failure>).self) { group in
            for service in Set(watchedServices + (isMenuOpen ? Stored.quotaServices : [])) {
                let age = quotaReadings[service].map { date.timeIntervalSince($0) } ?? .infinity
                // After a failure, there is no hurry any more.
                let hasReset = quotaProblems[service] == nil && quotas.first { $0.service == service }?.hasReset(now: date) ?? false
                guard age > (hasReset ? min(60, maxAge) : maxAge) else { continue }
                quotaReadings[service] = date
                group.addTask { (service, await Quota.read(service, maxAge: maxAge)) }
            }
            for await (service, result) in group {
                switch result {
                case .success(let quota):
                    now = Date()
                    quotaProblems[service] = nil
                    quotas = quotas.filter { $0.service != service } + [quota]
                    if notifier != nil { Quota.save(quotas) }
                case .failure(let failure): quotaProblems[service] = failure.message
                }
            }
        }
    }

    // MARK: Reading

    func servers(of project: Project) -> [DevServer] {
        let paths = Set((worktrees[project.path] ?? []).map(\.path))
        return servers.filter { $0.worktree.map(paths.contains) ?? false }
    }

    /// Running from a folder attached to `project`, or from one of its worktrees that was deleted.
    func attachedServers(of project: Project) -> [(annex: Annex, server: DevServer)] {
        servers.compactMap { server in
            annexes[project.path]?.first { $0.path == server.worktree }.map { ($0, server) }
        }
    }

    /// Started from one of its checkouts or attached folders. The ones a command of the project runs are shown as that command.
    func containers(of project: Project) -> [(place: String, container: Container)] {
        let checkouts = (worktrees[project.path] ?? []).map { (path: $0.path, name: Format.place($0)) }
            + (annexes[project.path] ?? []).map { (path: $0.path, name: ($0.path as NSString).lastPathComponent) }
        let folders = worktrees.values.joined().map(\.path) + annexes.values.joined().map(\.path)
        let found = Container.byFolder(containers, folders: folders, besides: servers)
        return checkouts.flatMap { checkout in (found[checkout.path] ?? []).map { (checkout.name, $0) } }
    }

    func askToStop(_ container: Container, of project: Project) {
        ask(project.path, Confirmation(
            message: tr("Arrêter le conteneur \(container.name) ? Ses données sont conservées. Moorings ne sait pas le relancer : docker compose up, depuis \(container.folder)."),
            button: tr("Arrêter")
        ) { [self] in
            run(container.id, tr("arrêt…")) { [self] in
                try await Docker.stop(container)
                containers.removeAll { $0.id == container.id }
            }
        })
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
        let target = target(named: launch.target, of: project)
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
            let text = [choice.project.name, choice.target?.name ?? "", choice.worktree.name, choice.worktree.branch,
                        choice.worktree.branchLabel]
                .joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        func isLast(_ choice: Choice) -> Bool {
            lastLaunches[choice.project.path] == Launch(worktree: choice.worktree.path, target: choice.target?.name)
        }
        return Array((found.filter(isLast) + found.filter { !isLast($0) }).prefix(12))
    }

    private func server(of target: Target?, in worktree: Worktree, _ project: Project) -> DevServer? {
        servers.first {
            $0.worktree == worktree.path && $0.isUp && $0.runs(target, of: project, among: targets[project.path] ?? [])
        }
    }

    func isBusy(_ project: Project) -> Bool {
        (worktrees[project.path] ?? []).contains { busy[$0.path] != nil }
    }

    /// What launching `target` (nil: the whole project) would stop.
    /// - Parameter worktree: nil for one that is still to be chosen or created.
    func replaced(by target: Target?, of project: Project, in worktree: Worktree?) -> [DevServer] {
        Launcher.replaced(by: target, of: project, in: worktree?.path, among: servers(of: project))
    }

    func target(of server: DevServer, _ project: Project) -> Target? {
        server.target(among: targets[project.path] ?? [])
    }

    func isRunning(_ target: Target?, in worktree: Worktree, of project: Project) -> Bool {
        servers.contains { $0.worktree == worktree.path && $0.runs(target, of: project, among: targets[project.path] ?? []) }
    }

    func isRepository(_ project: Project) -> Bool { worktrees[project.path]?.first?.isInRepository ?? false }

    func lastTarget(of project: Project) -> Target? { target(named: lastLaunches[project.path]?.target, of: project) }

    private func target(named name: String?, of project: Project) -> Target? {
        name.flatMap { name in targets[project.path]?.first { $0.name == name } }
    }

    // MARK: New worktrees

    /// In `busy` and `errors`, until there is a worktree to tell it about.
    static func creationKey(_ project: Project) -> String { "new:" + project.path }

    func loadBranches(of project: Project) async {
        let root = project.root
        branches[project.path] = await Task.detached { Creator.branches(of: root) }.value
    }

    /// - Returns: false when there is no worktree, and `errors` tells why.
    func createWorktree(_ branch: String, of project: Project, starts: Bool, opensEditor: Bool) async -> Bool {
        var created: Worktree?
        await run(Self.creationKey(project), tr("création…")) { [self] in
            let (worktree, problem) = try await Creator.create(branch, of: project)
            created = worktree
            // Known at once: reading every followed project again can take seconds.
            if worktrees[project.path]?.contains(where: { $0.path == worktree.path }) == false {
                worktrees[project.path]?.append(worktree)
            }
            Task { await refresh(git: true) }
            errors[worktree.path] = problem
            if opensEditor { openInEditor(worktree.path) }
            if starts, problem == nil { serve(worktree, target: lastTarget(of: project), of: project) }
        }?.value
        return created != nil
    }

    // MARK: Actions

    func serve(_ worktree: Worktree, target: Target? = nil, of project: Project) {
        launch(target, worktree, of: project, stopping: replaced(by: target, of: project, in: worktree), button: tr("Basculer"), tr("préparation…"))
    }

    func pick(_ choice: Choice) {
        guard let server = choice.server else {
            if !isBusy(choice.project) { serve(choice.worktree, target: choice.target, of: choice.project) }
            return
        }
        guard !server.ports.isEmpty else {
            return openLog(Launcher.logURL(for: choice.worktree.path, target: server.target))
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
                // A command launched with its project is already back.
                guard let choice = choice(launch), !isRunning(choice.target, in: choice.worktree, of: choice.project) else { continue }
                await start(choice.target, choice.worktree, of: choice.project, stopping: [], tr("préparation…"))?.value
            }
        }
    }

    func forgetSession() {
        restorable = []
        remember()
    }

    func stopOrphans() {
        for (key, servers) in Dictionary(grouping: orphans, by: { $0.worktree ?? $0.id }) {
            run(key, tr("arrêt…")) {
                try await self.expectingExit(of: servers) { try await Launcher.stop(servers) }
            }
        }
    }

    func restart(_ server: DevServer, _ worktree: Worktree, of project: Project) {
        let target = target(of: server, project)
        let first = Launcher.withCompanions([server], of: project, among: servers)
        let others = replaced(by: target, of: project, in: worktree).filter { !first.contains($0) }
        launch(target, worktree, of: project, stopping: first + others, first: first, button: tr("Redémarrer"), tr("redémarrage…"))
    }

    private func launch(
        _ target: Target?, _ worktree: Worktree, of project: Project, stopping: [DevServer], first: [DevServer] = [],
        button: String, _ label: String
    ) {
        confirmIfNeeded(stopping, section: project.path, button: button) { [self] in
            let go: @MainActor (Bool) -> Void = { reinstall in
                self.start(target, worktree, of: project, stopping: stopping, first: first, reinstall: reinstall, label)
            }
            guard Dependencies.areStale(project, in: worktree.path) else { return go(false) }
            let isUsed = servers.contains { $0.worktree == worktree.path && !first.contains($0) }
            ask(project.path, Confirmation(
                message: tr("Les dépendances de « \(Format.place(worktree)) » ont changé depuis la dernière installation.")
                    + (isUsed ? " " + tr("Un serveur y tourne : réinstaller peut le perturber.") : ""),
                button: tr("Réinstaller et lancer"), action: { go(true) },
                alternative: (tr("Lancer sans"), { go(false) })))
        }
    }

    /// - Parameter first: among `stopping`, the ones to stop before anything else; the others leave once it is ready to run.
    @discardableResult
    private func start(
        _ target: Target?, _ worktree: Worktree, of project: Project, stopping: [DevServer], first: [DevServer] = [],
        reinstall: Bool = false, _ label: String
    ) -> Task<Void, Never>? {
        notifier?.requestPermission()
        lastLaunches[project.path] = Launch(worktree: worktree.path, target: target?.name)
        Stored.lastLaunches = lastLaunches
        return run(worktree.path, reinstall ? tr("installation…") : label) {
            let paths = (self.worktrees[project.path] ?? []).map(\.path)
            let pid = try await self.expectingExit(of: stopping) {
                try await Launcher.stop(first)
                return try await Launcher.serve(
                    project, target: target, worktree: worktree, checkouts: paths, reinstall: reinstall)
            }
            self.watch(pid, project, target, worktree.path)
            guard target == nil else { return }
            let companions = await Task.detached { Launcher.companions(of: project, in: worktree, checkouts: paths) }.value
            for companion in companions {
                let pid = try await Task.detached {
                    try await Launcher.serve(project, target: companion, worktree: worktree, checkouts: paths, replaces: false)
                }.value
                self.watch(pid, project, companion, worktree.path)
            }
        }
    }

    func stop(_ server: DevServer, section: String) {
        let project = config.followed.first { $0.path == section }
        let stopping = project.map { Launcher.withCompanions([server], of: $0, among: servers) } ?? [server]
        confirmIfNeeded(stopping, section: section, button: tr("Arrêter")) { [self] in
            run(server.worktree ?? server.id, tr("arrêt…")) {
                try await self.expectingExit(of: stopping) { try await Launcher.stop(stopping) }
            }
        }
    }

    private func confirmIfNeeded(
        _ servers: [DevServer], section: String, button: String, _ action: @escaping () -> Void
    ) {
        guard let server = servers.first(where: \.needsConfirmation) else { return action() }
        let name = server.worktree.map { ($0 as NSString).lastPathComponent } ?? Format.title(of: server)
        ask(section, Confirmation(
            message: tr("Le serveur de « \(name) » a été lancé par un agent Claude encore actif. L'arrêter peut interrompre ses tests."),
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
        server.url(port: port, of: project)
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
        if let editor = Stored.editor {
            NSWorkspace.shared.open([folder], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    // MARK: Activity and cleaning

    /// Asks GitHub and GitLab, unless they answered less than `maxAge` seconds ago.
    func loadRequests(of projects: [Project], maxAge: TimeInterval) async {
        let places = projects.map { ($0, annexes[$0.path] ?? []) }
        let folders = await Task.detached {
            Dictionary(places.map { ($0.path, Forge.folders(of: $0, annexes: $1)) }) { first, _ in first }
        }.value
        repositories.merge(folders) { $1 }
        let found = answers.merging(await forge.answers(for: folders.values.flatMap { $0 }, maxAge: maxAge)) { $1 }
        for (project, folders) in folders {
            let problems = Set(folders.compactMap { found[$0]?.problem }).sorted()
            publish(problems.isEmpty ? nil : problems.joined(separator: "\n"), to: \.requestProblems[project])
        }
        guard found != answers else { return }
        answers = found
        await refresh(git: true)
    }

    /// Inspecting the worktrees takes several git commands for each: not done again when it was less than `maxAge`
    /// seconds ago, unless there are other worktrees since.
    func loadActivity(of project: Project, maxAge: TimeInterval = 0) async {
        let (worktrees, annexes, known) = (worktrees[project.path] ?? [], annexes[project.path] ?? [], known)
        let others = config.followed.filter { $0.path != project.path }.flatMap { other in
            (self.worktrees[other.path] ?? []).map(\.path) + (self.annexes[other.path] ?? []).map(\.path)
        }
        let removable = worktrees.filter { !$0.isMain }
        let isRecent = inspection.map { $0.worktrees == removable.map(\.id) && Date().timeIntervalSince($0.date) < maxAge } ?? false
        if !isRecent { inspection = (removable.map(\.id), Date()) }
        let (cleanups, live) = await Task.detached { () -> ([String: Cleanup]?, [LiveSession]) in
            let snapshot = ProcessSnapshot.current()
            let live = LiveSession.all(in: snapshot)
            guard !isRecent else { return (nil, live) }
            let cleanups = await withTaskGroup(of: Cleanup.self) { group in
                for worktree in removable {
                    group.addTask { Cleaner.inspect(worktree, main: project.root, snapshot: snapshot, live: live) }
                }
                return await group.reduce(into: [String: Cleanup]()) { $0[$1.id] = $1 }
            }
            return (cleanups, live)
        }.value
        if let cleanups { publish(cleanups, to: \.cleanups) }
        let requests = (repositories[project.path] ?? []).flatMap { answers[$0]?.requests ?? [] }
        let found = await Task.detached { [index] in
            await index.history().features(
                of: project, worktrees: worktrees, annexes: annexes, known: known, others: others,
                live: live, requests: requests)
        }.value
        publish(found, to: \.features[project.path])
    }

    /// Asks, then removes one after the other. Each is inspected again right before.
    func remove(_ cleanups: [Cleanup], of project: Project) {
        let names = cleanups.map { tr("« \($0.worktree.name) »") }.joined(separator: ", ")
        ask(project.path, Confirmation(
            message: tr(cleanups.count, one: "Supprimer le worktree \(names) ? Sa branche et ses commits sont conservés.",
                        many: "Supprimer les worktrees \(names) ? Leurs branches et leurs commits sont conservés.")
                + " " + tr("Les fichiers ignorés par git (dépendances, builds, logs) sont effacés."),
            button: tr("Supprimer")
        ) { [self] in
            Task {
                for cleanup in cleanups {
                    await run(cleanup.id, tr("suppression…")) {
                        try await Task.detached { try Cleaner.remove(cleanup.worktree, main: project.root) }.value
                    }?.value
                }
                await refresh(git: true)
                await loadActivity(of: project)
            }
        })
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
        panel.prompt = tr("Suivre")
        panel.message = tr("Dossier du projet (ses worktrees sont trouvés automatiquement)")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { follow(url.path) }
    }

    /// Asks how to run it when the repository does not tell.
    func follow(_ folder: String, command: String? = nil) {
        var unknown: UnknownCommand?
        edit { config in
            do { try config.follow(folder, command: command) } catch let error as UnknownCommand { unknown = error }
        }
        if let unknown, let command = askCommand(unknown) { follow(folder, command: command) }
    }

    private func askCommand(_ unknown: UnknownCommand) -> String? {
        let proposed = (try? SharedSettings.read(in: unknown.folder))?.command
        let alert = NSAlert()
        alert.messageText = tr("Comment lancer « \(unknown.name) » ?")
        alert.informativeText = proposed == nil
            ? tr("Rien dans le dépôt ne le dit. La commande est lancée à la racine de chaque worktree ; elle se change dans les réglages.")
            : tr("Son \(SharedSettings.fileName) propose cette commande. Lis-la avant d'accepter : elle est lancée à la racine de chaque worktree.")
        alert.addButton(withTitle: tr("Suivre"))
        alert.addButton(withTitle: tr("Annuler"))
        // On as many lines as it takes: what the repository proposes has to be seen whole.
        let field = NSTextField(wrappingLabelWithString: proposed ?? "")
        (field.isEditable, field.isBezeled, field.drawsBackground) = (true, true, true)
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.lineBreakMode = .byCharWrapping
        field.placeholderString = "go run ."
        let size = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 420, height: 10_000))
        field.frame = NSRect(x: 0, y: 0, width: 420, height: max(24, size?.height ?? 0))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let command = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    /// Makes the servers of `folder`'s repository part of the project.
    func attach(_ folder: String, to project: Project) {
        edit { $0.attach(folder, to: project.path) }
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
        edit { $0.replace(project) }
    }

    /// `settings` are the ones that were on screen: the file may have changed since.
    func answer(_ settings: SharedSettings, of project: Project, accepts: Bool) {
        proposals[project.path] = nil
        edit { config in
            guard let current = config.projects.first(where: { $0.path == project.path }) else { return }
            config.replace(accepts ? settings.accepted(by: current) : settings.ignored(by: current))
        }
    }

    /// Writes the settings of `project` in its repository, for the others who work on it.
    func share(_ project: Project) {
        let settings = SharedSettings(project)
        do { try settings.write(in: project.root) } catch {
            configError = error.localizedDescription
            return
        }
        update(settings.ignored(by: project))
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
            configError = tr("Ouverture au login : \(error.localizedDescription)")
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
