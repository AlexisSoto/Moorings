import AppKit
import Foundation
import ServerBarCore
import SwiftUI

/// Same engine as the menu, from a terminal: `ServerBar list | start <projet> [worktree] | stop <projet> [worktree]`.
enum CLI {
    static let commands: Set<String> = ["list", "start", "stop", "render"]

    static func run(_ command: String, _ args: [String]) async -> Int32 {
        do {
            let config = try Config.load()
            switch command {
            case "list": list(config)
            case "start": try await start(config, args)
            case "stop": try await stop(config, args)
            default: try await render(to: args.first ?? "menu.png")
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("✖ \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func list(_ config: Config) {
        let checkouts = config.projects.map { ($0, Git.worktrees(of: $0.root)) }
        let servers = Detector.servers(
            in: .current(), worktrees: checkouts.flatMap { $0.1.map(\.path) }, scanRoots: config.scanRoots.map(Paths.real))
        for (project, worktrees) in checkouts {
            print(project.name)
            for worktree in worktrees {
                let running = servers.filter { $0.worktree == worktree.path }
                let state = running.map { server in
                    let ports = server.ports.isEmpty ? "démarrage" : server.ports.map { ":\($0)" }.joined(separator: " ")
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
        guard let project = config.projects.first(where: { $0.name.lowercased() == args.first?.lowercased() }) else {
            throw LaunchError(message: "Projet inconnu. Disponibles : \(config.projects.map(\.name).joined(separator: ", "))")
        }
        let worktrees = Git.worktrees(of: project.root)
        guard args.count > 1 else { return (project, worktrees, nil) }
        guard let worktree = worktrees.first(where: { $0.name == args[1] }) else {
            throw LaunchError(message: "Worktree inconnu. Disponibles : \(worktrees.map(\.name).joined(separator: ", "))")
        }
        return (project, worktrees, worktree)
    }

    private static func start(_ config: Config, _ args: [String]) async throws {
        let (project, worktrees, chosen) = try find(config, args)
        guard let worktree = chosen ?? worktrees.first else { return }
        let paths = worktrees.map(\.path)
        let pid = try await Launcher.serve(project, worktree: worktree, checkouts: paths)
        let exit = Task { await Launcher.waitForExit(pid) }
        let exited = ExitFlag()
        Task { await exited.set(exit.value) }
        while true {
            let server = Detector.servers(in: .current(), worktrees: paths, scanRoots: [])
                .first { $0.worktree == worktree.path && $0.origin == .serverBar && !$0.ports.isEmpty }
            if let server {
                print("▶ \(worktree.name) → \(project.url(port: Format.mainPort(server, project))?.absoluteString ?? "")")
                return
            }
            if let code = await exited.code {
                throw LaunchError(message: "Arrêté au démarrage (code \(code)).\n" + Launcher.lastLogLines(for: worktree.path))
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private static func stop(_ config: Config, _ args: [String]) async throws {
        let (_, worktrees, chosen) = try find(config, args)
        let servers = Detector.servers(in: .current(), worktrees: worktrees.map(\.path), scanRoots: [])
            .filter { chosen == nil || $0.worktree == chosen?.path }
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
    @MainActor private static func render(to path: String) async throws {
        _ = NSApplication.shared
        let model = AppModel()
        await model.refresh(git: true)
        let view = NSHostingView(rootView: MenuView(model: model).background(Color(nsColor: .windowBackgroundColor)))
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
