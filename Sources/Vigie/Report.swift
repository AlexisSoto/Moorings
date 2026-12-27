import Foundation
import VigieCore

/// Everything Vigie knows about the work of agents, for `vigie activity`: whoever reads it builds their own report.
extension CLI {
    struct Report: Encodable {
        struct Agent: Encodable {
            var session: String
            /// Claude or Codex.
            var agent: String
            var title: String
            var folder: String
            var pid: Int32
            /// working, or waiting for its user.
            var state: String
            /// permission or answer, when it stopped before the end of its work.
            var need: String?
            var since: Date?
            var promptedAt: Date?
            /// Nil when it is on no followed project, or has not written anything yet.
            var project: String?
            var feature: String?
        }
        struct Count: Encodable {
            var input: Int
            var output: Int
            var cacheWrite: Int
            var cacheRead: Int

            init(_ tokens: Tokens) {
                (input, output, cacheWrite, cacheRead) = (tokens.input, tokens.output, tokens.cacheWrite, tokens.cacheRead)
            }
        }
        /// Same three figures at each level.
        struct Spent: Encodable {
            var seconds: Int
            var tokens: Count
            /// At the public API price, whatever the subscription.
            var costUSD: Double
            /// The price of some model is not known: `costUSD` is a minimum.
            var costIsPartial: Bool

            init(_ tokens: Tokens, _ cost: Cost, _ seconds: Int) {
                (self.seconds, self.tokens, costUSD, costIsPartial) = (seconds, Count(tokens), CLI.cents(cost.dollars), cost.isPartial)
            }
        }
        struct Day: Encodable {
            var day: String
            var spent: Spent
        }
        struct Model: Encodable {
            /// Followed by `long` or `fast` when that changed the price.
            var model: String
            var tokens: Count
            var costUSD: Double?
        }
        struct Session: Encodable {
            var id: String
            var agent: String
            var title: String?
            /// working, waiting or ended.
            var state: String
            var startedAt: Date
            var endedAt: Date
            var spent: Spent
            var models: [Model]
            var days: [Day]
        }
        struct Checkout: Encodable {
            var name: String
            var path: String
            var isMain: Bool
            var changes: Int
            /// merged, remoteDeleted, or nil while it is not done.
            var outcome: String?
            var mergedInto: String?
            /// Nil for the main checkout, which is never removed.
            var cleanup: Removal?
        }
        struct Removal: Encodable {
            var isSafe: Bool
            var blockers: [String]
            /// Commits no remote has.
            var localCommits: Int
        }
        struct Work: Encodable {
            var name: String
            var lastWorkAt: Date?
            var spent: Spent
            var worktree: Checkout?
            var requests: [ChangeRequest]
            var sessions: [Session]
        }
        struct Entry: Encodable {
            var name: String
            var path: String
            var spent: Spent
            var features: [Work]
            /// Why some pull or merge requests are missing.
            var requestProblems: [String]
        }

        var generatedAt = Date()
        /// Start of the period, nil for everything known.
        var since: Date?
        var agents: [Agent]
        var projects: [Entry]
    }

    static func cents(_ dollars: Double) -> Double { (dollars * 10_000).rounded() / 10_000 }

    static func activity(_ config: Config, _ options: Options) async throws {
        let checkouts = config.followed.map { (project: $0, worktrees: Git.worktrees(of: $0.root)) }
        var wanted = checkouts
        if let name = options.names.first {
            wanted = checkouts.filter { $0.project.name.lowercased() == name.lowercased() }
            guard let found = wanted.first else {
                throw LaunchError(message: tr("Projet inconnu. Disponibles : \(checkouts.map(\.project.name).joined(separator: ", "))"))
            }
            if let worktree = options.names.dropFirst().first, !found.worktrees.contains(where: { $0.name == worktree }) {
                throw LaunchError(message: tr("Worktree inconnu. Disponibles : \(found.worktrees.map(\.name).joined(separator: ", "))"))
            }
        }
        let (annexes, known) = Annex.all(of: checkouts)
        let snapshot = ProcessSnapshot.current()
        let live = LiveSession.all(in: snapshot)
        let since = options.days.map { Day.start(last: $0) }

        let folders = wanted.map { Forge.folders(of: $0.project, annexes: annexes[$0.project.path] ?? []) }
        async let answering = Forge().answers(for: folders.flatMap { $0 }, maxAge: 0)
        async let reading = ActivityIndex().history()
        let (answers, history) = await (answering, reading)

        var places: [String: (project: String, feature: String)] = [:]
        var entries: [(entry: Report.Entry, features: [Feature])] = []
        for ((project, worktrees), folders) in zip(wanted, folders) {
            let requests = answers[project.root]?.requests ?? []
            let states = await withTaskGroup(of: (Worktree, Cleanup?).self) { group in
                for worktree in worktrees {
                    group.addTask {
                        let worktree = Git.details(worktree, requests: requests)
                        return (worktree, worktree.isMain ? nil : Cleaner.inspect(worktree, main: project.root, snapshot: snapshot, live: live))
                    }
                }
                return await group.reduce(into: [(Worktree, Cleanup?)]()) { $0.append($1) }
            }
            let cleanups = Dictionary(uniqueKeysWithValues: states.compactMap { worktree, cleanup in cleanup.map { (worktree.path, $0) } })
            let others = checkouts.filter { $0.project.path != project.path }.flatMap { other in
                other.worktrees.map(\.path) + (annexes[other.project.path] ?? []).map(\.path)
            }
            var features = history.features(
                of: project, worktrees: states.map(\.0), annexes: annexes[project.path] ?? [], known: known, others: others,
                live: live, requests: folders.flatMap { answers[$0]?.requests ?? [] })
            for feature in features {
                for session in feature.sessions where session.isActive { places[session.id] = (project.name, feature.name) }
            }
            if let since {
                features = features.map { $0.since(since) }.filter { feature in
                    !feature.sessions.isEmpty || feature.requests.contains { ($0.updatedAt ?? .distantPast) >= since }
                }
            }
            if let name = options.names.dropFirst().first { features = features.filter { $0.worktree?.name == name } }
            let entry = Report.Entry(
                name: project.name, path: project.root,
                spent: Report.Spent(
                    features.reduce(Tokens()) { $0 + $1.tokens }, features.reduce(Cost()) { $0 + $1.cost }, Feature.seconds(of: features)),
                features: features.map { work($0, cleanups) },
                requestProblems: Set(folders.compactMap { answers[$0]?.problem }).sorted())
            entries.append((entry, features))
        }
        let agents = live.map { agent in
            Report.Agent(
                session: agent.id, agent: agent.agent, title: Format.title(of: agent), folder: agent.cwd, pid: agent.pid,
                state: agent.isWorking ? "working" : "waiting", need: agent.need?.rawValue, since: agent.since, promptedAt: agent.promptedAt,
                project: places[agent.id]?.project, feature: places[agent.id]?.feature)
        }
        if options.flags.contains("--json") {
            return try printJSON(Report(since: since, agents: agents, projects: entries.map(\.entry)))
        }
        for (entry, features) in entries { show(entry, features) }
        if options.names.isEmpty { show(agents) }
    }

