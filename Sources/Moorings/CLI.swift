import AppKit
import Foundation
import SwiftUI
import MooringsCore

/// Same engine as the menu, from a terminal. An app of a monorepo is written `projet:app`; without a project, the
/// current folder tells which one.
enum CLI {
    static let usage = tr("""
    moorings list [--json]
    moorings start [projet][:app] [worktree] [--install] [--force]
    moorings restart [projet][:app] [worktree] [--force]
    moorings stop [projet][:app] [worktree]
    moorings open [projet][:app] [worktree]
    moorings logs [projet][:app] [worktree] [-f] [-n lignes]
    moorings new [projet][:app] <branche> [--from base] [--start]
    moorings activity [projet] [worktree] [--days jours] [--json]
    moorings discover
    moorings follow [dossier] [--command commande] [--shared]
    moorings unfollow [projet]

    Sans projet : celui du dossier courant, et son worktree.
    activity, sans projet : tous. Ce que les agents ont fait par feature (sessions, temps, tokens, coût au tarif de
    l'API), PR et MR avec leur CI, worktrees à nettoyer, agents en cours. --days 7 : les 7 derniers jours seulement.
    start ne relance pas un serveur déjà lancé : il affiche son adresse.
    new crée un worktree sur une branche, nouvelle ou existante, avec les fichiers partagés, et affiche son dossier.
    follow déduit la commande du dépôt ; --command la donne, ou la remplace.
    --shared   accepte les réglages que le dépôt propose dans .moorings.json ; sans elle, follow les affiche
    --from     d'où part la nouvelle branche ; sinon develop, main ou master
    --start    lance aussi le serveur
    --install  réinstalle les dépendances d'abord
    --force    remplace aussi le serveur d'un agent encore actif
    """)

    struct Options {
        var names: [String] = []
        var flags: Set<String> = []
        var lines = 40
        var days: Int?
        var base: String?
        var command: String?

        init(_ args: [String]) throws {
            var rest = args[...]
            while let arg = rest.popFirst() {
                if arg == "-n" {
                    guard let count = rest.popFirst().flatMap({ Int($0) }), count > 0 else {
                        throw LaunchError(message: tr("-n attend un nombre de lignes"))
                    }
                    lines = count
                } else if arg == "--days" {
                    guard let count = rest.popFirst().flatMap({ Int($0) }), count > 0 else {
                        throw LaunchError(message: tr("--days attend un nombre de jours"))
                    }
                    days = count
                } else if arg == "--from" {
                    guard let name = rest.popFirst() else { throw LaunchError(message: tr("--from attend une branche")) }
                    base = name
                } else if arg == "--command" {
                    guard let text = rest.popFirst(), !text.allSatisfy(\.isWhitespace) else {
                        throw LaunchError(message: tr("--command attend une commande"))
                    }
                    command = text
                } else if arg.hasPrefix("-") {
                    guard ["--json", "--install", "--force", "--start", "--shared", "-f"].contains(arg) else {
                        throw LaunchError(message: tr("Option inconnue : \(arg)") + "\n\n" + CLI.usage)
                    }
                    flags.insert(arg)
                } else {
                    names.append(arg)
                }
            }
        }
    }

    static func run(_ command: String, _ args: [String]) async -> Int32 {
        do {
            let options = try Options(args)
            var config = try Config.load()
            switch command {
            case "list": try await list(config, isJSON: options.flags.contains("--json"))
            case "start": try await start(try find(config, options.names), options.flags)
            case "restart": try await restart(try find(config, options.names), options.flags)
            case "stop": try await stop(try find(config, options.names))
            case "open": try open(try find(config, options.names))
            case "logs": try logs(try find(config, options.names), options)
            case "new": try await create(config, options)
            case "activity": try await activity(config, options)
            case "discover": discover(config)
            case "follow":
                let folder = options.names.first ?? "."
                // An agent allowed to use `moorings` must not choose by itself what may run.
                guard isatty(STDIN_FILENO) == 1 || options.command == nil && !options.flags.contains("--shared") else {
                    throw LaunchError(message: tr("--command et --shared décident de ce qui peut être lancé : à taper soi-même dans un terminal."))
                }
                let project = options.flags.contains("--shared")
                    ? try config.followShared(folder, command: options.command)
                    : try config.follow(folder, command: options.command)
                try config.save()
                print(tr("+ \(project.name) : \(project.command)") + (project.subfolder.map { " " + tr("(dans \($0))") } ?? ""))
                tellProposal(for: project)
            case "unfollow":
                let project = try find(config, options.names).project
                config.unfollow(project.path)
                try config.save()
                print("- \(project.name)")
            case "render": try await render(to: options.names.first ?? "menu.png", Array(options.names.dropFirst()))
            case "help", "--help", "-h": print(usage)
            default: throw LaunchError(message: tr("Commande inconnue : \(command)") + "\n\n" + usage)
            }
            return 0
        } catch {
            let hint = error is UnknownCommand ? " " + tr("Donne la commande : moorings follow <dossier> --command \"…\"") : ""
            note("✖ \(error.localizedDescription)\(hint)")
            if let unknown = error as? UnknownCommand {
                tellProposal(for: Project(name: unknown.name, path: unknown.folder, command: ""))
            }
            return 1
        }
    }

