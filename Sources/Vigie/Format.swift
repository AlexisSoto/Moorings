import Foundation
import VigieCore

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

    /// Time spent working: hours, since a day of work is not 24 of them.
    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes >= 6000 { return "\(minutes / 60) h" }
        if minutes >= 60 { return "\(minutes / 60) h \(String(format: "%02d", minutes % 60))" }
        return minutes > 0 ? "\(minutes) min" : "< 1 min"
    }

    static func tokens(_ count: Int) -> String {
        let (value, unit) = count >= 999_500 ? (Double(count) / 1e6, " M") : (Double(count) / 1e3, " k")
        guard count >= 1000 else { return "\(count)" }
        return String(format: value < 10 ? "%.1f" : "%.0f", value).replacingOccurrences(of: ".", with: ",") + unit
    }

    /// Exact when it matters: cents below ten dollars. A price that leaves some model out is a minimum.
    static func money(_ cost: Cost) -> String {
        if cost.dollars == 0, cost.isPartial { return "? $" }
        let sign = cost.isPartial ? "> " : ""
        if cost.dollars > 0, cost.dollars < 0.01 { return "< 0,01 $" }
        let text = String(format: cost.dollars < 10 ? "%.2f" : "%.0f", cost.dollars).replacingOccurrences(of: ".", with: ",")
        guard cost.dollars >= 999.5 else { return sign + text + "\u{a0}$" }
        return sign + text.dropLast(3) + "\u{202f}" + text.suffix(3) + "\u{a0}$"
    }

    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))\u{a0}%" }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = format
        return formatter
    }
    private static let (hour, shortDay, longDay) = (formatter("HH:mm"), formatter("EEE HH:mm"), formatter("EEEE 'à' HH:mm"))

    /// `03:40`, or `ven. 07:00` when it is not within a day.
    static func reset(_ date: Date, now: Date) -> String {
        (date.timeIntervalSince(now) < 86400 ? hour : shortDay).string(from: date)
    }

    static func day(_ date: Date, now: Date) -> String {
        date.timeIntervalSince(now) < 86400 ? "à " + hour.string(from: date) : longDay.string(from: date)
    }

    /// Where the use of a limit leads.
    static func pace(_ window: Quota.Window, now: Date) -> String {
        if window.used >= 100 { return "Limite atteinte" }
        if window.resetsAt == nil { return "Pas encore entamée" }
        if let end = window.runsOut(now: now) { return "À ce rythme, limite atteinte \(day(end, now: now))" }
        guard let projection = window.projection(now: now) else { return "Trop tôt pour estimer le rythme" }
        return "À ce rythme, \(percent(projection)) à la remise à zéro"
    }

    /// `Claude : session 46 % (03:40), semaine 22 % (ven. 07:00)`.
    static func summary(_ quota: Quota, now: Date) -> String {
        let parts = [("session", quota.session), ("semaine", quota.week)].compactMap { name, window in
            window.map { window in "\(name) \(percent(window.used))" + (window.resetsAt.map { " (\(reset($0, now: now)))" } ?? "") }
        }
        return "\(quota.service.rawValue) : " + parts.joined(separator: ", ")
    }

    static func finished(_ agents: Int) -> String { agents > 1 ? "\(agents) agents ont fini" : "1 agent a fini" }

    static func title(of agent: LiveSession) -> String { agent.title ?? (agent.cwd as NSString).lastPathComponent }

    /// `MR !206 ouverte, CI échouée`.
    static func state(_ request: ChangeRequest) -> String {
        let state = switch request.state {
        case .open: request.isApproved ? "approuvée" : "ouverte"
        case .draft: "en brouillon"
        case .merged: "fusionnée"
        case .closed: "fermée"
        }
        guard request.isOpen else { return "\(request.label) \(state)" }
        return (["\(request.label) \(state)", request.checks.map(checks), request.hasConflicts ? "conflits" : nil] as [String?])
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// Short enough for one line: `3 MR ouvertes, CI échouée` when a feature spans several repositories, with the worst CI.
    static func states(_ requests: [ChangeRequest]) -> [String] {
        let open = requests.filter(\.isOpen)
        guard requests.count > 1 else { return requests.map(state) }
        guard open.count > 1 else { return open.isEmpty ? ["\(requests.count) \(kind(requests)) closes"] : open.map(state) }
        let order: [ChangeRequest.Checks] = [.failed, .running, .passed]
        let worst = order.first { check in open.contains { $0.checks == check } }
        return [(["\(open.count) \(kind(open)) ouvertes", worst.map(checks), open.contains(where: \.hasConflicts) ? "conflits" : nil] as [String?])
            .compactMap { $0 }.joined(separator: ", ")]
    }

    private static func kind(_ requests: [ChangeRequest]) -> String { requests[0].label.hasPrefix("MR") ? "MR" : "PR" }

    private static func checks(_ checks: ChangeRequest.Checks) -> String {
        switch checks {
        case .failed: "CI échouée"
        case .running: "CI en cours"
        case .passed: "CI ok"
        }
    }

    static func count(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count > 1 ? "s" : "")" }

    static func outcome(_ outcome: Worktree.Outcome) -> String {
        switch outcome {
        case .merged(let base): "Fusionnée dans \(base)"
        case .remoteDeleted: "Branche distante supprimée"
        }
    }

    /// Decimal units, as Activity Monitor shows them.
    static func memory(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1e9
        guard gigabytes >= 1 else { return "\(bytes / 1_000_000) Mo" }
        return String(format: "%.1f Go", gigabytes).replacingOccurrences(of: ".", with: ",")
    }

    /// What a worktree is called in the menu. The main checkout is known by its branch: `main` would read as one.
    static func place(_ worktree: Worktree) -> String {
        worktree.isMain && !worktree.branch.isEmpty ? worktree.branch : worktree.name
    }

    /// `feat/panier · il y a 5 min · 3 modifs`, the branch only when the name does not tell it.
    /// - Parameter now: nil to leave the date out.
    static func details(_ worktree: Worktree, now: Date?) -> String {
        let isTold = worktree.branch == worktree.name || worktree.branch.hasSuffix("/" + worktree.name)
        let parts = [
            worktree.isMain ? "checkout principal" : isTold ? nil : worktree.branch,
            now.flatMap { now in worktree.lastActivity.map { ago($0, now: now) } },
            worktree.changes > 0 ? count(worktree.changes, "modif") : nil,
            worktree.outcome == nil ? nil : "terminé"
        ]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func origin(_ origin: Origin) -> String {
        switch origin {
        case .vigie: Brand.name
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

    /// `shop-api · api-users`: the attached folder, then the part of it that runs.
    static func title(of server: DevServer, in annex: Annex) -> String {
        let name = title(of: server)
        return name == annex.name ? name : "\(annex.name) · \(name)"
    }

    static func title(of server: DevServer) -> String {
        if server.root.name == "kubectl" { return "kubectl " + server.root.args.dropFirst().joined(separator: " ") }
        return (server.root.cwd as NSString).lastPathComponent
    }
}
