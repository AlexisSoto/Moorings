import SwiftUI
import MooringsCore

struct MenuView: View {
    enum Page: Equatable {
        case servers, follow
        /// Of a project, by path.
        case activity(String, worktree: String?)
        /// Of a project, by path.
        case newWorktree(String)
    }

    @ObservedObject var model: AppModel
    @State var page = Page.servers
    @State var search = ""
    var close: () -> Void = {}
    /// Shown without a pointer, to check it on a picture.
    var detailedQuota: Quota.Service?
    @State private var selected = 0
    @FocusState private var isSearching: Bool

    var body: some View {
        // Room for the details of the quotas, which cover the list.
        let minHeight: CGFloat? = page == .servers && !Stored.quotaServices.isEmpty ? 330 : nil
        VStack(spacing: 0) {
            if page == .follow {
                FollowPage(model: model) { page = .servers }
            } else if case .activity(let path, let worktree) = page, let project = model.config.followed.first(where: { $0.path == path }) {
                ActivityPage(model: model, project: project, worktree: worktree) { page = .servers }
            } else if case .newWorktree(let path) = page, let project = model.config.followed.first(where: { $0.path == path }) {
                NewWorktreePage(model: model, project: project, text: search) { page = .servers }
            } else {
                header
                Divider()
                QuotaStrip(model: model, hovered: detailedQuota, detailed: detailedQuota).zIndex(1)
                servers
            }
        }
        .frame(width: 420)
        .frame(minHeight: minHeight, alignment: .top)
    }

    private var choices: [AppModel.Choice] { search.allSatisfy(\.isWhitespace) ? [] : model.choices(matching: search) }

    private var servers: some View {
        FittingScroll(maxHeight: 620) {
            VStack(alignment: .leading, spacing: 6) {
                if let error = model.configError { ErrorBox(text: error, dismiss: { model.configError = nil }) }
                if search.allSatisfy(\.isWhitespace) { overview } else { results }
            }
            .padding(10)
        }
    }

    @ViewBuilder private var overview: some View {
        if !model.callingAgents.isEmpty { CallingAgents(model: model) }
        if !model.restorable.isEmpty {
            let count = model.restorable.count
            Notice(symbol: "arrow.counterclockwise", text: tr(
                count, one: "1 serveur tournait avant le redémarrage du Mac",
                many: "\(count) serveurs tournaient avant le redémarrage du Mac")) {
                Button("Ignorer") { model.forgetSession() }
                Button("Relancer") { model.restoreSession() }
            }
            .help(names(model.restorable.map { ($0.worktree, $0.target) }))
        }
        if !model.orphans.isEmpty {
            let (count, memory) = (model.orphans.count, model.orphans.compactMap { model.loads[$0.id]?.memory }.reduce(0, +))
            Notice(symbol: "moon.zzz", text: tr(
                count, one: "1 serveur laissé par un agent terminé", many: "\(count) serveurs laissés par des agents terminés")
                + (memory > 0 ? " · " + Format.memory(memory) : "")) {
                Button(count > 1 ? "Tout arrêter" : "Arrêter") { model.stopOrphans() }
            }
            .help(names(model.orphans.map { ($0.worktree ?? $0.root.cwd, nil) }))
        }
        if model.config.followed.isEmpty { emptyState }
        ForEach(model.config.followed) { project in
            ProjectSection(
                model: model, project: project, showActivity: { page = .activity(project.path, worktree: $0) },
                addWorktree: { page = .newWorktree(project.path) })
        }
        if !model.otherServers.isEmpty { OtherServersSection(model: model) }
    }

    private func names(_ places: [(String, String?)]) -> String {
        places.map { ($0.0 as NSString).abbreviatingWithTildeInPath + ($0.1.map { " · " + $0 } ?? "") }.joined(separator: "\n")
    }

