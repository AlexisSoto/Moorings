import SwiftUI
import MooringsCore

/// What each feature of a project took, in money and time, where its requests stand, and which worktrees can go.
struct ActivityPage: View {
    @ObservedObject var model: AppModel
    let project: Project
    let close: () -> Void
    /// Worktree paths, or names for the features that have none left.
    @State private var unfolded: Set<String>
    @State private var showsAll = false
    @State private var hasCopied = false

    /// - Parameter worktree: the one to unfold.
    init(model: AppModel, project: Project, worktree: String?, close: @escaping () -> Void) {
        self.model = model
        self.project = project
        self.close = close
        _unfolded = State(initialValue: worktree.map { [$0] } ?? [])
    }

    private var features: [Feature]? { model.features[project.path] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let confirmation = model.confirmations[project.path] {
                ConfirmationBox(confirmation: confirmation) { model.confirmations[project.path] = nil }
                    .padding([.horizontal, .top], 12)
            }
            if let features {
                FittingScroll(maxHeight: 520) { list(features) }
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Lecture de l'historique des agents…").font(.rowDetail).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }
            if !cleanable.isEmpty {
                Divider()
                footer
            }
        }
        .task {
            await model.loadActivity(of: project)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                await model.loadActivity(of: project, maxAge: 60)
            }
        }
        .task {
            while !Task.isCancelled {
                await model.loadRequests(of: [project], maxAge: 60)
                await model.loadActivity(of: project, maxAge: 60)
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            IconButton("chevron.left", "Retour", action: close)
            Text(project.name).font(.rowTitle.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let features {
                VStack(alignment: .trailing, spacing: 1) {
                    CostLabel(
                        tokens: features.reduce(Tokens()) { $0 + $1.tokens }, cost: features.reduce(Cost()) { $0 + $1.cost },
                        seconds: Feature.seconds(of: features), isStrong: true)
                    Text("coût API · travail des agents").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func list(_ features: [Feature]) -> some View {
        let current = features.filter { $0.worktree != nil }
        let past = features.filter { $0.worktree == nil }
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(current) { row($0) }
            if !past.isEmpty {
                Text("Sans worktree").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 8).padding(.top, 8)
                ForEach(showsAll ? past : Array(past.prefix(8))) { row($0) }
                if past.count > 8, !showsAll {
                    Button("Voir les \(past.count - 8) autres") { showsAll = true }
                        .buttonStyle(.link).font(.system(size: 11)).padding(.leading, 22).padding(.vertical, 4)
                }
            }
            if let problem = model.requestProblems[project.path] {
                Label(problem, systemImage: "wifi.exclamationmark").font(.rowDetail).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 6)
                    .help("Les PR et MR sont lues avec gh et glab, avec les comptes auxquels ils sont connectés.")
            }
        }
        .padding(8)
    }

    private func row(_ feature: Feature) -> some View {
        let key = feature.worktree?.path ?? feature.name
        return FeatureRow(model: model, project: project, feature: feature, isUnfolded: unfolded.contains(key)) {
            unfolded.formSymmetricDifference([key])
        }
    }

    // MARK: Cleaning

    /// Whether a worktree is finished comes from git and the requests, read more often than it is inspected.
    private var cleanups: [Cleanup] {
        (model.worktrees[project.path] ?? []).compactMap { worktree in
            guard var cleanup = model.cleanups[worktree.path] else { return nil }
            cleanup.worktree = worktree
            return cleanup
        }
    }
    /// The finished ones, or all of them for an agent to sort out.
    private var cleanable: [Cleanup] {
        let finished = cleanups.filter { $0.worktree.outcome != nil }
        return finished.isEmpty ? cleanups : finished
    }

    private var footer: some View {
        let ready = cleanups.filter(\.isReady)
        return HStack(spacing: 8) {
            Button(hasCopied ? "Copié" : "Copier pour un agent (\(cleanable.count))") {
                copy(Cleaner.prompt(cleanable, of: project))
                hasCopied = true
            }
            .help("Une consigne à coller dans un agent : la liste des worktrees, leur état, et l'interdiction de perdre quoi que ce soit.")
            Spacer()
            if !ready.isEmpty {
                Button(ready.count > 1 ? "Supprimer les \(ready.count) terminés…" : "Supprimer le terminé…") {
                    model.remove(ready, of: project)
                }
                .disabled(model.isBusy(project))
                .help(ready.map(\.worktree.name).joined(separator: "\n"))
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }
    }
}

private struct FeatureRow: View {
    @ObservedObject var model: AppModel
    let project: Project
    let feature: Feature
    let isUnfolded: Bool
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isUnfolded ? 90 : 0)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(feature.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            let need = feature.need(now: model.now)
                            if feature.isWorking || feature.isWaiting(now: model.now) {
                                SessionBadge(isWorking: feature.isWorking && need == nil, need: need)
                            }
                        }
                        Text(subtitle).font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if !feature.sessions.isEmpty { CostLabel(tokens: feature.tokens, cost: feature.cost, seconds: feature.seconds) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(feature.worktree?.path ?? "")
            if isUnfolded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(feature.requests, id: \.url) { RequestLine(request: $0, showsRepository: feature.requests.count > 1) }
                    ForEach(feature.sessions.prefix(8)) { SessionLine(session: $0, now: model.now) }
                    if feature.sessions.count > 8 {
                        Text("et \(Format.sessions(feature.sessions.count - 8)) avant").font(.rowDetail).foregroundStyle(.secondary)
                    }
                    if let cleanup { cleaning(cleanup) }
                }
                .padding(.leading, 17)
            }
            if let path = feature.worktree?.path, let error = model.errors[path] {
                ErrorBox(text: error, dismiss: { model.errors[path] = nil })
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(isUnfolded ? 0.05 : isHovered ? 0.04 : 0)))
        .onHover { isHovered = $0 }
    }

    private var cleanup: Cleanup? { feature.worktree.flatMap { model.cleanups[$0.path] } }

    private var subtitle: String {
        var parts: [String] = []
        if feature.worktree?.outcome != nil { parts.append(tr("terminé")) }
        parts += Format.states(feature.requests.filter { $0.isOpen || feature.worktree?.outcome == nil })
        parts.append(feature.sessions.isEmpty ? tr("aucun agent") : Format.sessions(feature.sessions.count))
        if let date = feature.lastWork { parts.append(Format.ago(date, now: model.now)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func cleaning(_ cleanup: Cleanup) -> some View {
        Divider()
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Label(feature.worktree?.outcome.map(Format.outcome) ?? tr("Pas encore fusionnée"), systemImage: "arrow.triangle.merge")
                if cleanup.isSafe {
                    Label("Rien à perdre dans le dossier", systemImage: "checkmark.circle")
                } else {
                    ForEach(cleanup.blockers, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                }
                if cleanup.localCommits > 0 {
                    Label(tr(cleanup.localCommits, one: "1 commit sur aucun dépôt distant, dans la branche",
                             many: "\(cleanup.localCommits) commits sur aucun dépôt distant, dans la branche"), systemImage: "arrow.triangle.branch")
                }
            }
            .font(.rowDetail).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let label = model.busy[cleanup.id] {
                Text(label).font(.rowDetail).foregroundStyle(.secondary)
                ProgressView().controlSize(.small)
            } else if cleanup.isSafe {
                Button("Supprimer le worktree…") { model.remove([cleanup], of: project) }.controlSize(.small).fixedSize()
            } else {
                Button("Copier pour un agent") { copy(Cleaner.prompt([cleanup], of: project)) }.controlSize(.small).fixedSize()
            }
        }
    }
}

private struct SessionLine: View {
    let session: AgentSession
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title ?? tr("Session sans titre")).font(.system(size: 12)).lineLimit(1)
                Text("\(session.agent) · \(session.isActive ? tr("commencée \(Format.ago(session.start, now: now))") : Format.ago(session.end, now: now))")
                    .font(.rowDetail).foregroundStyle(.secondary)
            }
            if let live = session.live, live.isWorking || live.isWaiting(now: now) { SessionBadge(isWorking: live.isWorking, need: live.need) }
            Spacer(minLength: 4)
            CostLabel(tokens: session.tokens, cost: session.cost, seconds: session.spans.seconds)
        }
    }
}

