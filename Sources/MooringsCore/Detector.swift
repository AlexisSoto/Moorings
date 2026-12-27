import Foundation

public enum Origin: Hashable, Sendable {
    case moorings
    /// `active`: the agent that launched it is still running.
    case agent(active: Bool)
    case manual
}

public struct DevServer: Identifiable, Hashable, Sendable {
    /// Topmost process of the server (`npm run dev`), the one everything else hangs from.
    public var root: Proc
    /// Checkout it runs from; nil for a server outside the configured projects.
    public var worktree: String?
    /// Empty while starting, and for a worker.
    public var ports: [Int]
    /// Among `ports`, the ones a phone on the same network can reach.
    public var publicPorts: Set<Int> = []
    /// Port → app of the monorepo that listens on it.
    public var apps: [Int: String] = [:]
    /// Set when Moorings launched a single app or command of the project.
    public var target: String?
    /// Launched as a command that does not listen.
    public var isWorker = false
    public var origin: Origin
    /// Left behind by an agent whose session is over, with no other agent working in the same place.
    public var isOrphan = false

    /// Past starting, as far as can be told.
    public var isUp: Bool { isWorker || !ports.isEmpty }

    /// What it was launched as, when none of its ports is already labelled with it.
    public var unlabelledTarget: String? { target.flatMap { apps.values.contains($0) ? nil : $0 } }

    public var id: String { "\(root.pid)-\(root.start.timeIntervalSince1970)" }
    public var needsConfirmation: Bool { origin == .agent(active: true) }
}

