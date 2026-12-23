import Foundation
import ServerBarCore

enum Format {
    static func uptime(since start: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(start)) / 60)
        let (days, hours) = (minutes / 1440, minutes / 60 % 24)
        if days > 0 { return hours > 0 ? "\(days) j \(hours) h" : "\(days) j" }
        if hours > 0 { return "\(hours) h \(String(format: "%02d", minutes % 60))" }
        return minutes > 0 ? "\(minutes) min" : "< 1 min"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(date) < 60 ? "à l'instant" : "il y a \(uptime(since: date, now: now))"
    }

    /// Decimal units, as Activity Monitor shows them.
    static func memory(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1e9
        guard gigabytes >= 1 else { return "\(bytes / 1_000_000) Mo" }
        return String(format: "%.1f Go", gigabytes).replacingOccurrences(of: ".", with: ",")
    }

    static func origin(_ origin: Origin) -> String {
        switch origin {
        case .serverBar: "ServerBar"
        case .agent(active: true): "agent actif"
        case .agent(active: false): "agent terminé"
        case .manual: "terminal"
        }
    }

    /// The port to open: the project's own, else the lowest (frameworks add HMR sockets on high ports).
    static func mainPort(_ server: DevServer, _ project: Project?) -> Int {
        if let port = project?.port, server.ports.contains(port) { return port }
        return server.ports.first ?? 0
    }

    struct Link: Hashable {
        var port: Int
        var label: String
    }

    /// Ports worth opening. In a monorepo, one per app: the lowest, frameworks add HMR sockets on higher ones.
    static func links(_ server: DevServer) -> [Link] {
        let isMulti = Set(server.apps.values).count > 1 || server.target != nil
        var seen = Set<String>()
        return server.ports.filter { port in
            guard isMulti, let app = server.apps[port] else { return true }
            return seen.insert(app).inserted
        }
        .map { port in Link(port: port, label: (isMulti ? server.apps[port].map { $0 + " " } ?? "" : "") + ":\(port)") }
    }

    static func lastUse(_ candidate: Candidate, now: Date = Date()) -> String {
        candidate.hasActiveAgent ? "agent actif" : candidate.lastUsed.map { ago($0, now: now) } ?? ""
    }

    static func title(of server: DevServer) -> String {
        if server.root.name == "kubectl" { return "kubectl " + server.root.args.dropFirst().joined(separator: " ") }
        return (server.root.cwd as NSString).lastPathComponent
    }
}
