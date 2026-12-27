import Foundation
import MooringsCore

enum Format {
    static func uptime(since start: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(start)) / 60)
        let (days, hours) = (minutes / 1440, minutes / 60 % 24)
        if days > 0 { return hours > 0 ? tr("\(days) j \(hours) h") : tr("\(days) j") }
        return hours > 0 ? hoursAndMinutes(minutes) : short(minutes)
    }

    private static func hoursAndMinutes(_ minutes: Int) -> String {
        tr("\(minutes / 60) h \(String(format: "%02d", minutes % 60))")
    }

    private static func short(_ minutes: Int) -> String { minutes > 0 ? "\(minutes) min" : "< 1 min" }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(date) < 60 ? tr("à l'instant") : tr("il y a \(uptime(since: date, now: now))")
    }

    /// Time spent working: hours, since a day of work is not 24 of them.
    static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes >= 6000 { return tr("\(minutes / 60) h") }
        return minutes >= 60 ? hoursAndMinutes(minutes) : short(minutes)
    }

    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(Language.locale))
    }

    static func tokens(_ count: Int) -> String {
        guard count >= 1000 else { return "\(count)" }
        let isMillions = count >= 999_500
        let value = Double(count) / (isMillions ? 1e6 : 1e3)
        let text = number(value, digits: value < 10 ? 1 : 0)
        return isMillions ? tr("\(text) M") : tr("\(text) k")
    }

    /// Exact when it matters: cents below ten dollars. A price that leaves some model out is a minimum.
    static func money(_ cost: Cost) -> String {
        if cost.dollars == 0, cost.isPartial { return dollars("?") }
        let isTiny = cost.dollars > 0 && cost.dollars < 0.01
        let text = number(isTiny ? 0.01 : cost.dollars, digits: cost.dollars < 10 ? 2 : 0)
        return (isTiny ? "< " : cost.isPartial ? "> " : "") + dollars(text)
    }

    private static func dollars(_ text: String) -> String { tr("\(text)\u{a0}$") }

    static func percent(_ value: Double) -> String { Int(value.rounded()).formatted(.percent.locale(Language.locale)) }

    /// - Parameter template: the parts to show, in the order and the clock of the language.
    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Language.locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
    private static let (hour, shortDay, longDay) = (formatter("jmm"), formatter("EEEjmm"), formatter("EEEE"))

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().year().hour().minute().locale(Language.locale))
    }

    /// `03:40`, or `ven. 07:00` when it is not within a day.
    static func reset(_ date: Date, now: Date) -> String {
        (date.timeIntervalSince(now) < 86400 ? hour : shortDay).string(from: date)
    }

    static func day(_ date: Date, now: Date) -> String {
        let time = hour.string(from: date)
        return date.timeIntervalSince(now) < 86400 ? tr("à \(time)") : tr("\(longDay.string(from: date)) à \(time)")
    }

    /// Where the use of a limit leads.
    static func pace(_ window: Quota.Window, now: Date) -> String {
        if window.used >= 100 { return tr("Limite atteinte") }
        if window.resetsAt == nil { return tr("Pas encore entamée") }
        if let end = window.runsOut(now: now) { return tr("À ce rythme, limite atteinte \(day(end, now: now))") }
        guard let projection = window.projection(now: now) else { return tr("Trop tôt pour estimer le rythme") }
        return tr("À ce rythme, \(percent(projection)) à la remise à zéro")
    }

    /// `Claude : session 46 % (03:40), semaine 22 % (ven. 07:00)`.
    static func summary(_ quota: Quota, now: Date) -> String {
        let parts = [(tr("session"), quota.session), (tr("semaine"), quota.week)].compactMap { name, window in
            window.map { window in "\(name) \(percent(window.used))" + (window.resetsAt.map { " (\(reset($0, now: now)))" } ?? "") }
        }
        return tr("\(quota.service.rawValue) : \(parts.joined(separator: ", "))")
    }

    static func calling(_ agents: [LiveSession]) -> String {
        let count = agents.count
        return agents.contains { $0.need != nil }
            ? tr(count, one: "1 agent t'attend", many: "\(count) agents t'attendent")
            : tr(count, one: "1 agent a fini", many: "\(count) agents ont fini")
    }

    static func waiting(for need: LiveSession.Need?) -> String {
        switch need {
        case .permission: tr("attend ta permission")
        case .answer: tr("attend ta réponse")
        case nil: tr("t'attend")
        }
    }

    static func title(of agent: LiveSession) -> String { agent.title ?? (agent.cwd as NSString).lastPathComponent }

    /// `MR !206 ouverte, CI échouée`.
    static func state(_ request: ChangeRequest) -> String {
        let state = switch request.state {
        case .open: request.isApproved ? tr("approuvée") : tr("ouverte")
        case .draft: tr("en brouillon")
        case .merged: tr("fusionnée")
        case .closed: tr("fermée")
        }
        guard request.isOpen else { return "\(request.label) \(state)" }
        return (["\(request.label) \(state)", request.checks.map(checks), request.hasConflicts ? tr("conflits") : nil] as [String?])
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// Short enough for one line: `3 MR ouvertes, CI échouée` when a feature spans several repositories, with the worst CI.
    static func states(_ requests: [ChangeRequest]) -> [String] {
        let open = requests.filter(\.isOpen)
        guard requests.count > 1 else { return requests.map(state) }
        guard open.count > 1 else { return open.isEmpty ? [tr("\(requests.count) \(kind(requests)) closes")] : open.map(state) }
        let order: [ChangeRequest.Checks] = [.failed, .running, .passed]
        let worst = order.first { check in open.contains { $0.checks == check } }
        return [([tr("\(open.count) \(kind(open)) ouvertes"), worst.map(checks), open.contains(where: \.hasConflicts) ? tr("conflits") : nil] as [String?])
            .compactMap { $0 }.joined(separator: ", ")]
    }

    private static func kind(_ requests: [ChangeRequest]) -> String { requests[0].label.hasPrefix("MR") ? "MR" : "PR" }

    private static func checks(_ checks: ChangeRequest.Checks) -> String {
        switch checks {
        case .failed: tr("CI échouée")
        case .running: tr("CI en cours")
        case .passed: tr("CI ok")
        }
    }

    static func sessions(_ count: Int) -> String { tr(count, one: "\(count) session", many: "\(count) sessions") }

    static func outcome(_ outcome: Worktree.Outcome) -> String {
        switch outcome {
        case .merged(let base): tr("Fusionnée dans \(base)")
        case .remoteDeleted: tr("Branche distante supprimée")
        }
    }

    /// Decimal units, as Activity Monitor shows them.
    static func memory(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1e9
        guard gigabytes >= 1 else { return tr("\(Int(bytes / 1_000_000)) Mo") }
        return tr("\(number(gigabytes, digits: 1)) Go")
    }

    /// What a worktree is called in the menu. The main checkout is known by its branch: `main` would read as one.
    static func place(_ worktree: Worktree) -> String {
        worktree.isMain && worktree.isInRepository ? worktree.branchLabel : worktree.name
    }

    /// `feat/panier · il y a 5 min · 3 modifs`, the branch only when the name does not tell it.
    /// - Parameter now: nil to leave the date out.
    static func details(_ worktree: Worktree, now: Date?) -> String {
        let isTold = worktree.branch == worktree.name || worktree.branch.hasSuffix("/" + worktree.name)
        let parts = [
            worktree.isMain ? tr("checkout principal") : isTold ? nil : worktree.branchLabel,
            now.flatMap { now in worktree.lastActivity.map { ago($0, now: now) } },
            worktree.changes > 0 ? tr(worktree.changes, one: "1 modif", many: "\(worktree.changes) modifs") : nil,
            worktree.outcome == nil ? nil : tr("terminé")
        ]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func origin(_ origin: Origin) -> String {
        switch origin {
        case .moorings: Brand.name
        case .agent(active: true): tr("agent actif")
        case .agent(active: false): tr("agent terminé")
        case .manual: "terminal"
        }
    }

    /// The port to open: the project's own, else the lowest (frameworks add HMR sockets on high ports).
    static func mainPort(_ server: DevServer, _ project: Project?) -> Int {
        let expected = project.flatMap { project in server.worktree.map(project.mainPorts) } ?? []
        return server.ports.first(where: expected.contains) ?? server.ports.first ?? 0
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
        candidate.hasActiveAgent ? tr("agent actif") : candidate.lastUsed.map { ago($0, now: now) } ?? ""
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