    /// What the repository proposes is used only when asked for, once it has been seen.
    private static func tellProposal(for project: Project) {
        do {
            guard let settings = try SharedSettings.proposal(for: project) else { return }
            note(tr("\(SharedSettings.fileName), dans le dépôt, propose ces réglages. Pour les accepter : moorings follow <dossier> --shared"))
            for change in settings.changes(to: project) { note("  " + tr("\(change.label) : \(change.value)")) }
        } catch {
            note(error.localizedDescription)
        }
    }

    private static func discover(_ config: Config) {
        let followed = Set(config.followed.map(\.root))
        for candidate in Discovery.candidates(in: config.scanRoots, snapshot: .current()) {
            print("\(followed.contains(candidate.project.path) ? "✓" : " ") \(candidate.location)  \(Format.lastUse(candidate))  \(candidate.project.command)")
        }
    }

    private static func list(_ config: Config, isJSON: Bool) async throws {
        async let running = config.followed.isEmpty ? [] : Docker.containers(ProcessInfo.processInfo.environment)
        let checkouts = config.followed.map { (project: $0, worktrees: Git.worktrees(of: $0.root)) }
        let (annexes, _) = Annex.all(of: checkouts)
        let snapshot = ProcessSnapshot.current()
        let servers = Detector.servers(
            in: snapshot, worktrees: checkouts.flatMap { $0.worktrees.map(\.path) } + annexes.values.joined().map(\.path),
            scanRoots: config.scanRoots.map(Paths.real))
        // By project path.
        let folders = Dictionary(checkouts.map { project, worktrees in
            (project.path, worktrees.map(\.path) + (annexes[project.path] ?? []).map(\.path))
        }) { first, _ in first }
        let places = Container.byFolder(await running, folders: folders.values.flatMap { $0 }, besides: servers)
        let containers = folders.mapValues { $0.flatMap { places[$0] ?? [] } }
        if isJSON { return try printJSON(checkouts, annexes, servers, containers, snapshot) }
        for (project, worktrees) in checkouts {
            print(project.name)
            for worktree in worktrees {
                let running = servers.filter { $0.worktree == worktree.path }
                let state = running.map { server in
                    let ports = ([server.unlabelledTarget, server.isUp ? nil : tr("démarrage")].compactMap { $0 }
                        + Format.links(server).map(\.label)).joined(separator: " ")
                    let memory = Format.memory(Usage.read(snapshot.tree(of: server.root.pid)).memory)
                    return "\(ports) \(tr("depuis \(Format.uptime(since: server.root.start))")) \(memory) [\(Format.origin(server.origin))] pid \(server.root.pid)"
                }
                print("  \(running.isEmpty ? "○" : "●") \(worktree.name)  (\(worktree.branchLabel))  \(state.joined(separator: ", "))")
            }
            for annex in annexes[project.path] ?? [] {
                for server in servers where server.worktree == annex.path {
                    print("  ● \(Format.title(of: server, in: annex))  (\(annex.isDeleted ? tr("worktree supprimé") : tr("rattaché")))  \(server.ports)  pid \(server.root.pid)")
                }
            }
            for container in containers[project.path] ?? [] {
                print("  ● \(container.name)  (\(tr("conteneur")))  \(container.ports)  \(container.folder)")
            }
        }
        for server in servers where server.worktree == nil {
            print("\(tr("autre"))  ● \(Format.title(of: server))  \(server.ports)  \(server.root.cwd)  pid \(server.root.pid)")
        }
    }