    private var results: some View {
        VStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                ChoiceRow(model: model, choice: choice, isSelected: index == selected) { pick(choice) }
                    .onHover { if $0 { selected = index } }
            }
            if choices.isEmpty {
                Text("Rien ne correspond à « \(search) »").foregroundStyle(.secondary).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func pick(_ choice: AppModel.Choice) {
        model.pick(choice)
        // Opening the browser closes the menu by itself; a launch is followed from the list.
        search = ""
        if choice.server != nil { close() }
    }

    private func moveSelection(_ offset: Int) -> KeyPress.Result {
        guard !choices.isEmpty else { return .ignored }
        selected = (selected + offset + choices.count) % choices.count
        return .handled
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Lancer ou ouvrir un serveur", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($isSearching)
                .onChange(of: search) { selected = 0 }
                .onSubmit {
                    if choices.indices.contains(selected) { pick(choices[selected]) }
                    isSearching = true
                }
                .onKeyPress(.downArrow) { moveSelection(1) }
                .onKeyPress(.upArrow) { moveSelection(-1) }
                .onKeyPress(.escape) {
                    if search.isEmpty { close() } else { search = "" }
                    return .handled
                }
                .onAppear { isSearching = true }
            IconButton("plus", "Suivre un projet") { page = .follow }
            Menu {
                Button("Réglages…") { model.openSettings(nil) }
                Divider()
                Button("Quitter (les serveurs continuent)") { NSApp.terminate(nil) }
            } label: { IconLabel(symbol: "gearshape") }
                .modifier(PlainMenu())
                .accessibilityLabel("Réglages")
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("Aucun projet suivi").foregroundStyle(.secondary)
            Button("Suivre un projet…") { page = .follow }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// Repositories found on the Mac, the ones being worked on first: one click follows or unfollows.
struct FollowPage: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var search = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        let words = search.split(separator: " ")
        let found = model.candidates.filter { candidate in
            words.allSatisfy { candidate.location.localizedCaseInsensitiveContains($0) }
        }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconButton("chevron.left", "Retour", action: close)
                TextField("Rechercher un projet à suivre", text: $search)
                    .textFieldStyle(.plain)
                    .font(.rowTitle)
                    .focused($isSearching)
                    .onSubmit { if let first = found.first, !words.isEmpty { toggle(first) } }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider()
            if let error = model.configError {
                ErrorBox(text: error, dismiss: { model.configError = nil }).padding([.horizontal, .top], 12)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(found) { candidate in
                        CandidateRow(candidate: candidate, isFollowed: model.isFollowed(candidate), now: model.now) {
                            toggle(candidate)
                        }
                    }
                }
                .padding(6)
            }
            .frame(height: 420)
            .overlay {
                if model.candidates.isEmpty {
                    ProgressView().controlSize(.small)
                } else if found.isEmpty {
                    Text("Aucun projet trouvé").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text("Projets de \(model.config.scanRoots.joined(separator: ", "))")
                    .font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Choisir un dossier…") { model.chooseFolder() }.controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .task {
            isSearching = true
            await model.loadCandidates()
        }
    }

    private func toggle(_ candidate: Candidate) {
        if model.isFollowed(candidate) { model.unfollow(candidate.project.path) } else { model.follow(candidate.project.path) }
    }
}

struct CandidateRow: View {
    let candidate: Candidate
    let isFollowed: Bool
    let now: Date
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        let parent = (candidate.location as NSString).deletingLastPathComponent
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: isFollowed ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundStyle(isFollowed ? Color.accentColor : .secondary)
                Text(candidate.project.name).font(.system(size: 13, weight: isFollowed ? .medium : .regular)).lineLimit(1)
                if !parent.isEmpty { Text(parent).font(.rowDetail).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 4)
                if candidate.hasActiveAgent {
                    AgentBadge(isActive: true)
                } else {
                    Text(Format.lastUse(candidate, now: now)).font(.rowDetail).foregroundStyle(.secondary).fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(isHovered ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(candidate.project.path)\n\(candidate.project.command)")
        .accessibilityLabel("\(isFollowed ? tr("Ne plus suivre") : tr("Suivre")) \(candidate.project.name)")
    }
}

/// A project, on one row as long as a single server runs: what runs, where, and what to do about it.
/// Unfolded, it adds what is only needed now and then.
struct ProjectSection: View {
    @ObservedObject var model: AppModel
    let project: Project
    /// Opens the activity page, on a worktree or on none.
    let showActivity: (String?) -> Void
    let addWorktree: () -> Void
    @AppStorage private var isExpanded: Bool
    @State private var isHovered = false

    init(model: AppModel, project: Project, showActivity: @escaping (String?) -> Void, addWorktree: @escaping () -> Void) {
        self.model = model
        self.project = project
        self.showActivity = showActivity
        self.addWorktree = addWorktree
        _isExpanded = AppStorage(wrappedValue: false, "open:\(project.path)")
    }

