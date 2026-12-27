import Foundation

/// A running container that Docker Compose started from a folder, which tells whose it is.
public struct Container: Identifiable, Hashable, Sendable {
    public var id: String
    /// Name of the service in the compose file.
    public var name: String
    public var folder: String
    /// The ones published on this Mac.
    public var ports: [Int]

    /// `folders` (the checkouts and attached folders of every project) → what was started from each or below; the deepest
    /// wins, as for servers. Left out: what a command of a project runs (`docker compose up db`), which already shows it.
    public static func byFolder(
        _ containers: [Container], folders: [String], besides servers: [DevServer]
    ) -> [String: [Container]] {
        let places = Set(folders)
        let shown = Set(servers.filter { $0.worktree.map(places.contains) ?? false }.flatMap(\.ports))
        return containers.filter { $0.ports.isEmpty || !shown.isSuperset(of: $0.ports) }.reduce(into: [:]) { found, container in
            guard let folder = Paths.deepest(folders, holding: container.folder, folder: { $0 }) else { return }
            found[folder, default: []].append(container)
        }
    }
}

/// Asks Docker (or OrbStack, Colima, Podman behind the same command) what runs. Only ever stops a container, on request.
public enum Docker {
    private static let format = ["ID", "Ports", #"Label "com.docker.compose.service""#, #"Label "com.docker.compose.project.working_dir""#]
        .map { "{{.\($0)}}" }.joined(separator: "\t")

    /// - Parameter environment: the user's; read from their shell when absent.
    public static func containers(_ environment: [String: String]? = nil) async -> [Container] {
        let environment = await values(environment)
        return await Tool.waiting {
            guard let docker = Tool.find("docker", environment),
                  // Another machine's containers are not this Mac's, and asking for them would go through the network.
                  let host = Tool.run(docker, ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"], environment, timeout: 5),
                  host.output.hasPrefix("unix://"),
                  let list = Tool.run(docker, ["ps", "--no-trunc", "--format", format], environment, timeout: 5), list.status == 0
            else { return [] }
            return parse(list.output)
        }
    }

    public static func stop(_ container: Container) async throws {
        let environment = await values(nil)
        let result = await Tool.waiting {
            Tool.find("docker", environment).flatMap { Tool.run($0, ["stop", container.id], environment, timeout: 30) }
        }
        guard let result, result.status == 0 else {
            throw LaunchError(message: tr("Docker n'a pas arrêté « \(container.name) ».")
                + (result.map { "\n" + $0.errors.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""))
        }
    }

    private static func values(_ given: [String: String]?) async -> [String: String] {
        if let given { return given }
        return await ShellEnvironment.shared.values()
    }

    static func parse(_ list: String) -> [Container] {
        list.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            // Started by hand: nothing tells which project it is for.
            // A label may hold line breaks, and what follows one is no container: only a full identifier, never a name.
            guard fields.count == 4, fields[0].count == 64, fields[0].allSatisfy(\.isHexDigit),
                  !fields[2].isEmpty, fields[3].hasPrefix("/") else { return nil }
            return Container(id: fields[0], name: fields[2], folder: Paths.real(fields[3]), ports: ports(fields[1]))
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Of `127.0.0.1:5433->5432/tcp, [::]:8000-8002->8000-8002/tcp, 9000/tcp`.
    private static func ports(_ text: String) -> [Int] {
        Set(text.matches(of: #/:(\d+)(?:-(\d+))?->[\d-]+\/tcp/#).flatMap { match -> [Int] in
            guard let first = Int(match.1), let last = match.2.map({ Int($0) }) ?? first, first <= last, last <= 65535 else { return [] }
            return Array(first...last)
        }).sorted()
    }
}