    private static func printJSON(
        _ checkouts: [(project: Project, worktrees: [Worktree])], _ annexes: [String: [Annex]], _ servers: [DevServer],
        _ containers: [String: [Container]], _ snapshot: ProcessSnapshot
    ) throws {
        struct Server: Encodable {
            var pid: Int32
            var ports: [Int]
            var url: String?
            var app: String?
            /// moorings, agent, agentEnded or manual.
            var origin: String
            var startedAt: Date
            var memoryBytes: UInt64
            var folder: String
            var log: String?
        }
        struct Checkout: Encodable {
            var name: String
            var path: String
            var branch: String
            var isMain: Bool
            var servers: [Server]
        }
        struct Entry: Encodable {
            var name: String
            var path: String
            var worktrees: [Checkout]
            /// Running from an attached folder or a deleted worktree.
            var attached: [Server]
            var containers: [Service]
        }
        /// A container of Docker Compose.
        struct Service: Encodable {
            var name: String
            var id: String
            var ports: [Int]
            var folder: String
        }
        struct Output: Encodable {
            var projects: [Entry]
            var others: [Server]
        }
        func describe(_ server: DevServer, _ project: Project?) -> Server {
            let origin = switch server.origin {
            case .moorings: "moorings"
            case .agent(let active): active ? "agent" : "agentEnded"
            case .manual: "manual"
            }
            let port = server.ports.isEmpty ? nil : Format.mainPort(server, project)
            return Server(
                pid: server.root.pid, ports: server.ports,
                url: port.flatMap { server.url(port: $0, of: project)?.absoluteString },
                app: server.target, origin: origin, startedAt: server.root.start,
                memoryBytes: Usage.read(snapshot.tree(of: server.root.pid)).memory, folder: server.root.cwd,
                log: server.origin == .moorings
                    ? server.worktree.map { Launcher.logURL(for: $0, target: server.target).path } : nil)
        }
        let output = Output(
            projects: checkouts.map { project, worktrees in
                Entry(name: project.name, path: project.root, worktrees: worktrees.map { worktree in
                    Checkout(
                        name: worktree.name, path: worktree.path, branch: worktree.branch, isMain: worktree.isMain,
                        servers: servers.filter { $0.worktree == worktree.path }.map { describe($0, project) })
                }, attached: servers.filter { server in
                    annexes[project.path]?.contains { $0.path == server.worktree } ?? false
                }.map { describe($0, nil) }, containers: (containers[project.path] ?? []).map {
                    Service(name: $0.name, id: $0.id, ports: $0.ports, folder: $0.folder)
                })
            },
            others: servers.filter { $0.worktree == nil }.map { describe($0, nil) })
        try printJSON(output)
    }

