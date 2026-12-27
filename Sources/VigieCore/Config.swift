import Foundation

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    /// Main checkout; its other worktrees are discovered through git.
    public var path: String
    public var command: String
    /// Fixed port. When set, one worktree is served at a time and launching another one switches to it.
    /// When absent, worktrees run side by side and the framework picks the ports.
    public var port: Int?
    /// Usual ports of a project that runs several servers: launching a worktree stops the other worktree's servers
    /// holding them. Unlike `port`, another project may hold one, the framework then picks the next.
    public var ports: [Int]?
    /// `{port}` is replaced by the detected port.
    public var url: String?
    /// Gitignored files a fresh worktree lacks, symlinked from the main checkout.
    public var links: [String]?
    /// Run once per worktree, then on request when the lockfile has changed (see `Dependencies`).
    public var install: String?
    /// Other folders of the same product (a separate back end, a former clone): servers running below them belong to this
    /// project. One that is a repository brings its own worktrees along.
    public var folders: [String]?
    /// No longer followed; kept so that following it again restores its settings.
    public var hidden: Bool?

    public var id: String { path }

    public init(
        name: String, path: String, command: String, port: Int? = nil,
        url: String? = nil, links: [String]? = nil, install: String? = nil
    ) {
        self.name = name
        self.path = path
        self.command = command
        self.port = port
        self.url = url
        self.links = links
        self.install = install
    }

    public var root: String { Paths.real(path) }

    public var reservedPorts: Set<Int> { Set((port.map { [$0] } ?? []) + (ports ?? [])) }

    /// The custom address is the main server's: a test server on another port has no reason to answer there.
    public func url(port: Int) -> URL? {
        let custom = self.port == nil || self.port == port ? url : nil
        return URL(string: (custom ?? "http://localhost:{port}").replacingOccurrences(of: "{port}", with: String(port)))
    }
}

/// Nothing in the repository tells how to run it: only the user knows.
public struct UnknownCommand: LocalizedError {
    public var folder: String
    public var name: String { (folder as NSString).lastPathComponent }
    public var errorDescription: String? { "Rien dans « \(name) » ne dit comment le lancer." }
}

public struct Config: Codable, Hashable, Sendable {
    public var projects: [Project]
    /// Servers found below these folders are listed even when their project is not configured.
    public var scanRoots: [String]

    public init(projects: [Project] = [], scanRoots: [String] = ["~/Projects"]) {
        self.projects = projects
        self.scanRoots = scanRoots
    }

    /// Follows the repository `folder` belongs to, a worktree or a subfolder included. Following again a project that was
    /// unfollowed restores its settings.
    /// - Parameter command: replaces the one guessed. Without it, a repository that does not tell throws `UnknownCommand`.
    @discardableResult
    public mutating func follow(_ folder: String, command: String? = nil) throws -> Project {
        let real = Paths.real(folder)
        let main = Git.worktrees(of: real).first?.path ?? real
        if let index = projects.firstIndex(where: { $0.root == main || $0.root == real }) {
            projects[index].hidden = nil
            if let command { projects[index].command = command }
            return projects[index]
        }
        var project = Discovery.project(at: main)
        if project == nil, real != main, let inside = Discovery.project(at: real) {
            // Launched from the top of a worktree, as any other.
            let top = Git.worktrees(of: real).map(\.path).filter { Paths.contains($0, real) }.max { $0.count < $1.count } ?? main
            let subfolder = String(real.dropFirst(top.count + 1)).replacingOccurrences(of: "'", with: #"'\''"#)
            let enter = "cd '\(subfolder)' && "
            project = Project(
                name: (main as NSString).lastPathComponent, path: main, command: enter + inside.command, port: inside.port,
                install: inside.install.map { enter + $0 })
        }
        guard var project = project ?? command.map({ Project(name: (main as NSString).lastPathComponent, path: main, command: $0) })
        else { throw UnknownCommand(folder: main) }
        if let command { project.command = command }
        let links = Discovery.localFiles(in: main)
        project.links = links.isEmpty ? nil : links
        projects.append(project)
        return project
    }

    public mutating func unfollow(_ path: String) {
        guard let index = projects.firstIndex(where: { $0.root == Paths.real(path) }) else { return }
        projects[index].hidden = true
    }

    /// Makes the servers of the repository `folder` belongs to part of `path`'s project, and of no other.
    public mutating func attach(_ folder: String, to path: String) {
        let real = Paths.real(folder)
        let main = Git.worktrees(of: real).first?.path ?? real
        for index in projects.indices {
            var folders = (projects[index].folders ?? []).filter { Paths.real($0) != main }
            if projects[index].path == path { folders.append(main) }
            projects[index].folders = folders.isEmpty ? nil : folders
        }
    }

    public var followed: [Project] { projects.filter { $0.hidden != true } }

    public static var fileURL: URL {
        if let override = ProcessInfo.processInfo.environment["VIGIE_CONFIG"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/vigie/config.json")
    }

    /// A missing file is an empty config; an invalid one throws, so that it is never overwritten.
    public static func load() throws -> Config {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return Config() }
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: fileURL))
    }

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: Self.fileURL, options: .atomic)
    }
}

/// What Vigie writes down for itself, shared by the app and the command line.
enum Support {
    static func url(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Vigie/" + name)
    }

    static func read<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func write<T: Encodable>(_ value: T, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

public enum Paths {
    /// Same form as the kernel and git report (`/private/tmp`, not `/tmp`).
    public static func real(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard let resolved = realpath(expanded, nil) else { return expanded }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Among `items`, the one whose folder holds `path`. Agent worktrees live inside the main checkout: the deepest wins.
    public static func deepest<Item>(_ items: [Item], holding path: String, folder: (Item) -> String) -> Item? {
        items.filter { contains(folder($0), path) }.max { folder($0).count < folder($1).count }
    }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
