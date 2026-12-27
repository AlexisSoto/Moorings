import SwiftUI
import MooringsCore

/// Which page of the settings is shown; kept by the app so that the menu can open a given project.
@MainActor
final class SettingsSelection: ObservableObject {
    enum Page: Hashable {
        case general
        case project(String)
    }

    @Published var page: Page? = .general
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let hotKey: HotKey
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if let error = model.configError {
                    ErrorBox(text: error, dismiss: { model.configError = nil }).padding([.horizontal, .top], 20)
                }
                if case .project(let path) = selection.page, let project = model.config.followed.first(where: { $0.path == path }) {
                    ProjectForm(model: model, project: project).id(path)
                } else {
                    GeneralForm(model: model, hotKey: hotKey)
                }
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selection.page) {
            Label("Général", systemImage: "gearshape").tag(SettingsSelection.Page.general)
            Section("Projets") {
                ForEach(model.config.followed) { project in
                    let isRunning = model.servers(of: project).contains(where: \.isUp)
                    HStack {
                        Label(project.name, systemImage: "folder").lineLimit(1)
                        Spacer(minLength: 4)
                        if isRunning { StatusDot(state: .running) }
                    }
                    .tag(SettingsSelection.Page.project(project.path))
                    .contextMenu { Button("Ne plus suivre") { model.unfollow(project.path) } }
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            let hidden = model.config.projects.filter { $0.hidden == true }
            if !hidden.isEmpty {
                Section("Plus suivis") {
                    ForEach(hidden) { project in
                        HStack {
                            Text(project.name).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 4)
                            IconButton("plus", "Suivre à nouveau \(project.name)") {
                                model.follow(project.root)
                                selection.page = .project(project.path)
                            }
                        }
                        .selectionDisabled()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button { model.chooseFolder() } label: { Label("Ajouter un projet…", systemImage: "plus") }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
    }
}

struct GeneralForm: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hotKey: HotKey
    @AppStorage(Stored.notifiesKey) private var notifies = true
    @AppStorage(Stored.notifiesAgentsKey) private var notifiesAgents = true
    @AppStorage(Stored.showsClaudeKey) private var showsClaude = Quota.isAvailable(.claude)
    @AppStorage(Stored.showsChatGPTKey) private var showsChatGPT = Quota.isAvailable(.chatGPT)
    @AppStorage(Stored.barQuotaKey) private var barQuota = Stored.BarQuota.standard
    @AppStorage(Stored.editorKey) private var editor = ""
    @State private var editors: [(id: String, url: URL)] = []
    @State private var hasCommand = TerminalCommand.isInstalled
    @State private var hasSkill = false
    @State private var agents: [CodingAgent] = []
    @State private var disabledAgents = Stored.disabledAgents
    @State private var language = Stored.language

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Brand.name).font(.title2.bold())
                        Text("Garde un œil sur tes serveurs de dev. Version \(Brand.version)").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Toggle("Ouvrir au démarrage du Mac", isOn: Binding(
                    get: { model.opensAtLogin }, set: { _ in model.toggleOpenAtLogin() }))
                Toggle(isOn: $notifies) {
                    Text("Notifications des serveurs")
                    Text("Serveur prêt ou planté, quand le menu est fermé.")
                }
                Toggle(isOn: $notifiesAgents) {
                    Text("Notifications des agents")
                    Text("Agent qui a fini après 30 s de travail ou plus, ou qui attend ta permission ou ta réponse.")
                }
                if !editors.isEmpty {
                    Picker("Éditeur", selection: Binding(
                        get: { Stored.editor(editor, among: editors)?.id ?? "" }, set: { editor = $0 })
                    ) {
                        ForEach(editors, id: \.id) { Text($0.url.deletingPathExtension().lastPathComponent).tag($0.id) }
                    }
                }
                Picker(selection: $language) {
                    Text("Comme le Mac").tag("")
                    Divider()
                    ForEach(Language.all, id: \.0) { Text(verbatim: $0.1).tag($0.0) }
                } label: {
                    Text("Langue")
                }
                .onChange(of: language) { Stored.language = language }
                if Stored.nextLanguage(language) != Language.code {
                    LabeledContent {
                        Button("Relancer Moorings", action: relaunch)
                    } label: {
                        Text("La langue change au prochain lancement.")
                        Text("Les serveurs continuent.")
                    }
                }
                LabeledContent {
                    ShortcutField(hotKey: hotKey)
                } label: {
                    Text("Raccourci clavier")
                    if hotKey.isRefused {
                        Text("Déjà pris par une autre app.").foregroundStyle(.red)
                    } else {
                        Text("Ouvre le menu : tape un nom, puis ↩ pour lancer ou ouvrir.")
                    }
                }
            }
            Section {
                Toggle("Claude dans le menu", isOn: $showsClaude)
                Toggle("ChatGPT dans le menu", isOn: $showsChatGPT)
                Picker(selection: $barQuota) {
                    ForEach(Stored.BarQuota.allCases, id: \.self) { Text($0.name) }
                } label: {
                    Text("Dans la barre de menus")
                    Text(barQuota == .average
                        ? "Chaque abonnement compte pour moitié. Session, ou semaine si elle est plus proche de sa limite."
                        : "Session, ou semaine si elle est plus proche de sa limite.")
                }
            } header: {
                Text("Quotas d'abonnement")
                Text("Lus avec les commandes claude et codex, avec le compte auquel elles sont connectées. Ne consomme pas de quota.")
            }
            .onChange(of: [showsClaude, showsChatGPT]) { model.quotaSettingsChanged() }
            .onChange(of: barQuota) { model.quotaSettingsChanged() }
            Section {
                ForEach(agents) { agent in
                    Toggle(isOn: Binding(get: { !disabledAgents.contains(agent.id) }, set: { turn(agent, on: $0) })) {
                        Text(verbatim: agent.name)
                        Text(agent.hasSessions ? "Notifications, activité, skill" : "Skill")
                    }
                }
                LabeledContent {
                    if hasSkill {
                        Label("Installée", systemImage: "checkmark").foregroundStyle(.secondary)
                    } else {
                        Button("Installer", action: installSkill).disabled(!hasCommand || enabledAgents.isEmpty)
                    }
                } label: {
                    Text("Skill pour les agents")
                    Text("Les agents activés passent par la commande moorings au lieu de lancer un second serveur.")
                }
            } header: {
                Text("Agents")
                Text("Ceux trouvés sur ce Mac. Moorings n'arrête jamais un agent, même désactivé.")
            }
            Section {
                ForEach(model.config.scanRoots, id: \.self) { root in
                    HStack {
                        Label(root, systemImage: "folder")
                        Spacer()
                        IconButton("minus.circle", "Retirer \(root)") {
                            model.setScanRoots(model.config.scanRoots.filter { $0 != root })
                        }
                    }
                }
                Button("Ajouter un dossier…", action: addRoot)
            } header: {
                Text("Dossiers de projets")
                Text("Les projets à suivre et les « Autres serveurs » sont cherchés ici.")
            }
            Section {
                LabeledContent {
                    if hasCommand {
                        Label("Installée", systemImage: "checkmark").foregroundStyle(.secondary)
                    } else {
                        Button("Installer", action: installCommand)
                    }
                } label: {
                    Text("Commande terminal")
                    Text("moorings list, start, stop, logs… dans ~/.local/bin")
                }
                LabeledContent {
                    Button("Afficher dans le Finder") { model.revealConfig() }
                } label: {
                    Text("Fichier de config")
                    Text((Config.fileURL.path as NSString).abbreviatingWithTildeInPath)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Général")
        .task {
            editors = Stored.installedEditors
            agents = AgentSkill.installedAgents()
            hasSkill = AgentSkill.isInstalled(agents: enabledAgents)
        }
    }

    /// Opens the app again once this one is gone: two would fight over the shortcut.
    private func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.1; done; open "$1""#, String(getpid()), Bundle.main.bundlePath
        ]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch { model.configError = error.localizedDescription }
    }

    private func installCommand() {
        do { try TerminalCommand.install() } catch { model.configError = error.localizedDescription }
        hasCommand = TerminalCommand.isInstalled
    }

    private func installSkill() {
        do { try AgentSkill.install(agents: enabledAgents) } catch { model.configError = error.localizedDescription }
        hasSkill = AgentSkill.isInstalled(agents: enabledAgents)
    }

    private var enabledAgents: [CodingAgent] { agents.filter { !disabledAgents.contains($0.id) } }

    private func turn(_ agent: CodingAgent, on: Bool) {
        if on { disabledAgents.remove(agent.id) } else { disabledAgents.insert(agent.id) }
        Stored.disabledAgents = disabledAgents
        hasSkill = AgentSkill.isInstalled(agents: enabledAgents)
    }

    private func addRoot() {
        guard let folder = chooseFile(folders: true, prompt: tr("Ajouter")) else { return }
        let path = (folder.path as NSString).abbreviatingWithTildeInPath
        if !model.config.scanRoots.contains(path) { model.setScanRoots(model.config.scanRoots + [path]) }
    }
}