    var body: some View {
        let servers = model.servers(of: project)
        let worktrees = model.worktrees[project.path] ?? []
        let attached = model.attachedServers(of: project)
        // Folded: only what runs, is changing or failed, so that every project stays in sight.
        let active = worktrees.filter { worktree in
            servers.contains { $0.worktree == worktree.path }
                || model.busy[worktree.path] != nil || model.errors[worktree.path] != nil
        }
        // The only worktree there is something to say about shares the row of the project.
        let solo = servers.count > 1 ? nil
            : active.count == 1 ? active[0]
            : isExpanded && worktrees.count == 1 ? worktrees[0] : nil
        let rest = isExpanded ? worktrees.filter { !active.contains($0) && $0 != solo } : []

        let server = solo == nil ? nil : servers.first
        // An empty stack would still take its spacing.
        let creation = AppModel.creationKey(project)
        let hasMore = isExpanded || model.errors[creation] != nil || !attached.isEmpty || model.confirmations[project.path] != nil
            || model.proposals[project.path] != nil
            || (solo == nil ? !active.isEmpty : model.errors[solo!.path] != nil || server.map { Format.links($0).count > 1 } ?? false)

        VStack(alignment: .leading, spacing: 8) {
            header(solo: solo, server: server, active: active, worktrees: worktrees)
            if hasMore {
                VStack(alignment: .leading, spacing: 8) {
                    if let confirmation = model.confirmations[project.path] {
                        ConfirmationBox(confirmation: confirmation) { model.confirmations[project.path] = nil }
                    }
                    if let settings = model.proposals[project.path] {
                        ProposalBox(changes: settings.changes(to: project)) { model.answer(settings, of: project, accepts: $0) }
                    }
                    // Of a worktree that could not be created, once its page is closed.
                    if let error = model.errors[creation] { ErrorBox(text: error, dismiss: { model.errors[creation] = nil }) }
                    if let solo {
                        if let server {
                            ServerPorts(model: model, project: project, server: server)
                            if isExpanded { ServerDetails(model: model, worktree: solo, server: server) }
                        }
                        WorktreeError(model: model, project: project, worktree: solo)
                    } else {
                        ForEach(active) { worktree in
                            ActiveWorktree(
                                model: model, project: project, worktree: worktree, worktrees: worktrees,
                                servers: servers.filter { $0.worktree == worktree.path }, isExpanded: isExpanded,
                                showActivity: { showActivity(worktree.path) })
                        }
                    }
                    ForEach(attached, id: \.server.id) { annex, server in
                        LooseServerRow(
                            model: model, server: server, title: Format.title(of: server, in: annex),
                            note: annex.isDeleted ? tr("worktree supprimé") : nil, section: project.path)
                    }
                    if isExpanded {
                        let containers = model.containers(of: project)
                        if !containers.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(containers, id: \.container.id) { place, container in
                                    ContainerRow(model: model, project: project, container: container, place: worktrees.count > 1 ? place : nil)
                                }
                            }
                        }
                        if !rest.isEmpty {
                            if !active.isEmpty || !attached.isEmpty { Divider() }
                            VStack(spacing: 0) {
                                ForEach(rest) { worktree in
                                    WorktreeRow(model: model, project: project, worktree: worktree) { showActivity(worktree.path) }
                                }
                            }
                        }
                        HStack {
                            activityLink(worktrees)
                            Spacer()
                            if model.isRepository(project) { newWorktreeLink }
                        }
                    }
                }
                .padding(.leading, Metrics.indent)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(CardBackground(isRaised: !active.isEmpty || !attached.isEmpty || isExpanded, isHovered: isHovered))
        .onHover { isHovered = $0 }
    }