/// A pull or merge request, opened by a click.
private struct RequestLine: View {
    let request: ChangeRequest
    let showsRepository: Bool

    var body: some View {
        Button { URL(string: request.url).map { _ = NSWorkspace.shared.open($0) } } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(request.title).font(.system(size: 12)).foregroundStyle(Color.accentColor).lineLimit(1)
                Text((showsRepository ? (request.repository as NSString).lastPathComponent + " · " : "") + Format.state(request) + " · " + tr("vers \(request.base)"))
                    .font(.system(size: 11)).foregroundStyle(request.isOpen && request.checks == .failed ? Color.red : .secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(request.url)
    }
}

/// An agent at work, or one that waits for its user.
private struct SessionBadge: View {
    let isWorking: Bool
    let need: LiveSession.Need?

    var body: some View { AgentBadge(isActive: isWorking, text: isWorking ? nil : Format.waiting(for: need)) }
}

/// Price of the tokens, then the time agents worked.
private struct CostLabel: View {
    let tokens: Tokens
    let cost: Cost
    let seconds: Int
    var isStrong = false

    var body: some View {
        HStack(spacing: 6) {
            Text(Format.money(cost)).fontWeight(isStrong ? .semibold : .medium)
            Text(Format.duration(seconds)).foregroundStyle(.secondary).frame(minWidth: 50, alignment: .trailing)
        }
        .font(.rowDetail).monospacedDigit().fixedSize()
        .help("""
        \(Format.money(cost)) au tarif public de l'API : une mesure, pas ta facture si tu as un abonnement\(cost.isPartial ? "\n" + tr("Prix inconnu pour une partie des modèles") : "")
        \(Format.tokens(tokens.total)) tokens : \(Format.tokens(tokens.input + tokens.cacheWrite)) lus, \(Format.tokens(tokens.output)) écrits
        Plus \(Format.tokens(tokens.cacheRead)) relus depuis le cache, environ dix fois moins chers
        Temps de travail des agents : \(Format.duration(seconds)), pauses de plus de 10 min exclues
        """)
    }
}

/// As tall as its content, up to a limit.
struct FittingScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 100

    var body: some View {
        ScrollView {
            content.background(GeometryReader { proxy in
                Color.clear
                    .onAppear { height = proxy.size.height }
                    .onChange(of: proxy.size.height) { height = $1 }
            })
        }
        .frame(height: min(height, maxHeight))
    }
}
