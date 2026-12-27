import Foundation

/// How much of a subscription is used, as its own command line tells.
public struct Quota: Codable, Hashable, Sendable {
    public enum Service: String, Codable, CaseIterable, Sendable {
        case claude = "Claude", chatGPT = "ChatGPT"
    }

    /// A limit that starts afresh at a given time.
    public struct Window: Codable, Hashable, Sendable {
        /// Percentage, up to 100.
        public var used: Double
        /// Nil until its first use starts it.
        public var resetsAt: Date?
        public var length: TimeInterval
        /// The model it is about, when it is not about all of them.
        public var scope: String?

        public init(used: Double, resetsAt: Date?, length: TimeInterval, scope: String? = nil) {
            (self.used, self.resetsAt, self.length, self.scope) = (min(100, max(0, used)), resetsAt, length, scope)
        }

        /// Percentage of its time that is gone: what would be used at a steady pace. Nil when it has not started.
        public func elapsed(now: Date) -> Double? {
            resetsAt.map { min(100, max(0, 100 * (1 - $0.timeIntervalSince(now) / length))) }
        }

        /// Percentage used at the reset if it goes on like this. Nil when it is too early to tell.
        public func projection(now: Date) -> Double? {
            guard let elapsed = elapsed(now: now), elapsed >= 5 else { return nil }
            return used / elapsed * 100
        }

        /// When it runs out if it goes on like this, nil if that is after the reset.
        public func runsOut(now: Date) -> Date? {
            guard used < 100, let resetsAt, let elapsed = elapsed(now: now), let projection = projection(now: now), projection > 100 else { return nil }
            let start = resetsAt.addingTimeInterval(-length)
            return start.addingTimeInterval(length * elapsed / used)
        }

        public func level(now: Date) -> Level {
            Quota.level(used: used, projection: projection(now: now) ?? 0)
        }

        /// Once its reset has passed, it is empty until read again.
        func current(now: Date) -> Window {
            guard let resetsAt, resetsAt <= now else { return self }
            return Window(used: 0, resetsAt: nil, length: length, scope: scope)
        }
    }

    public enum Level: Int, Comparable, Sendable {
        case calm, fast, critical
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var service: Service
    /// Of a few hours.
    public var session: Window?
    public var week: Window?
    /// Weekly limits of a single model.
    public var scoped: [Window] = []
    public var readAt: Date

    public init(service: Service, session: Window?, week: Window?, scoped: [Window] = [], readAt: Date) {
        (self.service, self.session, self.week, self.scoped, self.readAt) = (service, session, week, scoped, readAt)
    }

    public func current(now: Date) -> Quota {
        Quota(
            service: service, session: session?.current(now: now), week: week?.current(now: now),
            scoped: scoped.map { $0.current(now: now) }, readAt: readAt)
    }

    /// Worth reading again whatever its age.
    public func hasReset(now: Date) -> Bool { current(now: now) != self }

    /// One figure for some limits.
    public struct Figure: Hashable, Sendable {
        public var used: Double
        public var level: Level
    }

    /// The one figure to watch: the session, unless the week is closer to run out. Several services count the same, as if
    /// the work could go to any of them: one that is used up is made up for by one that is not.
    public static func headline(_ quotas: [Quota], now: Date) -> Figure? {
        let figures = [quotas.compactMap(\.session), quotas.compactMap(\.week)].compactMap { average($0, now: now) }
        guard let worst = figures.map(\.level).max() else { return nil }
        return figures.first { $0.level == worst }
    }

    private static func average(_ windows: [Window], now: Date) -> Figure? {
        guard !windows.isEmpty else { return nil }
        let count = Double(windows.count)
        let used = windows.map(\.used).reduce(0, +) / count
        // When it is too early to tell where one leads, what it has used is all that is known.
        let projection = windows.map { $0.projection(now: now) ?? $0.used }.reduce(0, +) / count
        return Figure(used: used, level: level(used: used, projection: projection))
    }

    private static func level(used: Double, projection: Double) -> Level {
        if used >= 90 { return .critical }
        // The first percents say nothing of the pace.
        return used >= 10 && projection > 100 ? .fast : .calm
    }
}

// MARK: Reading

extension Quota {
    public struct Failure: Error, Sendable {
        public var message: String
    }

    static let session: TimeInterval = 5 * 3600
    static let week: TimeInterval = 7 * 86400

    private static var claudeFile: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json") }