    private func header(solo: Worktree?, server: DevServer?, active: [Worktree], worktrees: [Worktree]) -> some View {
        HStack(spacing: 0) {
            StatusDot(state: state(active)).frame(width: Metrics.indent, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Button { isExpanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(project.name).font(.rowTitle.weight(active.isEmpty ? .medium : .semibold)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(project.name), \(isExpanded ? tr("replier") : tr("déplier"))")
                if let solo {
                    HStack(spacing: 4) {
                        PlaceMenu(model: model, project: project, worktree: solo, worktrees: worktrees)
                        if let server {
                            Text("·")
                            ServerStatus(model: model, server: server)
                        }
                    }
                    .font(.rowDetail).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let solo, let label = model.busy[solo.path] {
                BusyLabel(text: label)
            } else if let solo, let server {
                ServerControls(model: model, project: project, worktree: solo, server: server)
            } else if solo == nil, !active.isEmpty {
                LaunchTextMenu(model: model, project: project, worktrees: worktrees)
            } else if solo != nil || !isExpanded {
                LaunchControl(model: model, project: project, worktrees: worktrees)
            }
        }
        .frame(minHeight: Metrics.control)
        .contentShape(Rectangle())
        .onTapGesture { isExpanded.toggle() }
        .help(solo?.path ?? (project.hasPortPerWorktree ? nil : project.port)
            .map { tr("Un seul worktree à la fois, port \(String($0))") } ?? project.path)
        .contextMenu {
            if let solo {
                WorktreeActions(model: model, project: project, worktree: solo) { showActivity(solo.path) }
            } else {
                Button("Activité et nettoyage") { showActivity(nil) }
                Button("Ouvrir dans l'éditeur") { model.openInEditor(project.root) }
            }
            if model.isRepository(project) { Button("Nouveau worktree…", action: addWorktree) }
            Divider()
            Button("Réglages du projet…") { model.openSettings(project.path) }
            Button("Monter") { model.move(project, by: -1) }.disabled(!model.canMove(project, by: -1))
            Button("Descendre") { model.move(project, by: 1) }.disabled(!model.canMove(project, by: 1))
            Divider()
            Button("Ne plus suivre") { model.unfollow(project.path) }
        }
    }

    private func state(_ active: [Worktree]) -> StatusDot.State {
        let servers = model.servers(of: project)
        if servers.contains(where: \.isUp) { return .running }
        if !servers.isEmpty || active.contains(where: { model.busy[$0.path] != nil }) { return .starting }
        return active.isEmpty ? .stopped : .failed
    }

    private var newWorktreeLink: some View {
        footerLink("Sur une nouvelle branche ou une existante, avec les fichiers partagés", action: addWorktree) {
            Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
            Text("Nouveau worktree")
        }
    }

    private func activityLink(_ worktrees: [Worktree]) -> some View {
        let finished = worktrees.filter { $0.outcome != nil }.count
        return footerLink("Temps et coût des agents par feature, PR et MR, worktrees à supprimer", action: { showActivity(nil) }) {
            Text(tr("Activité et nettoyage") + (finished > 0 ? " · " + tr(finished, one: "1 terminé", many: "\(finished) terminés") : ""))
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
        }
    }

    private func footerLink(_ help: LocalizedStringKey, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 4, content: label)
                .font(.rowDetail).foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: Launching

/// ▶ where a running project has ■. What it launches is written next to it when there is a choice, and changed there.
struct LaunchControl: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktrees: [Worktree]

    var body: some View {
        let targets = model.targets[project.path] ?? []
        let switches = LaunchChoices.switches(model, project)
        let title = LaunchChoices.title(model, project, switches: switches)
        let symbol = switches ? "arrow.left.arrow.right" : "play.fill"
        HStack(spacing: 4) {
            if worktrees.count == 1, targets.isEmpty {
                IconButton(symbol, "\(title) \(Format.place(worktrees[0]))") { model.serve(worktrees[0], of: project) }
            } else if let last = model.lastChoice(of: project), worktrees.contains(last.worktree) {
                Menu { LaunchChoices(model: model, project: project, worktrees: worktrees) } label: {
                    MenuLabel(text: name(of: last)).font(.rowDetail).foregroundStyle(.secondary)
                }
                .modifier(PlainMenu())
                .help("Choisir quoi lancer")
                IconButton(symbol, "\(title) \(name(of: last))") { model.pick(last) }
            } else if !worktrees.isEmpty {
                Menu { LaunchChoices(model: model, project: project, worktrees: worktrees) } label: { IconLabel(symbol: symbol) }
                    .modifier(PlainMenu())
                    .help(title + "…")
                    .accessibilityLabel(title)
            }
        }
        .disabled(model.isBusy(project))
    }

    private func name(of choice: AppModel.Choice) -> String {
        let parts = [worktrees.count > 1 ? Format.place(choice.worktree) : nil, choice.target?.name].compactMap { $0 }
        return parts.isEmpty ? tr("tout le projet") : parts.joined(separator: " · ")
    }
}

/// For a project where several things already run: ▶ would not say that it adds to them.
struct LaunchTextMenu: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktrees: [Worktree]

    var body: some View {
        Menu { LaunchChoices(model: model, project: project, worktrees: worktrees) } label: {
            MenuLabel(text: LaunchChoices.title(model, project)).font(.rowDetail).foregroundStyle(.secondary)
        }
        .modifier(PlainMenu())
        .disabled(model.isBusy(project))
    }
}

/// Where a server runs; opens the list of what can be launched instead, or as well.
struct PlaceMenu: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let worktrees: [Worktree]

    var body: some View {
        // A side server (tests, preview) leaves the project itself to launch.
        if worktrees.count > 1 || !(model.targets[project.path] ?? []).isEmpty || !model.isRunning(nil, in: worktree, of: project) {
            Menu {
                Section(LaunchChoices.title(model, project)) {
                    LaunchChoices(model: model, project: project, worktrees: worktrees)
                }
            } label: { MenuLabel(text: Format.place(worktree)) }
                .modifier(PlainMenu())
                .disabled(model.isBusy(project))
                .help("\(worktree.path)\nBranche \(worktree.branchLabel)")
        } else {
            Text(Format.place(worktree)).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Worktrees, then apps, when there are several of them.
struct LaunchChoices: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktrees: [Worktree]

    /// Launching stops another server of the project.
    @MainActor static func switches(_ model: AppModel, _ project: Project) -> Bool { !model.replaced(by: nil, of: project, in: nil).isEmpty }

    /// - Parameter switches: when it is already known.
    @MainActor static func title(_ model: AppModel, _ project: Project, switches: Bool? = nil) -> String {
        if switches ?? Self.switches(model, project) { return tr("Basculer") }
        return model.servers(of: project).isEmpty ? tr("Lancer") : tr("Lancer aussi")
    }

    var body: some View {
        let targets = model.targets[project.path] ?? []
        if worktrees.count == 1 {
            choices(worktrees[0], targets)
        } else {
            ForEach(worktrees) { worktree in
                if targets.isEmpty {
                    Button(label(worktree)) { model.serve(worktree, of: project) }
                        .disabled(model.isRunning(nil, in: worktree, of: project))
                } else {
                    Menu(label(worktree)) { choices(worktree, targets) }
                }
            }
        }
    }

    @ViewBuilder private func choices(_ worktree: Worktree, _ targets: [Target]) -> some View {
        Button("Tout le projet") { model.serve(worktree, of: project) }
            .disabled(model.isRunning(nil, in: worktree, of: project))
        if !targets.isEmpty { Divider() }
        ForEach(targets) { target in
            Button(target.name + target.ports.map { "  :\($0)" }.joined()) {
                model.serve(worktree, target: target, of: project)
            }
            .disabled(model.isRunning(target, in: worktree, of: project))
        }
    }

    private func label(_ worktree: Worktree) -> String {
        let detail = worktree.isMain ? tr("checkout principal") : worktree.name == worktree.branch ? nil : worktree.branchLabel
        return Format.place(worktree) + (detail.map { " (\($0))" } ?? "")
            + (worktree.lastActivity.map { " · " + Format.ago($0, now: model.now) } ?? "")
    }
}

// MARK: Worktrees

/// One that runs, is changing or failed, in a project where it is not the only one.
struct ActiveWorktree: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let worktrees: [Worktree]
    let servers: [DevServer]
    let isExpanded: Bool
    let showActivity: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if servers.isEmpty {
                WorktreeRow(model: model, project: project, worktree: worktree, showActivity: showActivity)
            }
            ForEach(servers) { server in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            PlaceMenu(model: model, project: project, worktree: worktree, worktrees: worktrees)
                                .font(.system(size: 13))
                            ServerStatus(model: model, server: server).font(.rowDetail).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let label = model.busy[worktree.path] {
                            BusyLabel(text: label)
                        } else {
                            ServerControls(model: model, project: project, worktree: worktree, server: server)
                        }
                    }
                    ServerPorts(model: model, project: project, server: server)
                    if isExpanded { ServerDetails(model: model, worktree: worktree, server: server) }
                }
                .contentShape(Rectangle())
                .contextMenu { WorktreeActions(model: model, project: project, worktree: worktree, showActivity: showActivity) }
            }
            WorktreeError(model: model, project: project, worktree: worktree)
        }
    }
}

/// One where nothing runs.
struct WorktreeRow: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let showActivity: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.place(worktree)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Text(Format.details(worktree, now: model.now))
                    .font(.rowDetail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let label = model.busy[worktree.path] {
                BusyLabel(text: label)
            } else {
                LaunchControl(model: model, project: project, worktrees: [worktree])
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .help("\(worktree.path)\nBranche \(worktree.branchLabel)")
        .contextMenu { WorktreeActions(model: model, project: project, worktree: worktree, showActivity: showActivity) }
    }
}

struct WorktreeActions: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let showActivity: () -> Void

