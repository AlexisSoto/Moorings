import Foundation

/// One app of a monorepo, or one command of the project, that can be launched on its own.
public struct Target: Hashable, Sendable, Identifiable {
    public var name: String
    public var command: String
    /// Ports written in the app's own configuration.
    public var ports: [Int]
    /// Comes from the settings, not from the repository.
    var isCommand = false
    /// Not expected to listen.
    public var isWorker: Bool { isCommand && ports.isEmpty }
    public var id: String { name }
}

extension DevServer {
    /// What it runs: the app it was launched for, or the only one listening (an agent's `pnpm --filter`).
    public func target(among targets: [Target]) -> Target? {
        let names = Set(apps.values)
        let name = target ?? (origin != .vigie && names.count == 1 ? names.first : nil)
        return targets.first { $0.name == name }
    }

    /// Its address on `port`. Outside of any project, nothing says more than the port.
    public func url(port: Int, of project: Project?) -> URL? {
        project?.url(port: port, in: worktree ?? root.cwd) ?? URL(string: "http://localhost:\(port)")
    }

    /// Whether it is `target` (nil: the whole project) that it runs. Side servers (tests, preview) on other ports do not count.
    public func runs(_ target: Target?, of project: Project, among targets: [Target]) -> Bool {
        if let target { return self.target == target.name || apps.values.contains(target.name) }
        guard self.target == nil, self.target(among: targets) == nil else { return false }
        // Launched as the project, even on a port its tool chose in spite of the one it was given.
        if origin == .vigie { return true }
        let reserved = project.reservedPorts.union(worktree.map(project.mainPorts) ?? [])
        return ports.isEmpty || reserved.isEmpty || !reserved.isDisjoint(with: ports)
    }
}

/// A repository of `scanRoots` with something to run.
public struct Candidate: Identifiable, Hashable, Sendable {
    public var project: Project
    public var location: String
    public var lastUsed: Date?
    public var hasActiveAgent: Bool
    public var id: String { project.path }
}

enum PackageManager: String {
    case npm, pnpm, yarn, bun

    init(root: String) {
        let has = { FileManager.default.fileExists(atPath: root + "/" + $0) }
        self = has("pnpm-lock.yaml") ? .pnpm : has("yarn.lock") ? .yarn : has("bun.lock") || has("bun.lockb") ? .bun : .npm
    }

    /// The folder that holds the lockfile and the packages of `folder`: the top of its workspace, when it is part of one.
    static func home(of folder: String, upTo checkout: String) -> String {
        let hasLockfile = { root in PackageManager(root: root).lockfiles.contains { FileManager.default.fileExists(atPath: root + "/" + $0) } }
        guard !hasLockfile(folder) else { return folder }
        return Paths.ancestors(of: folder, upTo: checkout).dropFirst()
            .first { Discovery.Manifest(folder: $0)?.hasWorkspaces == true && hasLockfile($0) } ?? folder
    }

    var lockfiles: [String] {
        switch self {
        case .npm: ["package-lock.json"]
        case .pnpm: ["pnpm-lock.yaml"]
        case .yarn: ["yarn.lock"]
        case .bun: ["bun.lock", "bun.lockb"]
        }
    }

    func install(root: String) -> String {
        guard self == .npm else { return "\(rawValue) install --frozen-lockfile" }
        return FileManager.default.fileExists(atPath: root + "/package-lock.json") ? "npm ci" : "npm install"
    }

    func run(_ script: String, package: String, folder: String) -> String {
        switch self {
        case .npm: "npm run \(script) -w '\(folder)'"
        case .pnpm: "pnpm --filter '\(package)' run \(script)"
        case .yarn: "yarn workspace '\(package)' run \(script)"
        case .bun: "bun run --filter '\(package)' \(script)"
        }
    }
}

public enum Discovery {
    struct Manifest {
        var name: String
        var scripts: [String: String]
        var hasWorkspaces: Bool

        init?(folder: String) {
            guard let json = Support.json(folder + "/package.json") else { return nil }
            name = json["name"] as? String ?? (folder as NSString).lastPathComponent
            scripts = json["scripts"] as? [String: String] ?? [:]
            hasWorkspaces = json["workspaces"] != nil
                || FileManager.default.fileExists(atPath: folder + "/pnpm-workspace.yaml")
        }
    }

    /// Settings guessed from the files at the root of `folder`, or in its `subfolder`; nil when they do not tell how to run it.
    public static func project(at folder: String, subfolder: String? = nil) -> Project? {
        let checkout = Paths.real(folder)
        let root = subfolder.map { checkout + "/" + $0 } ?? checkout
        guard let recipe = Recipe.framework(in: root) ?? scripts(in: root, of: checkout) ?? Recipe.tasks(in: root) else { return nil }
        var project = Project(
            name: (checkout as NSString).lastPathComponent, path: checkout, command: recipe.command, port: recipe.port,
            install: recipe.install)
        project.subfolder = subfolder
        project.ports = recipe.ports
        return project
    }

    private static func scripts(in root: String, of checkout: String) -> Recipe? {
        guard let manifest = Manifest(folder: root) else { return nil }
        let home = PackageManager.home(of: root, upTo: checkout)
        let manager = PackageManager(root: home)
        let apps = targets(in: root)

        let command: String
        if let script = Recipe.names.first(where: { manifest.scripts[$0] != nil }) {
            command = "\(manager.rawValue) run \(script)"
        } else if manager == .pnpm, !apps.isEmpty {
            command = "pnpm -r --parallel run dev"
        } else if let first = apps.first {
            command = first.command
        } else {
            return nil
        }

        var recipe = Recipe(command: command, install: manager.install(root: home))
        let config = viteConfig(in: root)
        // Without strictPort the framework moves to the next free port: worktrees can run side by side.
        if config.range(of: #"strictPort:\s*true"#, options: .regularExpression) != nil {
            recipe.port = ports(in: config).first
        }
        let appPorts = Set(apps.flatMap(\.ports)).sorted()
        if !appPorts.isEmpty { recipe.ports = appPorts }
        return recipe
    }