    static func printJSON(_ output: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try encoder.encode(output), as: UTF8.self))
    }

    /// What the arguments, or the current folder, point at.
    private struct Selection {
        var project: Project
        var worktrees: [Worktree]
        /// Nil when only the project was named.
        var worktree: Worktree?
        var target: Target?

        var servers: [DevServer] {
            Detector.servers(in: .current(), worktrees: worktrees.map(\.path), scanRoots: []).filter { server in
                (worktree == nil || server.worktree == worktree?.path)
                    && (target == nil || server.target == target?.name || server.apps.values.contains(target!.name))
            }
        }
    }

    private static func find(_ config: Config, _ args: [String]) throws -> Selection {
        let parts = (args.first ?? "").split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let name = parts.first ?? ""
        var found: Selection
        if name.isEmpty {
            let folder = Paths.real(FileManager.default.currentDirectoryPath)
            let all = config.followed.map { Selection(project: $0, worktrees: Git.worktrees(of: $0.root)) }
            let checkouts = all.flatMap { selection in selection.worktrees.map { (selection, $0) } }
            guard let match = Paths.deepest(checkouts, holding: folder, folder: \.1.path) else {
                throw LaunchError(message: tr("Aucun projet suivi dans ce dossier. « moorings follow » pour le suivre, ou choisis : \(config.followed.map(\.name).joined(separator: ", "))"))
            }
            found = match.0
            found.worktree = match.1
        } else {
            guard let project = config.followed.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw LaunchError(message: tr("Projet inconnu. Disponibles : \(config.followed.map(\.name).joined(separator: ", "))"))
            }
            found = Selection(project: project, worktrees: Git.worktrees(of: project.root))
        }
        if args.count > 1 {
            guard let worktree = found.worktrees.first(where: { $0.name == args[1] }) else {
                throw LaunchError(message: tr("Worktree inconnu. Disponibles : \(found.worktrees.map(\.name).joined(separator: ", "))"))
            }
            found.worktree = worktree
        }
        if parts.count > 1 {
            let targets = Discovery.targets(of: found.project)
            guard let target = targets.first(where: { $0.name == parts[1] }) else {
                throw LaunchError(message: tr("App inconnue. Disponibles : \(targets.map(\.name).joined(separator: ", "))"))
            }
            found.target = target
        }
        return found
    }

    private static func address(_ server: DevServer, _ selection: Selection) -> URL? {
        let port = selection.target.flatMap { target in server.ports.first { server.apps[$0] == target.name } }
        return server.url(port: port ?? Format.mainPort(server, selection.project), of: selection.project)
    }

    /// Where to find it: its address, or what runs when it has none.
    private static func place(_ server: DevServer, _ selection: Selection) -> String {
        guard server.ports.isEmpty else { return address(server, selection)?.absoluteString ?? "" }
        return "\(server.target ?? selection.project.name) (pid \(server.root.pid))"
    }

    private static func start(_ selection: Selection, _ flags: Set<String>) async throws {
        guard let worktree = selection.worktree ?? selection.worktrees.first else { return }
        var here = selection
        here.worktree = worktree
        let targets = Discovery.targets(of: selection.project)
        let running = here.servers.first { $0.isUp && $0.runs(selection.target, of: selection.project, among: targets) }
        if let running, !flags.contains("--install") {
            print("● " + tr("\(worktree.name) déjà lancé") + " → " + place(running, selection))
            return try await launchCompanions(selection, worktree) { print($0) }
        }
        try await launch(here, worktree, flags)
    }

    private static func create(_ config: Config, _ options: Options) async throws {
        guard let branch = options.names.last, options.names.count <= 2 else {
            throw LaunchError(message: tr("moorings new [projet][:app] <branche> [--from base] [--start]"))
        }
        var selection = try find(config, Array(options.names.dropLast()))
        let (worktree, problem) = try await Creator.create(branch, from: options.base, of: selection.project)
        // Alone on the output, for `cd "$(moorings new …)"`.
        print(worktree.path)
        if let problem { throw LaunchError(message: problem) }
        guard options.flags.contains("--start") else { return }
        selection.worktrees.append(worktree)
        selection.worktree = worktree
        try await launch(selection, worktree, options.flags) { note($0) }
    }

    private static func restart(_ selection: Selection, _ flags: Set<String>) async throws {
        let servers = selection.servers
        guard !servers.isEmpty else { return try await start(selection, flags) }
        for server in servers {
            guard let worktree = selection.worktrees.first(where: { $0.path == server.worktree }) else { continue }
            guard !server.needsConfirmation || flags.contains("--force") else {
                print("↷ " + tr("pid \(String(server.root.pid)) laissé : lancé par un agent encore actif (--force pour le remplacer)"))
                continue
            }
            var one = selection
            one.target = selection.target ?? server.target(among: Discovery.targets(of: selection.project))
            // Before stopping anything: a refusal must leave the server up.
            try checkObstacles(one, worktree, flags, restarting: server)
            try await Launcher.stop(server)
            try await launch(one, worktree, flags)
        }
    }

    private static func checkObstacles(
        _ selection: Selection, _ worktree: Worktree, _ flags: Set<String>, restarting server: DevServer? = nil
    ) throws {
        guard !flags.contains("--force") else { return }
        let servers = Detector.servers(in: .current(), worktrees: selection.worktrees.map(\.path), scanRoots: [])
        if let other = Launcher.obstacle(to: selection.target, of: selection.project, in: worktree.path, among: servers, restarting: server) {
            throw LaunchError(message: tr("Le port est tenu par le serveur d'un agent encore actif (pid \(String(other.root.pid))). --force pour le remplacer."))
        }
    }

    private static func launch(
        _ selection: Selection, _ worktree: Worktree, _ flags: Set<String>, tell: (String) -> Void = { print($0) }
    ) async throws {
        let project = selection.project
        try checkObstacles(selection, worktree, flags)
        let reinstalls = flags.contains("--install")
        if !reinstalls, Dependencies.areStale(project, in: worktree.path) {
            note("⚠ " + tr("Les dépendances ont changé depuis la dernière installation (--install pour les réinstaller)"))
        }
        try await launch(selection, worktree, reinstall: reinstalls, replaces: true, tell)
        try await launchCompanions(selection, worktree, tell)
    }

    /// Those that do not run yet.
    private static func launchCompanions(_ selection: Selection, _ worktree: Worktree, _ tell: (String) -> Void) async throws {
        guard selection.target == nil else { return }
        let paths = selection.worktrees.map(\.path)
        for companion in Launcher.companions(of: selection.project, in: worktree, checkouts: paths) {
            var one = selection
            one.target = companion
            try await launch(one, worktree, reinstall: false, replaces: false, tell)
        }
    }

    /// Launches one command, and returns once it is up.
    private static func launch(
        _ selection: Selection, _ worktree: Worktree, reinstall: Bool, replaces: Bool, _ tell: (String) -> Void
    ) async throws {
        let (project, target) = (selection.project, selection.target)
        let paths = selection.worktrees.map(\.path)
        let pid = try await Launcher.serve(
            project, target: target, worktree: worktree, checkouts: paths, reinstall: reinstall, replaces: replaces)
        let exit = Task { await Launcher.waitForExit(pid) }
        let exited = ExitFlag()
        Task { await exited.set(exit.value) }
        while true {
            let server = Detector.servers(in: .current(), worktrees: paths, scanRoots: [])
                .first { $0.worktree == worktree.path && $0.origin == .moorings && $0.target == target?.name && $0.isUp }
            // One that never listens is up when it has not failed at once.
            if let server, !server.ports.isEmpty || Date().timeIntervalSince(server.root.start) > 1.5 {
                tell("▶ \(worktree.name) → " + place(server, selection))
                return
            }
            if let code = await exited.code {
                throw LaunchError(message: Launcher.failure(code: code, project, target: target, worktree: worktree.path))
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Not part of what a script reads.
    private static func note(_ text: String) { FileHandle.standardError.write(Data((plain(text) + "\n").utf8)) }

    private static func stop(_ selection: Selection) async throws {
        for server in selection.servers where selection.target == nil || server.target == selection.target?.name {
            // The menu asks first; a command line cannot, so it never touches a live agent's server.
            if server.needsConfirmation {
                print("↷ " + tr("pid \(String(server.root.pid)) laissé : lancé par un agent encore actif"))
                continue
            }
            try await Launcher.stop(server)
            print("■ " + tr("pid \(String(server.root.pid)) arrêté"))
        }
    }

    private static func open(_ selection: Selection) throws {
        let servers = selection.servers.filter { !$0.ports.isEmpty }
        // Rather than a database launched along with it.
        let asked = servers.first { $0.runs(selection.target, of: selection.project, among: Discovery.targets(of: selection.project)) }
        guard let server = asked ?? servers.first, let url = address(server, selection) else {
            throw LaunchError(message: tr("Aucun serveur lancé. « moorings start » d'abord."))
        }
        print(url.absoluteString)
        NSWorkspace.shared.open(url)
    }

    private static func logs(_ selection: Selection, _ options: Options) throws {
        let server = selection.servers.first { $0.origin == .moorings }
        let worktree = selection.worktree?.path ?? server?.worktree ?? selection.worktrees.first?.path ?? ""
        let log = selection.target.map { Launcher.logURL(for: worktree, target: $0.name) }
            ?? Launcher.latestLog(for: worktree, targets: Discovery.targets(of: selection.project))
        guard let log, FileManager.default.fileExists(atPath: log.path) else {
            throw LaunchError(message: tr("Aucun log : Moorings n'a pas lancé ce serveur."))
        }
        guard options.flags.contains("-f") else { return print(Launcher.lastLines(of: log, count: options.lines)) }
        // ⌃C reaches both, and tail ends with the pipe.
        let (tail, pipe) = (Process(), Pipe())
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-n", String(options.lines), "-F", log.path]
        tail.standardOutput = pipe
        try tail.run()
        var buffer = Data()
        while case let data = pipe.fileHandleForReading.availableData, !data.isEmpty {
            buffer += data
            guard let end = buffer.lastIndex(of: 10) else { continue }
            Swift.print(colored(String(decoding: buffer[..<end], as: UTF8.self)))
            fflush(stdout)
            buffer = Data(buffer[(end + 1)...])
        }
    }

    /// Draws a page into a PNG, to check the interface without clicking on it:
    /// `render <png> [quota [Claude|ChatGPT] | agents [nombre] | follow | open | new <projet> [branche] | search <mots> | activity <projet> [worktree] | settings [projet]]`.
    @MainActor private static func render(to path: String, _ page: [String]) async throws {
        guard path.hasSuffix(".png") else { throw LaunchError(message: "render <png>") }
        _ = NSApplication.shared
        let model = AppModel()
        model.isMenuOpen = true
        await model.refresh(git: true)
        await model.loadContainers()
        // Opening the menu has them read: each ends with figures or a problem.
        while Stored.quotaServices.contains(where: { model.quota(of: $0) == nil && model.quotaProblems[$0] == nil }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        var root: AnyView
        switch page.first {
        case "quota":
            root = AnyView(MenuView(model: model, detailedQuota: page.dropFirst().first.flatMap(Quota.Service.init) ?? .claude))
        case "agents":
            let count = page.dropFirst().first.flatMap { Int($0) } ?? 3
            model.calling = Set(model.agents.filter { $0.isWaiting() }.prefix(count).map(\.id))
            root = AnyView(MenuView(model: model))
        case "follow":
            await model.loadCandidates()
            root = AnyView(MenuView(model: model, page: .follow))
        case "new":
            guard let project = model.config.followed.first(where: { $0.name == page.dropFirst().first }) else { return }
            await model.loadBranches(of: project)
            root = AnyView(MenuView(model: model, page: .newWorktree(project.path), search: page.dropFirst(2).joined(separator: " ")))
        case "activity":
            guard let project = model.config.followed.first(where: { $0.name == page.dropFirst().first }) else { return }
            await model.loadRequests(of: [project], maxAge: 0)
            await model.loadActivity(of: project)
            let worktree = model.worktrees[project.path]?.first { $0.name == page.dropFirst(2).first }
            root = AnyView(MenuView(model: model, page: .activity(project.path, worktree: worktree?.path)))
        case "open":
            for project in model.config.followed { UserDefaults.standard.register(defaults: ["open:" + project.path: true]) }
            root = AnyView(MenuView(model: model))
        case "search": root = AnyView(MenuView(model: model, search: page.dropFirst().joined(separator: " ")))
        case "settings":
            let project = page.dropFirst().first.flatMap { name in model.config.followed.first { $0.name == name } }
            root = AnyView(Group {
                if let project { ProjectForm(model: model, project: project) } else {
                    GeneralForm(model: model, hotKey: HotKey {})
                }
            }.frame(width: 570, height: 1400))
        default: root = AnyView(MenuView(model: model))
        }
        root = AnyView(root.background(Color(nsColor: .windowBackgroundColor)))
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        for _ in 0..<5 {
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// Names of folders, branches and requests, logs: others wrote them, and escape sequences would drive the terminal.
private func plain(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t" }))
}

/// Same, with the colors a server gives its log.
private func colored(_ text: String) -> String {
    var (result, rest) = ("", text[...])
    while let color = rest.firstMatch(of: #/\u{1B}\[[0-9;]*m/#) {
        result += plain(String(rest[..<color.range.lowerBound])) + color.output
        rest = rest[color.range.upperBound...]
    }
    return result + plain(String(rest))
}

/// Instead of Swift's own, for the whole command line.
func print(_ text: String) { Swift.print(plain(text)) }

private actor ExitFlag {
    var code: Int32?
    func set(_ value: Int32) { code = value }
}
