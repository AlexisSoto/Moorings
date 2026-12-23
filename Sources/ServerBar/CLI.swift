import AppKit
import Foundation
import ServerBarCore
import SwiftUI

/// Same engine as the menu, from a terminal. An app of a monorepo is written `projet:app`.
enum CLI {
    static let commands: Set<String> = ["list", "start", "stop", "discover", "follow", "unfollow", "render"]

    static func run(_ command: String, _ args: [String]) async -> Int32 {
        do {
            var config = try Config.load()
            switch command {
            case "list": list(config)
            case "start": try await start(config, args)
            case "stop": try await stop(config, args)
            case "discover": discover(config)
            case "follow":
                let project = try config.follow(args.first ?? ".")
                try config.save()
                print("+ \(project.name) : \(project.command)")
            case "unfollow":
                let project = try find(config, args).0
                config.unfollow(project.path)
                try config.save()
                print("- \(project.name)")
            default: try await render(to: args.first ?? "menu.png", page: args.count > 1 ? .follow : .servers)
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("✖ \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func discover(_ config: Config) {
        let followed = Set(config.followed.map(\.root))
        for candidate in Discovery.candidates(in: config.scanRoots, snapshot: .current()) {
            print("\(followed.contains(candidate.project.path) ? "✓" : " ") \(candidate.location)  \(Format.lastUse(candidate))  \(candidate.project.command)")
        }
    }

    private static func list(_ config: Config) {
        let checkouts = config.followed.map { ($0, Git.worktrees(of: $0.root)) }
        let servers = Detector.servers(
            in: .current(), worktrees: checkouts.flatMap { $0.1.map(\.path) }, scanRoots: config.scanRoots.map(Paths.real))
        for (project, worktrees) in checkouts {
            print(project.name)
            for worktree in worktrees {
                let running = servers.filter { $0.worktree == worktree.path }
                let state = running.map { server in
                    let ports = server.ports.isEmpty ? "démarrage" : Format.links(server).map(\.label).joined(separator: " ")
                    return "\(ports) depuis \(Format.uptime(since: server.root.start)) [\(Format.origin(server.origin))] pid \(server.root.pid)"
                }
                print("  \(running.isEmpty ? "○" : "●") \(worktree.name)  (\(worktree.branch))  \(state.joined(separator: ", "))")
            }
        }
        for server in servers where server.worktree == nil {
            print("autre  ● \(Format.title(of: server))  \(server.ports)  \(server.root.cwd)  pid \(server.root.pid)")
        }
    }

    private static func find(_ config: Config, _ args: [String]) throws -> (Project, [Worktree], Worktree?) {
        let name = args.first?.split(separator: ":").first?.lowercased()
        guard let project = config.followed.first(where: { $0.name.lowercased() == name }) else {
            throw LaunchError(message: "Projet inconnu. Disponibles : \(config.followed.map(\.name).joined(separator: ", "))")
        }
        let worktrees = Git.worktrees(of: project.root)
        guard args.count > 1 else { return (project, worktrees, nil) }
        guard let worktree = worktrees.first(where: { $0.name == args[1] }) else {
            throw LaunchError(message: "Worktree inconnu. Disponibles : \(worktrees.map(\.name).joined(separator: ", "))")
        }
        return (project, worktrees, worktree)
    }

    private static func target(_ project: Project, _ args: [String]) throws -> Target? {
        guard let name = args.first?.split(separator: ":").dropFirst().first else { return nil }
        let targets = Discovery.targets(of: project.root)
        guard let target = targets.first(where: { $0.name == name }) else {
            throw LaunchError(message: "App inconnue. Disponibles : \(targets.map(\.name).joined(separator: ", "))")
        }
        return target
    }

    private static func start(_ config: Config, _ args: [String]) async throws {
        let (project, worktrees, chosen) = try find(config, args)
        guard let worktree = chosen ?? worktrees.first else { return }
        let target = try target(project, args)
        let paths = worktrees.map(\.path)
        let pid = try await Launcher.serve(project, target: target, worktree: worktree, checkouts: paths)
        let exit = Task { await Launcher.waitForExit(pid) }
        let exited = ExitFlag()
        Task { await exited.set(exit.value) }
        while true {
            let server = Detector.servers(in: .current(), worktrees: paths, scanRoots: [])
                .first { $0.worktree == worktree.path && $0.origin == .serverBar && $0.target == target?.name && !$0.ports.isEmpty }
            if let server {
                print("▶ \(worktree.name) → \(project.url(port: Format.mainPort(server, project))?.absoluteString ?? "")")
                return
            }
            if let code = await exited.code {
                throw LaunchError(message: Launcher.failure(code: code, project, target: target, worktree: worktree.path))
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private static func stop(_ config: Config, _ args: [String]) async throws {
        let (project, worktrees, chosen) = try find(config, args)
        let target = try target(project, args)
        let servers = Detector.servers(in: .current(), worktrees: worktrees.map(\.path), scanRoots: [])
            .filter { (chosen == nil || $0.worktree == chosen?.path) && (target == nil || $0.target == target?.name) }
        for server in servers {
            // The menu asks first; a command line cannot, so it never touches a live agent's server.
            if server.needsConfirmation {
                print("↷ pid \(server.root.pid) laissé : lancé par un agent encore actif")
                continue
            }
            try await Launcher.stop(server)
            print("■ pid \(server.root.pid) arrêté")
        }
    }

    /// Draws the menu into a PNG, to check the interface without clicking on it.
    @MainActor private static func render(to path: String, page: MenuView.Page) async throws {
        _ = NSApplication.shared
        let model = AppModel()
        await model.refresh(git: true)
        if page == .follow { await model.loadCandidates() }
        let view = NSHostingView(rootView: MenuView(model: model, page: page).background(Color(nsColor: .windowBackgroundColor)))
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

private actor ExitFlag {
    var code: Int32?
    func set(_ value: Int32) { code = value }
}
