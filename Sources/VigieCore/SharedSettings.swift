import Foundation

/// What a repository says in its `.vigie.json` of how to work on it, for everyone who clones it.
/// Only a proposal: cloning or pulling must not be enough to run something. Nothing of it is used before the user has
/// seen it and agreed, and what they answered is kept in `Project.shared`: a file that changes is proposed again.
public struct SharedSettings: Codable, Hashable, Sendable {
    public static let fileName = ".vigie.json"

    public var command: String?
    public var subfolder: String?
    public var install: String?
    public var port: Int?
    public var parallel: Bool?
    public var ports: [Int]?
    public var url: String?
    public var links: [String]?
    public var commands: [Project.Command]?

    /// One setting the proposal changes, as shown before it is accepted.
    public struct Change: Hashable, Sendable {
        public var label: String
        public var value: String
    }

    /// Those of `project` that make sense on another Mac.
    public init(_ project: Project) {
        (command, subfolder, install, url) = (project.command, project.subfolder, project.install, project.url)
        (port, parallel, ports) = (project.port, project.parallel, project.ports)
        (links, commands) = (project.links, project.commands)
    }

    private static let maxSize = 32_768

    /// Nil without a file. One that cannot be used throws what is wrong with it.
    /// - Parameter project: the one it is for, whose own settings may complete it.
    public static func read(in checkout: String, for project: Project? = nil) throws -> SharedSettings? {
        let path = checkout + "/" + fileName
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        // The repository wrote it: a link to a device would be read for ever.
        guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.size] as? Int ?? .max) <= maxSize,
              let data = FileManager.default.contents(atPath: path) else {
            throw LaunchError(message: tr("\(fileName) n'est pas un fichier lisible."))
        }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let settings: SharedSettings
        do { settings = try decoder.decode(SharedSettings.self, from: data) } catch {
            throw LaunchError(message: tr("\(fileName) n'a pas le format attendu."))
        }
        if let problem = settings.problem(for: project) { throw LaunchError(message: tr("\(fileName) : \(problem)")) }
        return settings
    }

    /// What the repository of `project` proposes that its user has neither answered nor set already.
    public static func proposal(for project: Project) throws -> SharedSettings? {
        guard let settings = try read(in: project.root, for: project), settings.fingerprint != project.shared,
              !settings.changes(to: project).isEmpty else { return nil }
        return settings
    }

    /// `project` with these settings. What the file does not mention stays, commands of another name included.
    public func accepted(by project: Project) -> Project { ignored(by: applied(to: project)) }

    public func ignored(by project: Project) -> Project {
        var result = project
        result.shared = fingerprint
        return result
    }

    /// Everything accepting would change, commands in full.
    public func changes(to project: Project) -> [Change] {
        let after = applied(to: project)
        let none = tr("aucun")
        func list(_ ports: [Int]?) -> String? { ports?.map(String.init).joined(separator: ", ") }
        let settings: [(String, String?, String?)] = [
            (tr("Commande"), project.command, after.command),
            (tr("Sous-dossier"), project.subfolder, after.subfolder),
            (tr("Installation"), project.install, after.install),
            (tr("Port"), project.port.map(String.init), after.port.map(String.init)),
            (tr("Un port par worktree"), project.hasPortPerWorktree ? tr("oui") : tr("non"), after.hasPortPerWorktree ? tr("oui") : tr("non")),
            (tr("Ports habituels"), list(project.ports), list(after.ports)),
            (tr("Adresse"), project.url, after.url),
            (tr("Fichiers partagés"), project.links?.joined(separator: ", "), after.links?.joined(separator: ", "))
        ]
        return settings.filter { $1 != $2 }.map { Change(label: $0, value: $2 ?? none) }
            + (after.commands ?? []).filter { !(project.commands ?? []).contains($0) }.map { command in
                let details = [command.port.map { tr("port \(String($0))") }, command.together == true ? tr("avec le projet") : nil]
                    .compactMap { $0 }.joined(separator: ", ")
                return Change(label: tr("Commande « \(command.name) »"), value: command.command + (details.isEmpty ? "" : " (\(details))"))
            }
    }

    /// Replaces the file of `checkout`, with one that can be read back.
    public func write(in checkout: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self) + Data("\n".utf8)
        if let problem = problem(for: nil) ?? (data.count > Self.maxSize ? Self.unreadable : nil) {
            throw LaunchError(message: tr("\(Self.fileName) : \(problem)"))
        }
        try data.write(to: URL(fileURLWithPath: checkout + "/" + Self.fileName), options: .atomic)
    }

    /// Of what it says: comments and layout do not count.
    var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Support.sha256((try? encoder.encode(self)) ?? Data())
    }

    private func merged(into project: Project) -> Project {
        var result = project
        result.command = command ?? project.command
        result.subfolder = subfolder ?? project.subfolder
        result.install = install ?? project.install
        result.port = port ?? project.port
        result.parallel = parallel ?? project.parallel
        result.ports = ports ?? project.ports
        result.url = url ?? project.url
        result.links = links ?? project.links
        if let commands {
            let names = Set(commands.map(\.name))
            result.commands = (project.commands ?? []).filter { !names.contains($0.name) } + commands
        }
        return result
    }

    private func applied(to project: Project) -> Project {
        let merged = merged(into: project)
        // Same form as what is typed in the settings: an empty text is no text.
        return ProjectDraft(merged).applied(to: merged) ?? merged
    }

    private static var unreadable: String {
        tr("un texte est trop long, ou contient des retours à la ligne ou des caractères invisibles.")
    }

    private func problem(for project: Project?) -> String? {
        let texts = [command, subfolder, install, url].compactMap { $0 } + (links ?? [])
            + (commands ?? []).flatMap { [$0.name, $0.command] }
        // What is accepted has to be what was seen.
        if texts.contains(where: { $0.count > 1000 || $0.unicodeScalars.contains(where: Self.isHidden) }) {
            return Self.unreadable
        }
        if let link = links?.first(where: { !Paths.staysInside($0) }) { return tr("« \(link) » n'est pas un fichier du dépôt.") }
        if commands?.contains(where: { $0.name.isEmpty }) == true { return tr("une commande n'a pas de nom.") }
        return ProjectDraft(merged(into: project ?? Project(name: "-", path: "/", command: "-"))).problem
    }

    /// Line breaks, and what reorders or hides the text around it.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
    }
}
