import CryptoKit
import Foundation

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    /// Main checkout; its other worktrees are discovered through git.
    public var path: String
    /// Where in a checkout it is launched and installed; nil at the root.
    public var subfolder: String?
    public var command: String
    /// Fixed port. When set, one worktree is served at a time and launching another one switches to it.
    /// When absent, worktrees run side by side and the framework picks the ports.
    public var port: Int?
    /// With `port`: worktrees run side by side anyway, each on a port of its own (see `running(in:)`).
    public var parallel: Bool?
    /// Usual ports of a project that runs several servers: launching a worktree stops the other worktree's servers
    /// holding them. Unlike `port`, another project may hold one, the framework then picks the next.
    public var ports: [Int]?
    /// `{port}` is replaced by the detected port, `{worktree}` by the name of the folder of the worktree.
    public var url: String?
    /// Gitignored files a fresh worktree lacks, symlinked from the main checkout.
    public var links: [String]?
    /// Run once per worktree, then on request when the lockfile has changed (see `Dependencies`).
    public var install: String?
    /// Other folders of the same product (a separate back end, a former clone): servers running below them belong to this
    /// project. One that is a repository brings its own worktrees along.
    public var folders: [String]?
    /// What else it takes to work on it (a worker, a database), each launched on its own or along with `command`.
    public var commands: [Command]?
    /// Which `.moorings.json` its user accepted or ignored (see `SharedSettings`).
    public var shared: String?
    /// No longer followed; kept so that following it again restores its settings.
    public var hidden: Bool?

    public var id: String { path }

    public struct Command: Codable, Hashable, Sendable {
        public var name: String
        public var command: String
        /// The one it listens on. Without it, a worker: running is all there is to expect from it.
        public var port: Int?
        /// Launched and stopped with the project.
        public var together: Bool?

        public init(name: String, command: String, port: Int? = nil, together: Bool? = nil) {
            (self.name, self.command, self.port, self.together) = (name, command, port, together)
        }

        var target: Target {
            Target(name: name, command: command, ports: port.map { [$0] } ?? [], isCommand: true)
        }
    }

    /// What launching the whole project launches besides `command`.
    var companions: [Target] { (commands ?? []).filter { $0.together == true }.map(\.target) }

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

    /// Folder of a checkout that `command` runs in.
    public func workplace(in checkout: String) -> String { subfolder.map { checkout + "/" + $0 } ?? checkout }

    public var reservedPorts: Set<Int> { Set((port.map { [$0] } ?? []) + (ports ?? [])) }

    public var hasPortPerWorktree: Bool { parallel == true && port != nil }

    /// The fixed port, as `checkout` gets it.
    func port(in checkout: String) -> Int? { hasPortPerWorktree && checkout != root ? Self.port(of: checkout) : port }

    /// The project as `checkout` launches it: on its port, which replaces `{port}` in the command.
    func running(in checkout: String) -> Project {
        var result = self
        result.port = port(in: checkout)
        if let port = result.port { result.command = command.replacingOccurrences(of: "{port}", with: String(port)) }
        return result
    }

    /// Those its main server may hold in `checkout`: an agent launching it by hand gets the usual one.
    public func mainPorts(in checkout: String) -> Set<Int> { Set([port, port(in: checkout)].compactMap { $0 }) }

    /// Drawn from the path, so that a worktree keeps its address (bookmarks, cookies) with nothing to record. Two of them
    /// getting the same one, about once in 10,000, are served in turn. Below the ports the system hands out.
    static func port(of checkout: String) -> Int {
        // FNV-1a: `Hasher` changes with each launch.
        let hash = checkout.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return 20_000 + Int(hash % 10_000)
    }

    /// `feat_Cart` as part of a host name: `feat-cart`.
    static func hostName(of checkout: String) -> String {
        let name = (checkout as NSString).lastPathComponent.lowercased()
        let parts = name.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        return parts.isEmpty ? "app" : String(parts.joined(separator: "-").prefix(63))
    }

    /// The custom address is the main server's: a test server on another port has no reason to answer there.
    func url(port: Int, in checkout: String) -> URL? {
        let custom = self.port == nil || mainPorts(in: checkout).contains(port) ? url : nil
        return URL(string: (custom ?? "http://localhost:{port}")
            .replacingOccurrences(of: "{worktree}", with: Self.hostName(of: checkout))
            .replacingOccurrences(of: "{port}", with: String(port)))
    }
}