/// Saved as it is typed, like the system settings; what is not valid yet stays on screen and out of the config.
struct ProjectForm: View {
    @ObservedObject var model: AppModel
    let project: Project
    @State private var draft: ProjectDraft
    /// Tells our own changes from an edit of the file.
    @State private var saved: Project
    @State private var detected: Project?
    @State private var sharesFile = false
    /// Why its `.moorings.json` is not proposed.
    @State private var sharingProblem: String?

    init(model: AppModel, project: Project) {
        self.model = model
        self.project = project
        _draft = State(initialValue: ProjectDraft(project))
        _saved = State(initialValue: project)
    }

    var body: some View {
        Form {
            Section {
                field("Nom", $draft.name, error: draft.nameError)
                LabeledContent("Dossier") {
                    HStack(spacing: 2) {
                        Text((project.root as NSString).abbreviatingWithTildeInPath)
                            .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        IconButton("folder", "Afficher dans le Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.root)
                        }
                    }
                }
            }
            Section {
                field("Sous-dossier", $draft.subfolder, prompt: tr("racine du dépôt"), error: draft.subfolderError, isCode: true)
                field("Commande", $draft.command, prompt: detected?.command ?? "npm run dev", error: draft.commandError, isCode: true)
                field("Installation", $draft.install, prompt: detected?.install ?? tr("aucune"), isCode: true,
                      note: "Lancée une fois par worktree, puis proposée si le lockfile a changé.")
            } header: {
                Text("Lancement")
            }
            Section {
                ForEach($draft.commands) { $command in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Nom", text: $command.name, prompt: Text(verbatim: "worker")).labelsHidden()
                            TextField("Port", text: $command.port, prompt: Text("sans port")).labelsHidden()
                                .multilineTextAlignment(.trailing).frame(width: 80)
                            IconButton("minus.circle", "Retirer \(command.name)") {
                                draft.commands.removeAll { $0.id == command.id }
                            }
                        }
                        TextField("Commande", text: $command.command, prompt: Text(verbatim: "npm run worker"), axis: .vertical)
                            .labelsHidden().font(.system(size: 12, design: .monospaced))
                        Toggle("Lancer et arrêter avec le projet", isOn: $command.together).controlSize(.small)
                        if let error = draft.error(of: command) { Text(error).font(.caption).foregroundStyle(.red) }
                    }
                }
                Button("Ajouter une commande…") { draft.commands.append(ProjectDraft.Command()) }
            } header: {
                Text("Autres commandes")
                Text("Un worker, une base de données… Sans port, elle tourne en arrière-plan.")
            }
            Section {
                Picker(selection: $draft.portUse) {
                    ForEach(ProjectDraft.PortUse.allCases, id: \.self) { Text(Self.name(of: $0)) }
                } label: {
                    Text("Worktrees")
                    Text(Self.note(on: draft.portUse))
                }
                if draft.portUse != .free { field("Port", $draft.port, prompt: "5173", error: draft.portError) }
                field("Ports habituels", $draft.ports, prompt: tr("aucun"), error: draft.portsError,
                      note: "Pour un projet à plusieurs serveurs. Lancer un worktree reprend ces ports à l'autre.")
                field("Adresse", $draft.url, prompt: "http://localhost:{port}", error: draft.urlError, isCode: true,
                      note: "{port} est remplacé par le port du serveur, {worktree} par le nom du dossier du worktree.")
            } header: {
                Text("Ports et adresse")
            }
            Section {
                ForEach(draft.links, id: \.self) { link in
                    let exists = FileManager.default.fileExists(atPath: project.root + "/" + link)
                    HStack {
                        Label(link, systemImage: exists ? "link" : "exclamationmark.triangle")
                            .foregroundStyle(exists ? Color.primary : .orange)
                            .help(exists ? "" : tr("Absent du checkout principal"))
                        Spacer()
                        IconButton("minus.circle", "Retirer \(link)") { draft.links.removeAll { $0 == link } }
                    }
                }
                ForEach((detected?.links ?? []).filter { !draft.links.contains($0) }, id: \.self) { link in
                    HStack {
                        Label(link, systemImage: "link").foregroundStyle(.secondary)
                        Spacer()
                        Button("Partager") { draft.links.append(link) }.controlSize(.small)
                    }
                }
                Button("Ajouter un fichier…", action: addLink)
            } header: {
                Text("Fichiers partagés")
                Text("Ignorés par git, liés depuis le checkout principal quand un worktree ne les a pas.")
            }
            Section {
                ForEach(draft.folders, id: \.self) { folder in
                    let exists = FileManager.default.fileExists(atPath: Paths.real(folder))
                    HStack {
                        Label((folder as NSString).abbreviatingWithTildeInPath, systemImage: exists ? "folder" : "exclamationmark.triangle")
                            .foregroundStyle(exists ? Color.primary : .orange)
                            .help(exists ? "" : tr("Ce dossier n'existe plus"))
                        Spacer()
                        IconButton("minus.circle", "Détacher \(folder)") { draft.folders.removeAll { $0 == folder } }
                    }
                }
                Button("Rattacher un dossier…", action: addFolder)
            } header: {
                Text("Dossiers rattachés")
                Text("Autres dépôts du même produit (un back séparé, par exemple) : leurs serveurs et l'activité des agents apparaissent dans ce projet.")
            }
            Section {
                HStack {
                    if let sharingProblem {
                        Text(sharingProblem).font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                    Button(sharesFile ? "Remplacer \(SharedSettings.fileName)…" : "Créer \(SharedSettings.fileName)…", action: share)
                        .disabled(!draft.isValid)
                }
            } header: {
                Text("Réglages communs")
                Text("Un fichier du dépôt, à commiter : Moorings propose ces réglages à qui suit le projet, sans rien lancer avant son accord.")
            }
            Section {
                HStack {
                    Button("Revenir aux réglages détectés") { reset() }.disabled(isDetected)
                    Spacer()
                    Button("Ne plus suivre", role: .destructive) { model.unfollow(project.path) }
                        .help("Les réglages sont conservés")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(project.name)
        .task(id: project.subfolder) { detected = await detect() }
        .task(id: project.shared) { readShared() }
        .task(id: draft) {
            // Restarted at each keystroke: saves once typing pauses.
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            save()
        }
        .onDisappear(perform: save)
        .onChange(of: project) {
            guard project != saved else { return }
            saved = project
            draft = ProjectDraft(project)
        }
    }

    private func save() {
        // Not followed any more: the config has moved on.
        guard model.config.followed.contains(where: { $0.path == project.path }),
              let edited = draft.applied(to: saved), edited != saved else { return }
        saved = edited
        model.update(edited)
    }

    private func detect() async -> Project? {
        let project = project
        return await Task.detached { Discovery.completeProject(at: project.root, subfolder: project.subfolder) }.value
    }

    /// Name, address, attached folders and other commands are the user's: nothing in the repository tells them.
    private var resetDraft: ProjectDraft? {
        detected.map { detected in
            var result = ProjectDraft(detected)
            (result.name, result.url, result.folders, result.commands) = (draft.name, draft.url, draft.folders, draft.commands)
            return result
        }
    }

    private var isDetected: Bool { resetDraft == nil || resetDraft == draft }

    private func reset() {
        if let resetDraft { draft = resetDraft }
    }

    private func readShared() {
        sharesFile = FileManager.default.fileExists(atPath: project.root + "/" + SharedSettings.fileName)
        do {
            _ = try SharedSettings.read(in: project.root, for: project)
            sharingProblem = nil
        } catch {
            sharingProblem = error.localizedDescription
        }
    }

    private func share() {
        let alert = NSAlert()
        alert.messageText = sharesFile
            ? tr("Remplacer \(SharedSettings.fileName) ?") : tr("Créer \(SharedSettings.fileName) ?")
        alert.informativeText = tr("Il est écrit dans \(project.root), avec les commandes, les ports, l'adresse et les noms des fichiers partagés de ce projet. Relis-le avant de le commiter : il sera visible de tous ceux qui ont accès au dépôt.")
        alert.addButton(withTitle: sharesFile ? tr("Remplacer") : tr("Créer"))
        alert.addButton(withTitle: tr("Annuler"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        save()
        model.share(saved)
        readShared()
    }

    private func addLink() {
        guard let file = chooseFile(folders: false, prompt: tr("Partager"), in: project.root) else { return }
        let path = Paths.real(file.path)
        guard Paths.contains(project.root, path), path != project.root else {
            model.configError = tr("Choisis un fichier du projet : \(project.root)")
            return
        }
        let link = String(path.dropFirst(project.root.count + 1))
        if !draft.links.contains(link) { draft.links.append(link) }
    }

    private func addFolder() {
        guard let folder = chooseFile(folders: true, prompt: tr("Rattacher")) else { return }
        // Attaching changes the config by itself, and the form then starts again from it.
        save()
        model.attach(folder.path, to: project)
    }

    private static func name(of use: ProjectDraft.PortUse) -> LocalizedStringKey {
        switch use {
        case .free: "En parallèle"
        case .shared: "Un seul à la fois"
        case .perWorktree: "En parallèle, un port fixe chacun"
        }
    }

    private static func note(on use: ProjectDraft.PortUse) -> LocalizedStringKey {
        switch use {
        case .free: "Le projet choisit ses ports."
        case .shared: "En lancer un autre bascule sur le même port."
        case .perWorktree: "Le checkout principal garde ce port. Chaque autre worktree reçoit le sien dans la variable PORT, ou à la place de {port} dans la commande."
        }
    }

    private func field(
        _ title: LocalizedStringKey, _ text: Binding<String>, prompt: String = "", error: String? = nil, isCode: Bool = false,
        note: LocalizedStringKey? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField(title, text: text, prompt: Text(prompt), axis: isCode ? .vertical : .horizontal)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .font(isCode ? .system(size: 12, design: .monospaced) : .body)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor private func chooseFile(folders: Bool, prompt: String, in folder: String? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = !folders
    // `.env` files are what this is for.
    panel.showsHiddenFiles = !folders
    panel.prompt = prompt
    if let folder { panel.directoryURL = URL(fileURLWithPath: folder) }
    return panel.runModal() == .OK ? panel.url : nil
}
