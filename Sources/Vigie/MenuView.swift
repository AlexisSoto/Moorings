import SwiftUI
import VigieCore

struct MenuView: View {
    enum Page: Equatable {
        case servers, follow
        /// Of a project, by path.
        case activity(String, worktree: String?)
    }

    @ObservedObject var model: AppModel
    @State var page = Page.servers
    @State var search = ""
    var close: () -> Void = {}
    @State private var selected = 0
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(spacing: 0) {
            if page == .follow {
                FollowPage(model: model) { page = .servers }
            } else if case .activity(let path, let worktree) = page, let project = model.config.followed.first(where: { $0.path == path }) {
                ActivityPage(model: model, project: project, worktree: worktree) { page = .servers }
            } else {
                header
                Divider()
                servers
            }
        }
        .frame(width: 420)
    }

    private var choices: [AppModel.Choice] { search.allSatisfy(\.isWhitespace) ? [] : model.choices(matching: search) }

    private var servers: some View {
        FittingScroll(maxHeight: 620) {
            VStack(alignment: .leading, spacing: 10) {
                if let error = model.configError { ErrorBox(text: error, dismiss: { model.configError = nil }) }
                if search.allSatisfy(\.isWhitespace) { overview } else { results }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var overview: some View {
        let finished = model.agents.filter { model.finished.contains($0.id) }
        if let agent = finished.first {
            Notice(symbol: "checkmark.bubble", text: finished.count > 1
                ? Format.finished(finished.count) : "« \(Format.title(of: agent)) » a fini") {
                if finished.count > 1 {
                    Menu("Voir") {
                        ForEach(finished) { agent in
                            Button("\(Format.title(of: agent)) (\(model.place(of: agent)))") { model.show(agent: agent.id) }
                        }
                    }
                } else {
                    Button("Voir") { model.show(agent: agent.id) }
                }
            }
            .help(finished.map(model.place).joined(separator: "\n"))
        }
        if !model.restorable.isEmpty {
            let count = model.restorable.count
            Notice(symbol: "arrow.counterclockwise", text: count > 1
                ? "\(count) serveurs tournaient avant le redémarrage du Mac" : "1 serveur tournait avant le redémarrage du Mac") {
                Button("Ignorer") { model.forgetSession() }
                Button("Relancer") { model.restoreSession() }
            }
            .help(names(model.restorable.map { ($0.worktree, $0.target) }))
        }
        if !model.orphans.isEmpty {
            let (count, memory) = (model.orphans.count, model.orphans.compactMap { model.loads[$0.id]?.memory }.reduce(0, +))
            Notice(symbol: "moon.zzz", text: (count > 1 ? "\(count) serveurs laissés par des agents terminés" : "1 serveur laissé par un agent terminé")
                + (memory > 0 ? " · " + Format.memory(memory) : "")) {
                Button(count > 1 ? "Tout arrêter" : "Arrêter") { model.stopOrphans() }
            }
            .help(names(model.orphans.map { ($0.worktree ?? $0.root.cwd, nil) }))
        }
        if model.config.followed.isEmpty { emptyState }
        ForEach(model.config.followed) { project in
            ProjectSection(model: model, project: project) { page = .activity(project.path, worktree: $0) }
        }
        if !model.otherServers.isEmpty {
            if !model.config.followed.isEmpty { Divider() }
            OtherServersSection(model: model)
        }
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
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Réglages")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearching)
                    .onSubmit { if let first = found.first, !words.isEmpty { toggle(first) } }
                Button("Terminé", action: close)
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
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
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
                if !parent.isEmpty { Text(parent).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 4)
                if candidate.hasActiveAgent {
                    AgentBadge(isActive: true)
                } else {
                    Text(Format.lastUse(candidate, now: now)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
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
        .accessibilityLabel("\(isFollowed ? "Ne plus suivre" : "Suivre") \(candidate.project.name)")
    }
}

struct ProjectSection: View {
    @ObservedObject var model: AppModel
    let project: Project
    /// Opens the activity page, on a worktree or on none.
    let showActivity: (String?) -> Void
    @AppStorage private var isExpanded: Bool

    init(model: AppModel, project: Project, showActivity: @escaping (String?) -> Void) {
        self.model = model
        self.project = project
        self.showActivity = showActivity
        _isExpanded = AppStorage(wrappedValue: false, "open:\(project.path)")
    }

    var body: some View {
        let servers = model.servers(of: project)
        let worktrees = model.worktrees[project.path] ?? []
        // Collapsed: only what runs, is changing or failed, so that every project stays in sight.
        let active = worktrees.filter { worktree in
            servers.contains { $0.worktree == worktree.path }
                || model.busy[worktree.path] != nil || model.errors[worktree.path] != nil
        }
        let visible = active + (isExpanded ? worktrees.filter { !active.contains($0) } : [])

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button { isExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0)).foregroundStyle(.secondary)
                        Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if worktrees.count > 1 {
                            Text("\(worktrees.count) worktrees").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        // What a click on the button launches.
                        if !isExpanded, let last = model.lastChoice(of: project), worktrees.count > 1 || last.target != nil {
                            Text(([worktrees.count > 1 ? last.worktree.name : nil, last.target?.name] as [String?]).compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(project.port.map { "Un seul worktree à la fois, port \($0)" } ?? project.path)
                .accessibilityLabel("\(project.name), \(isExpanded ? "replier" : "déplier")")
                if !isExpanded { LaunchMenu(model: model, project: project, worktrees: worktrees) }
            }
            .frame(minHeight: 24)
            .contextMenu { projectActions }

            if let confirmation = model.confirmations[project.path] {
                ConfirmationBox(confirmation: confirmation) { model.confirmations[project.path] = nil }
            }
            ForEach(visible) { worktree in
                WorktreeRow(
                    model: model, project: project, worktree: worktree,
                    servers: servers.filter { $0.worktree == worktree.path }, isProjectExpanded: isExpanded,
                    showActivity: { showActivity(worktree.path) })
            }
            ForEach(model.attachedServers(of: project), id: \.server.id) { annex, server in
                LooseServerRow(
                    model: model, server: server, title: Format.title(of: server, in: annex),
                    note: annex.isDeleted ? "worktree supprimé" : nil, section: project.path)
            }
            if isExpanded { activityLink(worktrees) }
        }
    }

    private func activityLink(_ worktrees: [Worktree]) -> some View {
        let finished = worktrees.filter { $0.outcome != nil }.count
        return Button { showActivity(nil) } label: {
            HStack(spacing: 4) {
                Text("Activité et nettoyage" + (finished > 0 ? " · " + Format.count(finished, "terminé") : ""))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.leading, 24).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Temps et coût des agents par feature, PR et MR, worktrees à supprimer")
    }

    @ViewBuilder private var projectActions: some View {
        Button("Activité et nettoyage") { showActivity(nil) }
        Button("Ouvrir dans l'éditeur") { model.openInEditor(project.root) }
        Button("Réglages du projet…") { model.openSettings(project.path) }
        Divider()
        Button("Monter") { model.move(project, by: -1) }.disabled(!model.canMove(project, by: -1))
        Button("Descendre") { model.move(project, by: 1) }.disabled(!model.canMove(project, by: 1))
        Divider()
        Button("Ne plus suivre") { model.unfollow(project.path) }
    }
}

/// Launches any of `worktrees`: a plain button when there is nothing to choose, else a menu of worktrees, then of apps.
struct LaunchMenu: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktrees: [Worktree]
    var isServing = false

    var body: some View {
        let targets = model.targets[project.path] ?? []
        let title = isServing && !targets.isEmpty ? "Lancer aussi" : model.replaced(by: nil, of: project).isEmpty ? "Lancer" : "Basculer"
        Group {
            if worktrees.count == 1, targets.isEmpty {
                if !model.isRunning(nil, in: worktrees[0], of: project) {
                    Button(title) { model.serve(worktrees[0], of: project) }
                }
            } else if !worktrees.isEmpty {
                if let last = model.lastChoice(of: project), worktrees.contains(last.worktree) {
                    Menu(title) { menu(targets) } primaryAction: { model.pick(last) }
                        .help("Relancer \(([last.target?.name, last.worktree.name] as [String?]).compactMap { $0 }.joined(separator: " depuis "))")
                } else {
                    Menu(title) { menu(targets) }
                }
            }
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(model.isBusy(project))
    }

    @ViewBuilder private func menu(_ targets: [Target]) -> some View {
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
        Divider()
        ForEach(targets) { target in
            Button(target.name + target.ports.map { "  :\($0)" }.joined()) {
                model.serve(worktree, target: target, of: project)
            }
            .disabled(model.isRunning(target, in: worktree, of: project))
        }
    }

    private func label(_ worktree: Worktree) -> String {
        let name = worktree.name == worktree.branch ? worktree.name : "\(worktree.name) (\(worktree.branch))"
        return name + (worktree.lastActivity.map { " · " + Format.ago($0, now: model.now) } ?? "")
    }
}

struct WorktreeRow: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let servers: [DevServer]
    /// Collapsed, the project's own button launches; a failed worktree keeps one to retry.
    let isProjectExpanded: Bool
    let showActivity: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StatusDot(state: servers.isEmpty ? .stopped : servers.allSatisfy { $0.ports.isEmpty } ? .starting : .running)
                VStack(alignment: .leading, spacing: 1) {
                    Text(worktree.name).font(.system(size: 13, weight: servers.isEmpty ? .regular : .medium)).lineLimit(1)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if let label = model.busy[worktree.path] {
                    Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                } else if isProjectExpanded || servers.isEmpty {
                    LaunchMenu(model: model, project: project, worktrees: [worktree], isServing: !servers.isEmpty)
                }
            }
            ForEach(servers) { ServerLine(model: model, project: project, worktree: worktree, server: $0) }
            if let error = model.errors[worktree.path] {
                ErrorBox(text: error, onLog: { model.openLog(model.latestLog(of: worktree.path, project: project)) }) { model.errors[worktree.path] = nil }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.primary.opacity(servers.isEmpty ? (isHovered ? 0.05 : 0) : 0.07)))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help(worktree.path)
        .contextMenu {
            Button(worktree.isMain ? "Activité" : "Activité et nettoyage", action: showActivity)
            if let request = worktree.request, let url = URL(string: request.url) {
                Button("Ouvrir la \(Format.state(request))") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Ouvrir dans l'éditeur") { model.openInEditor(worktree.path) }
            Button("Afficher dans le Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path)
            }
            Button("Copier le chemin") { copy(worktree.path) }
            Divider()
            Button("Voir les logs") { model.openLog(model.latestLog(of: worktree.path, project: project)) }
                .disabled(model.latestLog(of: worktree.path, project: project) == nil)
            Button("Voir les logs du lancement précédent") { model.openLog(model.previousLog(of: worktree.path, project: project)) }
                .disabled(model.previousLog(of: worktree.path, project: project) == nil)
        }
    }

    private var subtitle: String {
        var parts = [worktree.branch]
        if let date = worktree.lastActivity { parts.append(Format.ago(date, now: model.now)) }
        if worktree.changes > 0 { parts.append("\(worktree.changes) modif\(worktree.changes > 1 ? "s" : "")") }
        if worktree.outcome != nil { parts.append("terminé") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ServerLine: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let server: DevServer
    @State private var showsLog = false

    var body: some View {
        let links = Format.links(server)
        VStack(alignment: .leading, spacing: 2) {
            // Several named apps do not fit next to the controls.
            if links.count > 2 { ports(links) }
            HStack(spacing: 6) {
                if links.count <= 2 { ports(links) }
                details
            }
            if showsLog {
                LogPanel(log: Launcher.logURL(for: worktree.path, target: server.target)) { model.openLog($0) }
            }
        }
        .padding(.leading, 16)
        .disabled(model.isBusy(project))
    }

    private func ports(_ links: [Format.Link]) -> some View {
        PortButtons(server: server, links: links) { model.url(of: server, port: $0, project: project) }
    }

    @ViewBuilder private var details: some View {
        if server.ports.isEmpty {
            Text("\(server.target.map { $0 + " " } ?? "")démarre…").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Text(Format.uptime(since: server.root.start, now: model.now))
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            .help("Lancé le \(server.root.start.formatted(date: .abbreviated, time: .shortened)), pid \(server.root.pid)")
        LoadLabel(load: model.loads[server.id])
        if case .agent(let active) = server.origin {
            AgentBadge(isActive: active)
        }
        Spacer()
        if server.origin == .vigie {
            IconButton(showsLog ? "doc.text.fill" : "doc.text", showsLog ? "Masquer les logs" : "Voir les logs") { showsLog.toggle() }
        }
        if project.port == nil || server.ports.contains(project.port!) {
            IconButton("arrow.clockwise", "Redémarrer") { model.restart(server, worktree, of: project) }
        }
        IconButton("stop.fill", "Arrêter") { model.stop(server, section: project.path) }
    }
}

struct OtherServersSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Autres serveurs").font(.system(size: 12, weight: .semibold))
            if let confirmation = model.confirmations[""] {
                ConfirmationBox(confirmation: confirmation) { model.confirmations[""] = nil }
            }
            ForEach(model.otherServers) { server in
                LooseServerRow(model: model, server: server, title: Format.title(of: server), canAdopt: server.root.name != "kubectl", section: "")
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
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusDot(state: server.ports.isEmpty ? .starting : .running)
                Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    .help("\(server.root.cwd)\n\(server.root.args.joined(separator: " "))")
                PortButtons(server: server, links: Format.links(server).map { Format.Link(port: $0.port, label: ":\($0.port)") }) {
                    model.url(of: server, port: $0, project: nil)
                }
                Text(Format.uptime(since: server.root.start, now: model.now))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(.orange).fixedSize() }
                LoadLabel(load: model.loads[server.id])
                Spacer(minLength: 4)
                if model.busy[key] != nil {
                    ProgressView().controlSize(.small)
                } else {
                    if canAdopt { adoptMenu }
                    IconButton("stop.fill", "Arrêter") { model.stop(server, section: section) }
                }
            }
            .padding(.horizontal, 8)
            if let error = model.errors[key] { ErrorBox(text: error, dismiss: { model.errors[key] = nil }) }
        }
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
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Suivre ce projet, ou le rattacher à un autre")
        .accessibilityLabel("Suivre ou rattacher")
    }
}

// MARK: Pieces

struct StatusDot: View {
    enum State { case running, starting, stopped }
    let state: State

    var body: some View {
        Circle()
            .fill(state == .running ? Color.green : state == .starting ? .orange : .clear)
            .overlay(Circle().strokeBorder(Color.secondary.opacity(state == .stopped ? 0.5 : 0)))
            .frame(width: 8, height: 8)
            .accessibilityLabel(state == .running ? "lancé" : state == .starting ? "démarre" : "arrêté")
    }
}

struct AgentBadge: View {
    let isActive: Bool
    var text: String?

    var body: some View {
        Text(text ?? (isActive ? "agent actif" : "agent terminé"))
            .font(.system(size: 10, weight: .medium)).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill((isActive ? Color.orange : Color.secondary).opacity(0.18)))
    }
}

struct PortButtons: View {
    let server: DevServer
    let links: [Format.Link]
    let url: (Int) -> URL?

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(links.prefix(12), id: \.self) { link in
                Button { url(link.port).map { _ = NSWorkspace.shared.open($0) } } label: {
                    Text(link.label).font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Color.accentColor).fixedSize()
                }
                .buttonStyle(.plain)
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

@MainActor func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Memory, and processor when it is busy; orange when it is worth a restart.
struct LoadLabel: View {
    let load: AppModel.Load?

    var body: some View {
        if let load {
            let processor = load.processor ?? 0
            Text(Format.memory(load.memory) + (processor >= 50 ? " · \(processor) %" : ""))
                .font(.system(size: 11)).monospacedDigit().fixedSize()
                .foregroundStyle(load.memory >= 3_000_000_000 || processor >= 150 ? Color.orange : .secondary)
                .help("Mémoire du serveur et de ses processus. Processeur : \(processor) % d'un cœur.")
        }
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
                Text(text.isEmpty ? "Aucun log pour l'instant" : text)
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
                        Text(choice.project.name).font(.system(size: 13, weight: .medium))
                        if let target = choice.target { Text(target.name).font(.system(size: 13)) }
                    }
                    Text(place).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text(action).font(.system(size: 11)).foregroundStyle(.secondary)
                if isSelected { Image(systemName: "return").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(isSelected ? 0.18 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var place: String {
        let worktree = choice.worktree
        return worktree.name == worktree.branch || worktree.branch.isEmpty ? worktree.name : "\(worktree.name) · \(worktree.branch)"
    }

    private var action: String {
        if choice.server != nil { return "Ouvrir" }
        if model.isBusy(choice.project) { return "en cours…" }
        return model.replaced(by: choice.target, of: choice.project).isEmpty ? "Lancer" : "Basculer"
    }
}

/// Something to know, with what can be done about it.
struct Notice<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 6) { actions }.controlSize(.small).fixedSize()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.1)))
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
                (x, y, lineHeight) = (0, y + lineHeight + 3, 0)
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
    let label: String
    let action: () -> Void

    init(_ symbol: String, _ label: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.14)))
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.red.opacity(0.12)))
    }
}
