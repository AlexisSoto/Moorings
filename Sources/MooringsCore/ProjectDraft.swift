import Foundation

/// A project as typed in the settings form: free text, checked before it reaches the config.
public struct ProjectDraft: Hashable, Sendable {
    public var name: String
    /// Empty for the root.
    public var subfolder: String
    public var command: String
    public var install: String
    public var portUse: PortUse
    public var port: String
    public var ports: String
    public var url: String
    public var links: [String]
    public var folders: [String]
    public var commands: [Command]

    public enum PortUse: CaseIterable, Sendable {
        /// The project's tool picks them.
        case free
        /// One worktree at a time, on `port`.
        case shared
        /// `port` for the main checkout, another one for each worktree.
        case perWorktree
    }

    /// One of `Project.commands`. A row left empty is no command.
    public struct Command: Hashable, Sendable, Identifiable {
        public let id = UUID()
        public var name = ""
        public var command = ""
        public var port = ""
        public var together = false

        public init() {}

        init(_ command: Project.Command) {
            (name, self.command, together) = (command.name, command.command, command.together == true)
            port = command.port.map(String.init) ?? ""
        }

        var isEmpty: Bool { [name, command, port].allSatisfy(\.trimmed.isEmpty) }
    }

    public init(_ project: Project) {
        name = project.name
        subfolder = project.subfolder ?? ""
        command = project.command
        install = project.install ?? ""
        portUse = project.port == nil ? .free : project.parallel == true ? .perWorktree : .shared
        port = project.port.map(String.init) ?? ""
        ports = (project.ports ?? []).map(String.init).joined(separator: ", ")
        url = project.url ?? ""
        links = project.links ?? []
        folders = project.folders ?? []
        commands = (project.commands ?? []).map(Command.init)
    }

    public var nameError: String? { name.trimmed.isEmpty ? tr("Le nom est obligatoire.") : nil }
    public var subfolderError: String? {
        // It has to exist in every worktree.
        subfolder.trimmed.isEmpty || Paths.staysInside(subfolder.trimmed)
            ? nil : tr("Un dossier du dépôt, par exemple apps/web.")
    }
    public var commandError: String? {
        if command.trimmed.isEmpty { return tr("La commande est obligatoire.") }
        return portUse == .free && command.contains("{port}") ? tr("{port} demande un port fixe.") : nil
    }
    public var portError: String? {
        portUse != .free && Self.port(port) == nil ? tr("Un port entre 1 et 65535.") : nil
    }
    public var portsError: String? {
        Self.ports(ports) == nil ? tr("Des ports séparés par des virgules, par exemple 3000, 5173.") : nil
    }
    public var urlError: String? {
        guard !url.trimmed.isEmpty else { return nil }
        let parsed = URL(string: url.trimmed.replacingOccurrences(of: "{port}", with: "3000")
            .replacingOccurrences(of: "{worktree}", with: "app"))
        return parsed?.host() != nil && ["http", "https"].contains(parsed?.scheme)
            ? nil : tr("Une adresse complète, par exemple https://app.localhost:{port}.")
    }
    public func error(of command: Command) -> String? {
        guard !command.isEmpty else { return nil }
        let name = command.name.trimmed
        // It is typed in a terminal (`projet:nom`) and names a log.
        if name.isEmpty || name.hasPrefix(".") || name.contains(where: { $0 == "/" || $0 == ":" || $0.isNewline }) {
            return tr("Un nom sans / ni :, par exemple worker.")
        }
        if commands.contains(where: { $0.id != command.id && $0.name.trimmed == name }) { return tr("Ce nom est déjà pris.") }
        if command.command.trimmed.isEmpty { return tr("La commande est obligatoire.") }
        return command.port.trimmed.isEmpty || Self.port(command.port) != nil ? nil : tr("Un port entre 1 et 65535.")
    }
    /// The first thing wrong with it.
    var problem: String? {
        ([nameError, subfolderError, commandError, portError, portsError, urlError] + commands.map(error)).compactMap { $0 }.first
    }
    public var isValid: Bool { problem == nil }

    /// `project` with the typed settings; nil while one of them is invalid.
    public func applied(to project: Project) -> Project? {
        guard isValid else { return nil }
        var result = project
        result.name = name.trimmed
        let subfolder = subfolder.trimmed.trimmingCharacters(in: ["/"])
        result.subfolder = subfolder.isEmpty ? nil : subfolder
        result.command = command.trimmed
        result.install = install.trimmed.isEmpty ? nil : install.trimmed
        result.port = portUse == .free ? nil : Self.port(port)
        result.parallel = portUse == .perWorktree ? true : nil
        let ports = Self.ports(ports) ?? []
        result.ports = ports.isEmpty ? nil : ports
        result.url = url.trimmed.isEmpty ? nil : url.trimmed
        result.links = links.isEmpty ? nil : links
        result.folders = folders.isEmpty ? nil : folders
        let commands = commands.filter { !$0.isEmpty }.map {
            Project.Command(
                name: $0.name.trimmed, command: $0.command.trimmed, port: Self.port($0.port), together: $0.together ? true : nil)
        }
        result.commands = commands.isEmpty ? nil : commands
        return result
    }

    private static func port(_ text: String) -> Int? {
        Int(text.trimmed).flatMap { (1...65535).contains($0) ? $0 : nil }
    }

    /// Nil when something in the list is not a port.
    private static func ports(_ text: String) -> [Int]? {
        let parts = text.split { $0 == "," || $0.isWhitespace }
        let ports = parts.compactMap { port(String($0)) }
        return ports.count == parts.count ? ports : nil
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
