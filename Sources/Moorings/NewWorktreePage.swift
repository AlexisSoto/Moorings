import SwiftUI
import MooringsCore

/// A branch, new or not, gets a worktree with its shared files, then a server or the editor.
struct NewWorktreePage: View {
    /// What a click creates.
    private enum Row: Identifiable {
        case new(String, base: String)
        case existing(Branch)

        var id: String { branch }
        var branch: String {
            switch self {
            case .new(let name, _): name
            case .existing(let branch): branch.name
            }
        }
    }

    @ObservedObject var model: AppModel
    let project: Project
    @State var text = ""
    let close: () -> Void
    @AppStorage("newWorktreeStarts") private var starts = true
    @AppStorage("newWorktreeOpensEditor") private var opensEditor = false
    /// Nil until a row is pointed at.
    @State private var pointed: Int?
    /// Following the pointer would move the list under it.
    @State private var byKeyboard = false
    @FocusState private var isTyping: Bool

    var body: some View {
        let branches = model.branches[project.path]
        let rows = branches.map(rows) ?? []
        let key = AppModel.creationKey(project)
        let taken = branches.map { !name.isEmpty && isTaken(name, $0) } ?? false
        let selected = selected(taken)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconButton("chevron.left", "Retour", action: close)
                TextField("Nouvelle branche de \(project.name), ou une existante", text: $text)
                    .textFieldStyle(.plain)
                    .font(.rowTitle)
                    .focused($isTyping)
                    .onChange(of: text) { pointed = nil }
                    .onSubmit { if let selected, rows.indices.contains(selected) { create(rows[selected]) } }
                    .onKeyPress(.downArrow) { move(1, from: selected, in: rows) }
                    .onKeyPress(.upArrow) { move(-1, from: selected, in: rows) }
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Divider()
            if let error = model.errors[key] {
                ErrorBox(text: error, dismiss: { model.errors[key] = nil }).padding([.horizontal, .top], 12)
            }
            if taken, !rows.isEmpty {
                Text("« \(name) » a déjà un worktree").font(.rowDetail).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 14)
            }
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            button(row, isSelected: index == selected)
                                .onHover { if $0 { (byKeyboard, pointed) = (false, index) } }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 260)
                .disabled(model.busy[key] != nil)
                .onChange(of: pointed) { if byKeyboard, let pointed, rows.indices.contains(pointed) { list.scrollTo(rows[pointed].id) } }
            }
            .overlay {
                if branches == nil {
                    ProgressView().controlSize(.small)
                } else if rows.isEmpty {
                    Text(text.isEmpty ? "Tape le nom d'une branche" : "« \(name) » a déjà un worktree").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack(spacing: 14) {
                let switches = !model.replaced(by: model.lastTarget(of: project), of: project, in: nil).isEmpty
                Toggle(switches ? "Basculer le serveur" : "Lancer le serveur", isOn: $starts)
                    .help(switches ? "Arrête celui qui tient le port" : "")
                Toggle("Ouvrir dans l'éditeur", isOn: $opensEditor)
                Spacer()
                if let label = model.busy[key] { BusyLabel(text: label) }
            }
            .toggleStyle(.checkbox)
            .font(.rowDetail)
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .task {
            isTyping = true
            await model.loadBranches(of: project)
        }
    }

    /// Return must not create anything on an empty field, nor on a branch other than the one typed.
    private func selected(_ taken: Bool) -> Int? { pointed ?? (name.isEmpty || taken ? nil : 0) }

    private func isTaken(_ name: String, _ list: BranchList) -> Bool {
        list.local.contains(name) && !list.free.contains { $0.name == name }
    }

    /// `origin/feat` is `feat`, once the branches are known.
    private var name: String {
        let typed = Creator.name(from: text)
        return model.branches[project.path]?.localName(typed) ?? typed
    }

    /// The new branch first: it is what one comes for. An exact match takes its place.
    private func rows(_ list: BranchList) -> [Row] {
        let name = name
        let words = text.split(separator: " ")
        let found = list.free.filter { branch in
            branch.name == name || words.allSatisfy { branch.name.localizedStandardContains($0) }
        }
        let exact = found.filter { $0.name == name }
        let first: [Row] = name.isEmpty || !exact.isEmpty || list.local.contains(name) ? [] : [.new(name, base: list.base)]
        return first + (exact + found.filter { $0.name != name }).map(Row.existing)
    }

    private func button(_ row: Row, isSelected: Bool) -> some View {
        Button { create(row) } label: {
            HStack(spacing: 8) {
                switch row {
                case .new(let name, let base):
                    Image(systemName: "plus").frame(width: 16)
                    Text("Créer « \(name) »").font(.rowTitle.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("à partir de \(base)").font(.rowDetail).foregroundStyle(.secondary).fixedSize()
                case .existing(let branch):
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).frame(width: 16)
                    Text(branch.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text([branch.remote, branch.lastCommit.map { Format.ago($0, now: model.now) }].compactMap { $0 }.joined(separator: " · "))
                        .font(.rowDetail).foregroundStyle(.secondary).fixedSize()
                }
            }
            .keyboardRow(isSelected)
        }
        .buttonStyle(.plain)
    }

    private func move(_ offset: Int, from selected: Int?, in rows: [Row]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        byKeyboard = true
        pointed = selected.map { ($0 + offset + rows.count) % rows.count } ?? (offset > 0 ? 0 : rows.count - 1)
        return .handled
    }

    private func create(_ row: Row) {
        Task {
            if await model.createWorktree(row.branch, of: project, starts: starts, opensEditor: opensEditor) { close() }
        }
    }
}