    var body: some View {
        Button(worktree.isMain ? "Activité" : "Activité et nettoyage", action: showActivity)
        if let request = worktree.request, let url = URL(string: request.url) {
            Button("Ouvrir la \(Format.state(request))") { NSWorkspace.shared.open(url) }
        }
        Divider()
        Button("Ouvrir dans l'éditeur") { model.openInEditor(worktree.path) }
        Button("Afficher dans le Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path) }
        Button("Copier le chemin") { copy(worktree.path) }
        Divider()
        Button("Voir les logs") { model.openLog(model.latestLog(of: worktree.path, project: project)) }
            .disabled(model.latestLog(of: worktree.path, project: project) == nil)
        Button("Voir les logs du lancement précédent") { model.openLog(model.previousLog(of: worktree.path, project: project)) }
            .disabled(model.previousLog(of: worktree.path, project: project) == nil)
    }
}

struct WorktreeError: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree

    var body: some View {
        if let error = model.errors[worktree.path] {
            ErrorBox(text: error, onLog: { model.openLog(model.latestLog(of: worktree.path, project: project)) }) {
                model.errors[worktree.path] = nil
            }
        }
    }
}

// MARK: Servers

/// Since when, and what is out of the ordinary.
struct ServerStatus: View {
    @ObservedObject var model: AppModel
    let server: DevServer
    /// Without a place to unfold, the load is always shown.
    var showsLoad = false

    var body: some View {
        let load = model.loads[server.id]
        HStack(spacing: 4) {
            if let target = server.unlabelledTarget {
                Text(target).lineLimit(1)
                Text("·")
            }
            Text(!server.isUp ? tr("démarre…") : tr("depuis \(Format.uptime(since: server.root.start, now: model.now))"))
                .monospacedDigit().fixedSize()
                .help("Lancé le \(Format.date(server.root.start)), pid \(String(server.root.pid))")
            if let load, showsLoad || load.isHigh {
                Text("·")
                LoadLabel(load: load)
            }
            if case .agent(let isActive) = server.origin { AgentBadge(isActive: isActive).padding(.leading, 2) }
        }
    }
}

/// Open, restart, stop. Several ports do not fit here: `ServerPorts` shows them below.
struct ServerControls: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let server: DevServer

    var body: some View {
        let links = Format.links(server)
        HStack(spacing: 2) {
            if links.count == 1 {
                PortButtons(server: server, links: links) { model.url(of: server, port: $0, project: project) }
                    .fixedSize().padding(.trailing, 4)
            }
            if project.port == nil || server.runs(nil, of: project, among: model.targets[project.path] ?? []) || model.target(of: server, project) != nil {
                IconButton("arrow.clockwise", "Redémarrer") { model.restart(server, worktree, of: project) }
            }
            IconButton("stop.fill", "Arrêter") { model.stop(server, section: project.path) }
        }
        .disabled(model.isBusy(project))
    }
}