    /// Whether the tool of this service was ever used on this Mac.
    public static func isAvailable(_ service: Service) -> Bool {
        FileManager.default.fileExists(atPath: service == .claude
            ? claudeFile.path : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json").path)
    }

    /// Asks the tool of the service, signed in by its user: Moorings never sees a password nor a token. Costs no quota.
    public static func read(_ service: Service, maxAge: TimeInterval) async -> Result<Quota, Failure> {
        switch service {
        case .claude:
            // Claude Code writes down what it was told last, when `/usage` is opened there too.
            if let known = claude(), Date().timeIntervalSince(known.readAt) < maxAge, !known.hasReset(now: Date()) { return .success(known) }
            let environment = await ShellEnvironment.shared.values()
            return await Tool.waiting { askClaude(environment) }
        case .chatGPT:
            let environment = await ShellEnvironment.shared.values()
            return await Tool.waiting { askCodex(environment) }
        }
    }

    private static func askClaude(_ environment: [String: String]) -> Result<Quota, Failure> {
        guard let path = Tool.find("claude", environment) else { return .failure(Failure(message: tr("Claude Code n'est pas installé"))) }
        let asked = Date()
        // A command of its own, answered without a model. Safe mode leaves the hooks, plugins and servers of the user out.
        let result = Tool.run(path, ["-p", "/usage", "--safe-mode", "--no-session-persistence"], environment, timeout: 30)
        // Whatever it printed is for humans: the figures are in the file it updated.
        if let quota = claude(), quota.readAt >= asked.addingTimeInterval(-1) { return .success(quota) }
        guard let result else { return .failure(Failure(message: tr("Claude Code n'a pas répondu"))) }
        return .failure(Failure(message: result.status == 0
            ? tr("Claude Code n'a pas donné de limites : abonnement non connecté, ou trop de demandes") : tr("Claude Code a refusé de répondre")))
    }

    private static func claude() -> Quota? { (try? Data(contentsOf: claudeFile)).flatMap(claude) }

    static func claude(_ data: Data) -> Quota? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = json["cachedUsageUtilization"] as? [String: Any], let limits = cache["utilization"] as? [String: Any],
              let readAt = cache["fetchedAtMs"] as? Double else { return nil }
        func window(_ json: Any?, _ percent: String, _ length: TimeInterval, scope: String? = nil) -> Window? {
            guard let json = json as? [String: Any], let used = json[percent] as? Double else { return nil }
            let reset = Transcript.date(json["resets_at"]).map { Date(timeIntervalSince1970: Double($0)) }
            return Window(used: used, resetsAt: reset, length: length, scope: scope)
        }
        let session = window(limits["five_hour"], "utilization", session)
        let week = window(limits["seven_day"], "utilization", week)
        guard session != nil || week != nil else { return nil }
        let scoped = (limits["limits"] as? [[String: Any]] ?? []).compactMap { limit -> Window? in
            guard limit["group"] as? String == "weekly", let scope = limit["scope"] as? [String: Any],
                  let model = (scope["model"] as? [String: Any])?["display_name"] as? String else { return nil }
            return window(limit, "percent", Self.week, scope: model)
        }
        return Quota(service: .claude, session: session, week: week, scoped: scoped, readAt: Date(timeIntervalSince1970: readAt / 1000))
    }

    private static func askCodex(_ environment: [String: String]) -> Result<Quota, Failure> {
        guard let path = Tool.find("codex", environment) else { return .failure(Failure(message: tr("Codex n'est pas installé"))) }
        let answer = Tool.ask(path, ["app-server"], environment, [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "moorings", "version": "1.0"]]],
            ["id": 2, "method": "account/rateLimits/read"]
        ])
        guard let answer else { return .failure(Failure(message: tr("Codex n'a pas répondu"))) }
        guard let quota = codex(answer, readAt: Date()) else {
            return .failure(Failure(message: tr("Codex n'a pas donné de limites : abonnement ChatGPT non connecté")))
        }
        return .success(quota)
    }

    static func codex(_ answer: [String: Any], readAt: Date) -> Quota? {
        guard let limits = (answer["result"] as? [String: Any])?["rateLimits"] as? [String: Any] else { return nil }
        let windows = ["primary", "secondary"].compactMap { key -> Window? in
            guard let json = limits[key] as? [String: Any], let used = json["usedPercent"] as? Double,
                  let minutes = json["windowDurationMins"] as? Double, minutes > 0 else { return nil }
            let reset = (json["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:))
            // Before its first use, the reset is always a whole window away.
            let isStarted = used > 0 || reset.map { $0.timeIntervalSince(readAt) < minutes * 60 - 60 } ?? false
            return Window(used: used, resetsAt: isStarted ? reset : nil, length: minutes * 60)
        }
        guard !windows.isEmpty else { return nil }
        // Some plans have a weekly limit only, given first.
        return Quota(
            service: .chatGPT, session: windows.first { $0.length <= 86400 }, week: windows.first { $0.length > 86400 }, readAt: readAt)
    }

    // MARK: Remembering

    private static var file: URL { Support.url("quotas.json") }
    /// Read last time, shown until the tools have answered.
    public static func saved() -> [Quota] { Support.read([Quota].self, from: file) ?? [] }
    public static func save(_ quotas: [Quota]) { Support.write(quotas, to: file) }
}
