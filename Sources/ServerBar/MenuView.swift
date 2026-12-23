import ServerBarCore
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel
    @State private var contentHeight: CGFloat = 100

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = model.configError { ErrorBox(text: error, dismiss: { model.configError = nil }) }
                    if model.config.projects.isEmpty { emptyState }
                    ForEach(model.config.projects) { ProjectSection(model: model, project: $0) }
                    if !model.otherServers.isEmpty { OtherServersSection(model: model) }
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
        .frame(width: 420)
    }

    private var header: some View {
        HStack {
            Text("Serveurs").font(.headline)
            Spacer()
            Menu {
                Button("Ajouter un projet…") { model.addProject() }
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
            Text("Aucun projet configuré").foregroundStyle(.secondary)
            Button("Ajouter un projet…") { model.addProject() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

struct ProjectSection: View {
    @ObservedObject var model: AppModel
    let project: Project
    @AppStorage private var isExpanded: Bool

    init(model: AppModel, project: Project) {
        self.model = model
        self.project = project
        _isExpanded = AppStorage(wrappedValue: true, "expanded:\(project.path)")
    }

    var body: some View {
        let servers = model.servers(of: project)
        let worktrees = model.worktrees[project.path] ?? []
        // Collapsed: only what runs, is changing or failed; the main checkout when nothing does.
        let active = worktrees.filter { worktree in
            servers.contains { $0.worktree == worktree.path }
                || model.busy[worktree.path] != nil || model.errors[worktree.path] != nil
        }
        let idle = worktrees.filter { !active.contains($0) }
        let visible = active + (isExpanded ? idle : active.isEmpty ? Array(idle.prefix(1)) : [])

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(project.name).font(.system(size: 12, weight: .semibold))
                Text(project.port.map { "un seul à la fois, :\(String($0))" } ?? "en parallèle")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if worktrees.count > 1 {
                    Button { isExpanded.toggle() } label: {
                        HStack(spacing: 3) {
                            Text("\(worktrees.count) worktrees")
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down").imageScale(.small)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 3)

            if let confirmation = model.confirmations[project.path] {
                ConfirmationBox(confirmation: confirmation) { model.confirmations[project.path] = nil }
            }
            ForEach(visible) { worktree in
                WorktreeRow(
                    model: model, project: project, worktree: worktree,
                    servers: servers.filter { $0.worktree == worktree.path })
            }
        }
    }
}

struct WorktreeRow: View {
    @ObservedObject var model: AppModel
    let project: Project
    let worktree: Worktree
    let servers: [DevServer]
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
                } else if !servesMainPort {
                    Button(model.portHolder(of: project) == nil ? "Lancer" : "Basculer ici") {
                        model.serve(worktree, of: project)
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy(project))
                }
            }
            ForEach(servers) { ServerLine(model: model, project: project, worktree: worktree, server: $0) }
            if let error = model.errors[worktree.path] {
                ErrorBox(text: error, onLog: { model.openLog(of: worktree.path) }) { model.errors[worktree.path] = nil }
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
            Button("Voir les logs") { model.openLog(of: worktree.path) }
        }
    }

    /// A side server (tests, preview) on another port does not prevent launching the project's own.
    private var servesMainPort: Bool {
        servers.contains { server in
            server.ports.isEmpty || project.port.map { server.ports.contains($0) } ?? true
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
        HStack(spacing: 6) {
            if server.ports.isEmpty {
                Text("démarrage…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            PortButtons(ports: server.ports) { model.open(server, port: $0, project: project) }
            Text(Format.uptime(since: server.root.start, now: model.now))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                .help("Lancé le \(server.root.start.formatted(date: .abbreviated, time: .shortened)), pid \(server.root.pid)")
            if case .agent(let active) = server.origin {
                Text(active ? "agent actif" : "agent terminé")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill((active ? Color.orange : Color.secondary).opacity(0.18)))
            }
            Spacer()
            if server.origin == .serverBar {
                IconButton("doc.text", "Voir les logs") { model.openLog(of: worktree.path) }
            }
            if project.port == nil || server.ports.contains(project.port!) {
                IconButton("arrow.clockwise", "Redémarrer") { model.restart(server, worktree, of: project) }
            }
            IconButton("stop.fill", "Arrêter") { model.stop(server, section: project.path) }
        }
        .padding(.leading, 16)
        .disabled(model.isBusy(project))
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
                    PortButtons(ports: server.ports) { model.open(server, port: $0, project: nil) }
                    Text(Format.uptime(since: server.root.start, now: model.now))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 4)
                    if model.busy[server.id] != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        if server.root.name != "kubectl" {
                            IconButton("plus", "Ajouter aux projets") { model.addProject(at: server.root.cwd) }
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

struct PortButtons: View {
    let ports: [Int]
    let open: (Int) -> Void

    var body: some View {
        ForEach(ports.prefix(4), id: \.self) { port in
            Button { open(port) } label: {
                Text(":" + String(port)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Color.accentColor).fixedSize()
            }
            .buttonStyle(.plain)
            .help("Ouvrir dans le navigateur")
        }
        if ports.count > 4 {
            Text("+\(ports.count - 4)").font(.system(size: 11)).foregroundStyle(.secondary)
                .help(ports.map(String.init).joined(separator: ", "))
        }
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