/// Nothing in the repository tells how to run it: only the user knows.
public struct UnknownCommand: LocalizedError {
    public var folder: String
    public var name: String { (folder as NSString).lastPathComponent }
    public var errorDescription: String? { tr("Rien dans « \(name) » ne dit comment le lancer.") }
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
    /// A subfolder counts only when the root does not tell how to run it.
    /// - Parameter command: replaces the one guessed. Without it, a repository that does not tell throws `UnknownCommand`.
    @discardableResult
    public mutating func follow(_ folder: String, command: String? = nil) throws -> Project {
        let real = Paths.real(folder)
        let checkouts = Git.worktrees(of: real).map(\.path)
        let main = checkouts.first ?? real
        let top = Paths.deepest(checkouts, holding: real, folder: { $0 }) ?? main
        let subfolder = real == top ? nil : String(real.dropFirst(top.count + 1))
        let inside = subfolder.flatMap { Discovery.project(at: top, subfolder: $0) }
        if let index = projects.firstIndex(where: { $0.root == main || $0.root == real }) {
            // One project per repository: its other apps would be left out without a word.
            if let current = projects[index].subfolder, projects[index].hidden != true, let subfolder, inside != nil,
               current != subfolder, command == nil {
                throw LaunchError(message: tr("« \(projects[index].name) » est déjà suivi, lancé dans \(current). Pour lancer \(subfolder) à la place, change le sous-dossier dans ses réglages."))
            }
            projects[index].hidden = nil
            if let command { projects[index].command = command }
            return projects[index]
        }
        guard (try? FileManager.default.contentsOfDirectory(atPath: real)) != nil else {
            throw LaunchError(message: tr("« \(folder) » n'est pas un dossier lisible."))
        }
        guard var project = Discovery.project(at: main) ?? inside ?? command.map({ Project(name: "", path: main, command: $0) })
        else { throw UnknownCommand(folder: main) }
        // The subfolder may have been read in another worktree.
        (project.name, project.path) = ((main as NSString).lastPathComponent, main)
        project.command = command ?? project.command
        project = Discovery.withLinks(project)
        projects.append(project)
        return project
    }

    /// Same, with what the `.moorings.json` of the repository proposes. To be called only when the user asked for it.
    @discardableResult
    public mutating func followShared(_ folder: String, command: String? = nil) throws -> Project {
        let real = Paths.real(folder)
        let main = Git.worktrees(of: real).first?.path ?? real
        guard let settings = try SharedSettings.read(in: main, for: projects.first { $0.root == main }) else {
            throw LaunchError(message: tr("Pas de \(SharedSettings.fileName) dans \(main)."))
        }
        var project = settings.accepted(by: try follow(folder, command: command ?? settings.command))
        project.command = command ?? project.command
        replace(project)
        return project
    }

    public mutating func replace(_ project: Project) {
        guard let index = projects.firstIndex(where: { $0.path == project.path }) else { return }
        projects[index] = project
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
        if let override = ProcessInfo.processInfo.environment["MOORINGS_CONFIG"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/moorings/config.json")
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

/// What Moorings writes down for itself, shared by the app and the command line.
enum Support {
    static func url(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Moorings/" + name)
    }

    static func read<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// A file of a repository, which may be anything: a committed link to `/dev/zero` would be read for ever, and repositories
    /// are looked at before the user follows them.
    static func contents(_ path: String, upTo limit: Int = 1 << 20) -> Data? {
        // Without waiting for the other end of a pipe.
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= limit else { return nil }
        guard let data = try? file.read(upToCount: limit) else { return status.st_size == 0 ? Data() : nil }
        return data
    }

    static func text(_ path: String) -> String? { contents(path).flatMap { String(data: $0, encoding: .utf8) } }

    /// Files people write, comments included.
    static func json(_ path: String) -> [String: Any]? {
        contents(path)
            .flatMap { try? JSONSerialization.jsonObject(with: $0, options: .json5Allowed) } as? [String: Any]
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func write<T: Encodable>(_ value: T, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

extension Unicode.Scalar {
    /// Line breaks, and what reorders or hides the text around it: a command that holds one is not what it looks like.
    var isHidden: Bool { [.control, .format, .lineSeparator, .paragraphSeparator].contains(properties.generalCategory) }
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

    /// Whether `path`, relative to a checkout, stays below it.
    static func staysInside(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~") && !path.split(separator: "/").contains("..")
    }

    /// `folder` and the ones above it, up to `top`.
    static func ancestors(of folder: String, upTo top: String) -> [String] {
        var found = [folder]
        while let last = found.last, last != top, contains(top, last) { found.append((last as NSString).deletingLastPathComponent) }
        return found
    }

    static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