    /// Same as `project(at:)` plus the ignored files to share with worktrees, which costs a git call.
    public static func completeProject(at folder: String, subfolder: String? = nil) -> Project? {
        project(at: folder, subfolder: subfolder).map(withLinks)
    }

    static func withLinks(_ project: Project) -> Project {
        var project = project
        let links = localFiles(in: project.path)
        project.links = links.isEmpty ? nil : links
        return project
    }

    /// Ignored `.env*` files and certificates, wherever they are in the repository.
    static func localFiles(in root: String) -> [String] {
        Git.run(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], in: root).output
            .split(separator: "\0").map { $0.hasSuffix("/") ? String($0.dropLast()) : String($0) }
            .filter {
                let name = ($0 as NSString).lastPathComponent
                return !$0.contains("node_modules") && !$0.hasPrefix(".claude/")
                    && (name == ".env" || name.hasPrefix(".env.") || name == "certs")
            }
            .sorted()
    }

    /// The commands of the settings, which win over an app of the same name, then the apps of the repository.
    public static func targets(of project: Project) -> [Target] {
        let commands = (project.commands ?? []).map(\.target)
        return commands + targets(in: project.workplace(in: project.root)).filter { app in !commands.contains { $0.name == app.name } }
    }

    /// Apps of a monorepo: its packages with a dev script, libraries that only rebuild themselves left out.
    private static func targets(in root: String) -> [Target] {
        guard Manifest(folder: root)?.hasWorkspaces == true else { return [] }
        let manager = PackageManager(root: root)
        // A running app is recognised by the name of its folder: of two alike, only the first can be told.
        var names = Set<String>()
        return Workspaces.folders(in: root).compactMap { folder in
            let path = root + "/" + folder
            let name = (folder as NSString).lastPathComponent
            guard let app = Manifest(folder: path), let script = app.scripts["dev"],
                  isPlain(app.name), isPlain(folder), !Workspaces.onlyBuilds("dev", among: app.scripts),
                  names.insert(name).inserted else { return nil }
            let entry = Support.text(path + "/src/main.ts") ?? ""
            return Target(
                name: name, command: manager.run("dev", package: app.name, folder: folder),
                ports: ports(in: script + "\n" + viteConfig(in: path) + "\n" + entry))
        }
    }

    /// Whether `name`, which the repository chose, stays one word between the quotes of `PackageManager.run`: no shell escapes them alike.
    static func isPlain(_ name: String) -> Bool {
        !name.hasPrefix("-") && !name.unicodeScalars.contains { "'\\".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }
    }

    private static func viteConfig(in folder: String) -> String {
        ["vite", "nuxt", "astro"].flatMap { tool in ["ts", "js", "mjs", "mts"].map { "\(folder)/\(tool).config.\($0)" } }
            .compactMap(Support.text)
            .joined(separator: "\n")
    }

    static func ports(in text: String) -> [Int] {
        let pattern = #"(?:\bport:\s*|\bPORT\s*(?:\?\?|\|\|)\s*|--port[ =]|\s-p )['"]?(\d{4,5})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let found = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: 1), in: text).flatMap { Int(text[$0]) } }
        return Array(found.prefix(1))
    }

    // MARK: Candidates

    /// Repositories up to two levels below `roots`, the ones worked on last first.
    public static func candidates(in roots: [String], snapshot: ProcessSnapshot) -> [Candidate] {
        let agentFolders = Set(snapshot.procs.values.filter(Detector.isAgent).map(\.cwd))
        let sessions = claudeSessions()
        return roots.map(Paths.real).flatMap { root in
            repositories(below: root, depth: 2).compactMap { path in
                guard let project = project(at: path) else { return nil }
                let claude = sessions.filter { $0.key == encoded(path) || $0.key.hasPrefix(encoded(path) + "--claude-worktrees-") }
                return Candidate(
                    project: project,
                    location: String(path.dropFirst(root.count + 1)),
                    lastUsed: claude.values.max() ?? Paths.modified(path + "/.git/logs/HEAD"),
                    hasActiveAgent: agentFolders.contains { Paths.contains(path, $0) })
            }
        }
        .sorted {
            $0.hasActiveAgent != $1.hasActiveAgent ? $0.hasActiveAgent
                : ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast)
        }
    }

    /// Main checkouts only: a worktree's `.git` is a file.
    private static func repositories(below folder: String, depth: Int) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return entries.flatMap { entry -> [String] in
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  entry.lastPathComponent != "node_modules" else { return [] }
            let path = folder + "/" + entry.lastPathComponent
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &isDirectory) {
                return isDirectory.boolValue ? [path] : []
            }
            return depth > 1 ? repositories(below: path, depth: depth - 1) : []
        }
    }

    /// Claude Code keeps one folder per working directory; only names and dates are read.
    private static func claudeSessions() -> [String: Date] {
        let folder = NSHomeDirectory() + "/.claude/projects"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return Dictionary(uniqueKeysWithValues: names.compactMap { name in
            Paths.modified(folder + "/" + name).map { (name, $0) }
        })
    }

    static func encoded(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        })
    }
}
