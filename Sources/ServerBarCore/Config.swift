import Foundation

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    /// Main checkout; its other worktrees are discovered through git.
    public var path: String
    public var command: String
    /// Fixed port. When set, one worktree is served at a time and launching another one switches to it.
    /// When absent, worktrees run side by side and the framework picks the ports.
    public var port: Int?
    /// `{port}` is replaced by the detected port.
    public var url: String?
    /// Gitignored files a fresh worktree lacks, symlinked from the main checkout.
    public var links: [String]?
    /// Run only when `node_modules` is missing.
    public var install: String?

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

    public func url(port: Int) -> URL? {
        URL(string: (url ?? "http://localhost:{port}").replacingOccurrences(of: "{port}", with: String(port)))
    }
}

public struct Config: Codable, Hashable, Sendable {
    public var projects: [Project]
    /// Servers found below these folders are listed even when their project is not configured.
    public var scanRoots: [String]

    public init(projects: [Project] = [], scanRoots: [String] = ["~/Projects"]) {
        self.projects = projects
        self.scanRoots = scanRoots
    }

    public static var fileURL: URL {
        if let override = ProcessInfo.processInfo.environment["SERVER_BAR_CONFIG"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/server-bar/config.json")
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
}

extension Project {
    /// Best guess from the folder's contents; nil when there is no script to run.
    public static func detect(at folder: String) -> Project? {
        let root = Paths.real(folder)
        let files = FileManager.default
        func has(_ file: String) -> Bool { files.fileExists(atPath: root + "/" + file) }

        guard let data = files.contents(atPath: root + "/package.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = json["scripts"] as? [String: String],
              let script = ["dev", "start", "serve"].first(where: { scripts[$0] != nil })
                ?? scripts.keys.sorted().first(where: { $0.hasPrefix("dev:") })
        else { return nil }

        let (manager, install): (String, String) =
            has("pnpm-lock.yaml") ? ("pnpm", "pnpm install --frozen-lockfile")
            : has("yarn.lock") ? ("yarn", "yarn install --frozen-lockfile")
            : has("bun.lock") || has("bun.lockb") ? ("bun", "bun install --frozen-lockfile")
            : ("npm", has("package-lock.json") ? "npm ci" : "npm install")
        let links = [".env", ".env.local", ".env.development.local", "certs"]
            .filter { has($0) && Git.isIgnored($0, in: root) }

        return Project(
            name: (root as NSString).lastPathComponent, path: root, command: "\(manager) run \(script)",
            links: links.isEmpty ? nil : links, install: install)
    }
}
