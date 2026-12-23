import ServerBarCore
import SwiftUI

struct MenuView: View {
    enum Page { case servers, follow }

    @ObservedObject var model: AppModel
    @State var page = Page.servers
    @State private var contentHeight: CGFloat = 100

    var body: some View {
        VStack(spacing: 0) {
            if page == .follow {
                FollowPage(model: model) { page = .servers }
            } else {
                header
                Divider()
                servers
            }
        }
        .frame(width: 420)
        .onDisappear { page = .servers }
    }

    private var servers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let error = model.configError { ErrorBox(text: error, dismiss: { model.configError = nil }) }
                if model.config.followed.isEmpty { emptyState }
                ForEach(model.config.followed) { ProjectSection(model: model, project: $0) }
                if !model.otherServers.isEmpty {
                    if !model.config.followed.isEmpty { Divider() }
                    OtherServersSection(model: model)
                }
            }
            .padding(12)
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { contentHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { contentHeight = $1 }
            })
        }
        .frame(height: min(contentHeight, 620))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Serveurs").font(.headline)
            Spacer()
            IconButton("plus", "Suivre un projet") { page = .follow }
            Menu {
                Button("Modifier la config") { model.openConfig() }
                Toggle("Ouvrir au démarrage du Mac", isOn: Binding(
                    get: { model.opensAtLogin }, set: { _ in model.toggleOpenAtLogin() }))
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
    @AppStorage private var isExpanded: Bool

    init(model: AppModel, project: Project) {
        self.model = model
        self.project = project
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
                    servers: servers.filter { $0.worktree == worktree.path }, isProjectExpanded: isExpanded)
            }
        }
    }

    @ViewBuilder private var projectActions: some View {
        Button("Ouvrir dans l'éditeur") { model.openInEditor(project.root) }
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
                Menu(title) {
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
            }
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(model.isBusy(project))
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
                ErrorBox(text: error, onLog: { model.openLog(of: worktree.path, project: project) }) { model.errors[worktree.path] = nil }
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
            Button("Ouvrir dans l'éditeur") { model.openInEditor(worktree.path) }
            Button("Afficher dans le Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktree.path)
            }
            Button("Copier le chemin") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(worktree.path, forType: .string)
            }
            Button("Voir les logs") { model.openLog(of: worktree.path, project: project) }
        }
    }

    private var subtitle: String {
        var parts = [worktree.branch]
        if let date = worktree.lastActivity { parts.append(Format.ago(date, now: model.now)) }
        if worktree.changes > 0 { parts.append("\(worktree.changes) modif\(worktree.changes > 1 ? "s" : "")") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ServerLine: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let server: DevServer

    var body: some View {
        let links = Format.links(server)
        VStack(alignment: .leading, spacing: 2) {
            // Several named apps do not fit next to the controls.
            if links.count > 2 { ports(links) }
            HStack(spacing: 6) {
                if links.count <= 2 { ports(links) }
                details
            }
        }
        .padding(.leading, 16)
        .disabled(model.isBusy(project))
    }

    private func ports(_ links: [Format.Link]) -> some View {
        PortButtons(links: links) { model.open(server, port: $0, project: project) }
    }

    @ViewBuilder private var details: some View {
        if server.ports.isEmpty {
            Text("\(server.target.map { $0 + " " } ?? "")démarre…").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Text(Format.uptime(since: server.root.start, now: model.now))
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            .help("Lancé le \(server.root.start.formatted(date: .abbreviated, time: .shortened)), pid \(server.root.pid)")
        if case .agent(let active) = server.origin {
            AgentBadge(isActive: active)
        }
        Spacer()
        if server.origin == .serverBar {
            IconButton("doc.text", "Voir les logs") {
                model.openLog(of: worktree.path, project: project, target: .some(server.target))
            }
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
                HStack(spacing: 6) {
                    StatusDot(state: .running)
                    Text(Format.title(of: server)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        .help("\(server.root.cwd)\n\(server.root.args.joined(separator: " "))")
                    PortButtons(links: Format.links(server)) { model.open(server, port: $0, project: nil) }
                    Text(Format.uptime(since: server.root.start, now: model.now))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 4)
                    if model.busy[server.id] != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        if server.root.name != "kubectl" {
                            IconButton("plus", "Suivre ce projet") { model.follow(server.root.cwd) }
                        }
                        IconButton("stop.fill", "Arrêter") { model.stop(server, section: "") }
                    }
                }
                .padding(.horizontal, 8)
                if let error = model.errors[server.id] {
                    ErrorBox(text: error, dismiss: { model.errors[server.id] = nil })
                }
            }
        }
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

    var body: some View {
        Text(isActive ? "agent actif" : "agent terminé")
            .font(.system(size: 10, weight: .medium)).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill((isActive ? Color.orange : Color.secondary).opacity(0.18)))
    }
}

struct PortButtons: View {
    let links: [Format.Link]
    let open: (Int) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(links.prefix(12), id: \.self) { link in
                Button { open(link.port) } label: {
                    Text(link.label).font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Color.accentColor).fixedSize()
                }
                .buttonStyle(.plain)
                .help("Ouvrir dans le navigateur")
            }
        }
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