struct ServerPorts: View {
    @ObservedObject var model: AppModel
    let project: Project
    let server: DevServer

    var body: some View {
        let links = Format.links(server)
        if links.count > 1 {
            PortButtons(server: server, links: links) { model.url(of: server, port: $0, project: project) }
        }
    }
}

/// What an unfolded project adds about a server: state of its worktree, load, logs.
struct ServerDetails: View {
    @ObservedObject var model: AppModel
    let worktree: Worktree
    let server: DevServer
    @State private var showsLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                // The date would be mistaken for the one of the launch, and a high load is already in the row.
                let details = Format.details(worktree, now: nil)
                if !details.isEmpty { Text(details).lineLimit(1).truncationMode(.middle) }
                if let load = model.loads[server.id], !load.isHigh {
                    if !details.isEmpty { Text("·") }
                    LoadLabel(load: load)
                }
                Spacer(minLength: 8)
                if server.origin == .moorings {
                    Button(showsLog ? "Masquer les logs" : "Logs") { showsLog.toggle() }.controlSize(.small).fixedSize()
                }
                Button("Éditeur") { model.openInEditor(worktree.path) }.controlSize(.small).fixedSize()
                    .help("Ouvrir le worktree dans l'éditeur")
            }
            .font(.rowDetail).foregroundStyle(.secondary)
            if showsLog {
                LogPanel(log: Launcher.logURL(for: worktree.path, target: server.target)) { model.openLog($0) }
            }
        }
    }
}

struct OtherServersSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Autres serveurs").font(.rowDetail.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading, 10).padding(.top, 6)
            if let confirmation = model.confirmations[""] {
                ConfirmationBox(confirmation: confirmation) { model.confirmations[""] = nil }
            }
            ForEach(model.otherServers) { server in
                HStack(alignment: .top, spacing: 0) {
                    StatusDot(state: server.isUp ? .running : .starting)
                        .frame(width: Metrics.indent, height: Metrics.control, alignment: .leading)
                    LooseServerRow(
                        model: model, server: server, title: Format.title(of: server), canAdopt: server.root.name != "kubectl", section: "")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .modifier(CardBackground(isRaised: true, isHovered: false))
            }
        }
    }
}

/// A server without a worktree to launch or restart it from.
struct LooseServerRow: View {
    @ObservedObject var model: AppModel
    let server: DevServer
    let title: String
    var note: String?
    /// Offers to follow its project, or to make it part of a followed one.
    var canAdopt = false
    let section: String

    var body: some View {
        let key = server.worktree ?? server.id
        let links = Format.links(server).map { Format.Link(port: $0.port, label: ":\($0.port)") }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .help("\(server.root.cwd)\n\(server.root.args.joined(separator: " "))")
                    HStack(spacing: 4) {
                        ServerStatus(model: model, server: server, showsLoad: true)
                        if let note { Text("· " + note).foregroundStyle(.orange).fixedSize() }
                    }
                    .font(.rowDetail).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let label = model.busy[key] {
                    BusyLabel(text: label)
                } else {
                    HStack(spacing: 2) {
                        if links.count == 1 { ports(links).fixedSize().padding(.trailing, 4) }
                        if canAdopt { adoptMenu }
                        IconButton("stop.fill", "Arrêter") { model.stop(server, section: section) }
                    }
                }
            }
            if links.count > 1 { ports(links) }
            if let error = model.errors[key] { ErrorBox(text: error, dismiss: { model.errors[key] = nil }) }
        }
    }

    private func ports(_ links: [Format.Link]) -> some View {
        PortButtons(server: server, links: links) { model.url(of: server, port: $0, project: nil) }
    }

    private var adoptMenu: some View {
        Menu {
            Button("Suivre ce projet") { model.follow(server.root.cwd) }
            if !model.config.followed.isEmpty {
                Menu("Rattacher à") {
                    ForEach(model.config.followed) { project in
                        Button(project.name) { model.attach(server.root.cwd, to: project) }
                    }
                }
            }
        } label: { IconLabel(symbol: "plus") }
            .modifier(PlainMenu())
            .help("Suivre ce projet, ou le rattacher à un autre")
            .accessibilityLabel("Suivre ou rattacher")
    }
}

/// A container is only shown and stopped: how to start it is known to its compose file.
struct ContainerRow: View {
    @ObservedObject var model: AppModel
    let project: Project
    let container: Container
    let place: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "shippingbox").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(container.name).font(.system(size: 13)).lineLimit(1)
                Text(verbatim: ([place] + container.ports.prefix(4).map { ":\($0)" }).compactMap { $0 }.joined(separator: " · "))
                    .font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if let label = model.busy[container.id] {
                    BusyLabel(text: label)
                } else {
                    IconButton("stop.fill", "Arrêter") { model.askToStop(container, of: project) }
                }
            }
            .help(container.folder)
            .contextMenu {
                ForEach(container.ports, id: \.self) { port in
                    Button("Ouvrir :\(String(port))") {
                        if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            if let error = model.errors[container.id] { ErrorBox(text: error, dismiss: { model.errors[container.id] = nil }) }
        }
    }
}