    private static func work(_ feature: Feature, _ cleanups: [String: Cleanup]) -> Report.Work {
        Report.Work(
            name: feature.name, lastWorkAt: feature.lastWork, spent: Report.Spent(feature.tokens, feature.cost, feature.seconds),
            worktree: feature.worktree.map { worktree in
                let (outcome, base): (String?, String?) = switch worktree.outcome {
                case .merged(let base): ("merged", base)
                case .remoteDeleted: ("remoteDeleted", nil)
                case nil: (nil, nil)
                }
                return Report.Checkout(
                    name: worktree.name, path: worktree.path, isMain: worktree.isMain, changes: worktree.changes,
                    outcome: outcome, mergedInto: base,
                    cleanup: cleanups[worktree.path].map {
                        Report.Removal(isSafe: $0.isSafe, blockers: $0.blockers, localCommits: $0.localCommits)
                    })
            },
            requests: feature.requests,
            sessions: feature.sessions.map { session in
                Report.Session(
                    id: session.id, agent: session.agent, title: session.title,
                    state: session.live.map { $0.isWorking ? "working" : "waiting" } ?? "ended",
                    startedAt: session.start, endedAt: session.end,
                    spent: Report.Spent(session.tokens, session.cost, session.spans.seconds),
                    models: session.uses.map { Report.Model(model: $0.model, tokens: Report.Count($0.tokens), costUSD: $0.dollars.map(cents)) },
                    days: session.work.map { Report.Day(day: $0.day, spent: Report.Spent($0.tokens, $0.cost, $0.seconds)) })
            })
    }

    private static func show(_ entry: Report.Entry, _ features: [Feature]) {
        let cost = features.reduce(Cost()) { $0 + $1.cost }
        let tokens = features.reduce(Tokens()) { $0 + $1.tokens }
        print("\(entry.name)  \(Format.money(cost))  \(Format.tokens(tokens.total)) tokens  \(Format.duration(entry.spent.seconds))")
        for feature in features {
            var parts: [String] = []
            if !feature.sessions.isEmpty {
                parts += [
                    Format.money(feature.cost), Format.tokens(feature.tokens.total), Format.duration(feature.seconds),
                    Format.sessions(feature.sessions.count)
                ]
            }
            parts += feature.requests.map(Format.state)
            if let outcome = feature.worktree?.outcome { parts.append(Format.outcome(outcome)) }
            if feature.isActive { parts.append(feature.isWorking ? tr("agent actif") : tr("agent en attente")) }
            print("  \(feature.worktree == nil ? "○" : "●") \(feature.name)  \(parts.joined(separator: " · "))")
        }
        for problem in entry.requestProblems { print("  ⚠ \(problem)") }
    }

    private static func show(_ agents: [Report.Agent]) {
        guard !agents.isEmpty else { return }
        print(tr("Agents ouverts"))
        for agent in agents {
            let place = agent.project.map { $0 + (agent.feature.map { " · " + $0 } ?? "") } ?? (agent.folder as NSString).lastPathComponent
            let state = agent.state == "working" ? tr("travaille") : Format.waiting(for: agent.need.flatMap(LiveSession.Need.init))
            print("  \(agent.state == "working" ? "●" : "○") \(agent.title)  (\(place))  \(state)\(agent.since.map { " " + tr("depuis \(Format.uptime(since: $0))") } ?? "")")
        }
    }
}