public enum Detector {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]
    static let agents = Set(CodingAgent.all.flatMap(\.processes))
    /// `adb` stays up for good, from whichever folder first needed it: a tool's daemon, not a dev server.
    static let hosts: Set<String> = ["tmux", "screen", "zellij", "login", "sshd", "Moorings", "moorings", "ssh-agent", "adb"]
    static let browsers: Set<String> = ["chrome-headless-shell", "chromium", "headless_shell", "firefox", "Playwright"]

    /// Commands that live in an app bundle: Homebrew and python.org run every script through a Python.app, and `docker`
    /// links into Docker.app.
    static let bundledTools: Set<String> = ["Python", "docker", "docker-compose"]

    static func isAgent(_ proc: Proc) -> Bool {
        // Both are installed under a folder per version, and run under another name.
        if agents.contains(proc.name) || proc.path.contains("/claude/versions/") || proc.path.contains("/cursor-agent/versions/") {
            return true
        }
        guard ["node", "bun", "Python", "python3"].contains(proc.name), proc.args.count > 1 else { return false }
        return agents.contains((proc.args[1] as NSString).lastPathComponent) || proc.args[1].contains("/cursor-agent/versions/")
    }

    /// Runs containers: what they listen on is held by their engine, elsewhere.
    static func isContainerClient(_ proc: Proc) -> Bool {
        ["docker", "docker-compose", "podman", "podman-compose"].contains(proc.name)
    }

    /// Never part of a dev server: agents, terminals, editors, browsers.
    static func isProtected(_ proc: Proc) -> Bool {
        if isAgent(proc) || hosts.contains(proc.name) || browsers.contains(proc.name) { return true }
        return proc.path.contains(".app/Contents/") && !bundledTools.contains(proc.name)
    }

    /// - Parameters:
    ///   - worktrees: every checkout of the configured projects.
    ///   - scanRoots: folders whose other servers are reported with `worktree == nil`.
    public static func servers(in snapshot: ProcessSnapshot, worktrees: [String], scanRoots: [String]) -> [DevServer] {
        // Agent worktrees live inside the main checkout: the deepest match wins.
        let byDepth = worktrees.sorted { $0.count > $1.count }
        func worktree(of proc: Proc) -> String? { byDepth.first { Paths.contains($0, proc.cwd) } }

        let agentPlaces = Set(snapshot.procs.values.filter(isAgent).map { worktree(of: $0) ?? $0.cwd })
        var found: [Int32: DevServer] = [:]
        for proc in snapshot.procs.values {
            let checkout = worktree(of: proc)
            // Without a port, only what Moorings launched is known to be a server that is starting.
            let isStarting = proc.ports.isEmpty && checkout != nil && proc.env[ProcessSnapshot.marker] == checkout
            guard !proc.ports.isEmpty || isStarting, !isProtected(proc) else { continue }
            guard checkout != nil || proc.name == "kubectl" || scanRoots.contains(where: { Paths.contains($0, proc.cwd) })
            else { continue }

            let root = root(of: proc, in: snapshot) { parent in
                checkout == nil ? parent.cwd == proc.cwd && parent.cwd != "/" : worktree(of: parent) == checkout
            }
            // Spawned by the agent itself rather than through a shell: an MCP server, not a dev server.
            if let parent = snapshot.procs[root.ppid], isAgent(parent) { continue }

            var server = found[root.pid]
                ?? DevServer(root: root, worktree: checkout, ports: [], origin: origin(of: proc, in: snapshot))
            server.ports = Set(server.ports + proc.ports).sorted()
            server.publicPorts.formUnion(proc.publicPorts)
            server.target = server.target ?? proc.env[ProcessSnapshot.targetMarker]
            if proc.env[ProcessSnapshot.workerMarker] != nil { server.isWorker = true }
            if let checkout, proc.cwd != checkout {
                for port in proc.ports { server.apps[port] = (proc.cwd as NSString).lastPathComponent }
            }
            // Without CLAUDE_PID the session cannot be told to be over.
            if server.origin == .agent(active: false), proc.env["CLAUDE_PID"] != nil {
                let place = checkout ?? proc.cwd
                server.isOrphan = !agentPlaces.contains { $0 == place || (checkout == nil && Paths.contains($0, place)) }
            }
            found[root.pid] = server
        }
        // `docker compose up db` does not listen: Docker does, in its place.
        for (pid, server) in found where server.ports.isEmpty {
            let tree = snapshot.tree(of: pid)
            // Any other command listens by itself: whoever holds its port meanwhile is in its way.
            guard tree.contains(where: isContainerClient),
                  let port = tree.lazy.compactMap({ $0.env[ProcessSnapshot.portMarker] }).first.flatMap({ Int($0) }),
                  let holder = snapshot.procs.values.first(where: { $0.ports.contains(port) }),
                  !found.values.contains(where: { $0.ports.contains(port) }) else { continue }
            found[pid]?.ports = [port]
            found[pid]?.publicPorts = holder.publicPorts.intersection([port])
        }
        return found.values.sorted { ($0.root.start, $0.root.pid) < ($1.root.start, $1.root.pid) }
    }

    /// Climbs to the top of the server. A shell is kept only between two server processes: the shell above
    /// `npm run dev` is the user's terminal or the command an agent is running.
    private static func root(of proc: Proc, in snapshot: ProcessSnapshot, belongs: (Proc) -> Bool) -> Proc {
        var root = proc
        var current = proc
        while let parent = snapshot.procs[current.ppid], parent.pid > 1, !isProtected(parent), belongs(parent) {
            if !shells.contains(parent.name) || parent.env[ProcessSnapshot.marker] != nil { root = parent }
            current = parent
        }
        return root
    }

    private static func origin(of proc: Proc, in snapshot: ProcessSnapshot) -> Origin {
        if proc.env[ProcessSnapshot.marker] != nil { return .moorings }
        guard proc.env["CLAUDECODE"] != nil else { return other(of: proc, in: snapshot) }
        let session = proc.env["CLAUDE_PID"].flatMap { Int32($0) }.flatMap { snapshot.procs[$0] }
        return .agent(active: session.map { isAgent($0) && $0.start <= proc.start } ?? false)
    }

    /// The other agents do not say which of their processes runs the shell: one of theirs still above the server, in
    /// its folder, or their app open, counts as at work. Too careful rather than stopping what one is using.
    private static func other(of proc: Proc, in snapshot: ProcessSnapshot) -> Origin {
        guard let agent = CodingAgent.all.first(where: { agent in agent.variables.contains { proc.env[$0] != nil } })
        else { return .manual }
        let above = snapshot.ancestors(of: proc.pid).compactMap { snapshot.procs[$0] }.contains(where: isAgent)
        return .agent(active: above || snapshot.procs.values.contains { other in
            if let app = agent.app, other.path.contains("/\(app)/Contents/MacOS/") { return true }
            return agent.processes.contains(other.name) && Paths.contains(proc.cwd, other.cwd)
        })
    }
}