// MARK: Pieces

enum Metrics {
    /// From the status dot to the names: everything about a project lines up there.
    static let indent: CGFloat = 18
    /// Side of an icon button.
    static let control: CGFloat = 26
}

extension Font {
    static let rowTitle = Font.system(size: 14)
    static let rowDetail = Font.system(size: 12)
}

/// Raised: something runs there, or it is unfolded.
struct CardBackground: ViewModifier {
    let isRaised: Bool
    let isHovered: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let fill = isRaised ? Color.white.opacity(scheme == .dark ? 0.09 : 0.75) : Color.primary.opacity(isHovered ? 0.05 : 0)
        content.background(shape.fill(fill).overlay(shape.strokeBorder(Color.primary.opacity(isRaised ? 0.08 : 0))))
    }
}

extension View {
    /// A box that stands out from the cards.
    func tinted(_ color: Color, _ opacity: Double) -> some View {
        background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(opacity)))
    }
}

/// A menu that looks like its label only.
struct PlainMenu: ViewModifier {
    func body(content: Content) -> some View {
        content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }
}

struct MenuLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Text(text).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

struct BusyLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.rowDetail).foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
        }
        .fixedSize()
    }
}

struct StatusDot: View {
    enum State { case running, starting, stopped, failed }
    let state: State

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(Color.secondary.opacity(state == .stopped ? 0.5 : 0)))
            .frame(width: 8, height: 8)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .starting: .orange
        case .stopped: .clear
        case .failed: .red
        }
    }

    private var label: String {
        switch state {
        case .running: tr("lancé")
        case .starting: tr("démarre")
        case .stopped: tr("arrêté")
        case .failed: tr("en échec")
        }
    }
}

struct AgentBadge: View {
    let isActive: Bool
    var text: String?

    var body: some View {
        Text(text ?? (isActive ? tr("agent actif") : tr("agent terminé")))
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill((isActive ? Color.orange : Color.secondary).opacity(0.18)))
    }
}

struct PortButtons: View {
    let server: DevServer
    let links: [Format.Link]
    let url: (Int) -> URL?

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(links.prefix(12), id: \.self) { link in
                Button { url(link.port).map { _ = NSWorkspace.shared.open($0) } } label: {
                    HStack(spacing: 4) {
                        Text(link.label).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
                .buttonStyle(PortStyle())
                .help("Ouvrir dans le navigateur. Clic droit pour copier l'adresse.")
                .contextMenu {
                    if let url = url(link.port) {
                        Button("Copier \(url.absoluteString)") { copy(url.absoluteString) }
                        if !server.publicPorts.contains(link.port) {
                            Text("Injoignable depuis un téléphone : n'écoute que sur localhost")
                        } else if let address = LocalNetwork.address {
                            let local = "\(url.scheme ?? "http")://\(address):\(link.port)"
                            Button("Copier \(local) (même Wi-Fi)") { copy(local) }
                        }
                    }
                }
            }
        }
    }
}

private struct PortStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(Color.accentColor.opacity(configuration.isPressed ? 0.4 : isHovered ? 0.28 : 0.16)))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

@MainActor func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Memory, and processor when it is busy; orange when it is worth a restart.
struct LoadLabel: View {
    let load: AppModel.Load

    var body: some View {
        let processor = load.processor ?? 0
        let share = Format.percent(Double(processor))
        Text(Format.memory(load.memory) + (processor >= 50 ? " · " + share : ""))
            .monospacedDigit().fixedSize()
            .foregroundStyle(load.isHigh ? Color.orange : .secondary)
            .help("Mémoire du serveur et de ses processus. Processeur : \(share) d'un cœur.")
    }
}

/// End of a server's log, updated while it is shown.
struct LogPanel: View {
    let log: URL
    let open: (URL) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(text.isEmpty ? tr("Aucun log pour l'instant") : text)
                    .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 150)
            HStack {
                Button("Tout voir") { open(log) }
                Button("Copier") { copy(text) }.disabled(text.isEmpty)
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
        .task(id: log) {
            while !Task.isCancelled {
                let (log, last) = (log, text)
                let lines = await Task.detached { Launcher.lastLines(of: log, count: 60) }.value
                if lines != last { text = lines }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

extension View {
    /// A row the arrows reach, and Return picks.
    func keyboardRow(_ isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            self
            if isSelected { Image(systemName: "return").font(.system(size: 10)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(isSelected ? 0.18 : 0)))
        .contentShape(Rectangle())
    }
}

/// A result of the search field.
struct ChoiceRow: View {
    @ObservedObject var model: AppModel
    let choice: AppModel.Choice
    let isSelected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                StatusDot(state: choice.server == nil ? .stopped : .running)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(choice.project.name).font(.rowTitle.weight(.medium))
                        if let target = choice.target { Text(target.name).font(.rowTitle) }
                    }
                    Text(Format.place(choice.worktree)).font(.rowDetail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text(action).font(.rowDetail).foregroundStyle(.secondary)
            }
            .keyboardRow(isSelected)
        }
        .buttonStyle(.plain)
    }

    private var action: String {
        if let server = choice.server { return server.ports.isEmpty ? tr("Voir les logs") : tr("Ouvrir") }
        if model.isBusy(choice.project) { return tr("en cours…") }
        return model.replaced(by: choice.target, of: choice.project, in: choice.worktree).isEmpty ? tr("Lancer") : tr("Basculer")
    }
}

/// Something to know, with what can be done about it.
struct Notice<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 6) { actions }.controlSize(.small).fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .tinted(.accentColor, 0.1)
    }
}

/// Agents that finished or need their user, one click away from their conversation.
struct CallingAgents: View {
    @ObservedObject var model: AppModel
    @State private var showsAll = false

    var body: some View {
        let agents = model.callingAgents
        // Folding a single one would save nothing.
        let shown = showsAll || agents.count <= 5 ? agents : Array(agents.prefix(4))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.bubble").foregroundStyle(Color.accentColor).frame(width: 18)
                Text(Format.calling(agents)).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                IconButton("xmark", "Masquer") { model.dismiss(agents: Set(agents.map(\.id))) }
            }
            .padding(.leading, 6)
            ForEach(shown) { agent in
                CallingAgentRow(agent: agent, place: model.place(of: agent), now: model.now) { model.show(agent: agent.id) }
            }
            if shown.count < agents.count {
                Button("Voir les \(agents.count - shown.count) autres") { showsAll = true }
                    .buttonStyle(.plain).font(.rowDetail).foregroundStyle(.secondary)
                    .padding(.leading, 32).padding(.vertical, 5)
            }
        }
        .padding(4)
        .tinted(.accentColor, 0.1)
    }
}

struct CallingAgentRow: View {
    let agent: LiveSession
    let place: String
    let now: Date
    let show: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Format.title(of: agent)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text([place, agent.need.map(Format.waiting), agent.since.map { Format.ago($0, now: now) }].compactMap { $0 }.joined(separator: " · "))
                        .font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isHovered ? .primary : .tertiary)
            }
            .padding(.leading, 32)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(isHovered ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Aller à la conversation")
    }
}

/// Left to right, on as many lines as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, point) in zip(subviews, place(subviews, width: bounds.width).points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var (x, y, lineHeight, maxX): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        for size in subviews.map({ $0.sizeThatFits(.unspecified) }) {
            if x > 0, x + size.width > width + 0.5 {
                (x, y, lineHeight) = (0, y + lineHeight + 6, 0)
            }
            points.append(CGPoint(x: x, y: y))
            maxX = max(maxX, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (points, CGSize(width: maxX, height: y + lineHeight))
    }
}

struct IconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    init(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) { IconLabel(symbol: symbol) }
            .buttonStyle(.plain)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// The look of an icon button, for menus as well.
struct IconLabel: View {
    let symbol: String
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            .foregroundStyle(isHovered && isEnabled ? .primary : .secondary)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: Metrics.control, height: Metrics.control)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(isHovered && isEnabled ? 0.09 : 0)))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

struct ConfirmationBox: View {
    let confirmation: AppModel.Confirmation
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(confirmation.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Annuler", action: dismiss)
                if let alternative = confirmation.alternative {
                    Button(alternative.button) {
                        dismiss()
                        alternative.action()
                    }
                }
                Button(confirmation.button) {
                    dismiss()
                    confirmation.action()
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .tinted(.orange, 0.14)
    }
}

/// What a repository proposes, in full: accepting it lets Moorings run these commands.
struct ProposalBox: View {
    let changes: [SharedSettings.Change]
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(SharedSettings.fileName), dans le dépôt, propose ces réglages. Une commande acceptée pourra être lancée sur ce Mac.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            ForEach(changes, id: \.self) { change in
                VStack(alignment: .leading, spacing: 1) {
                    Text(change.label).font(.rowDetail).foregroundStyle(.secondary)
                    Text(change.value).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Ignorer") { answer(false) }
                Button("Utiliser") { answer(true) }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .tinted(.accentColor, 0.1)
    }
}

struct ErrorBox: View {
    let text: String
    var onLog: (() -> Void)?
    var dismiss: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.system(size: 11)).textSelection(.enabled).lineLimit(10)
                .fixedSize(horizontal: false, vertical: true)
            if onLog != nil || dismiss != nil {
                HStack {
                    if let onLog { Button("Voir les logs", action: onLog) }
                    if let dismiss { Button("Masquer", action: dismiss) }
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .tinted(.red, 0.12)
    }
}
