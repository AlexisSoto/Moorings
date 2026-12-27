import Foundation

public struct Tokens: Codable, Hashable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    /// The conversation read again at each message: huge numbers, billed about a tenth of the rest.
    public var cacheRead = 0
    /// Part of `cacheWrite` kept for an hour rather than five minutes, which costs more.
    public var cacheWriteHour = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, cacheWriteHour: Int = 0) {
        (self.input, self.output, self.cacheWrite, self.cacheRead) = (input, output, cacheWrite, cacheRead)
        self.cacheWriteHour = cacheWriteHour
    }

    /// Read or written for the first time: what tells the size of a piece of work.
    public var total: Int { input + output + cacheWrite }

    public static func + (a: Tokens, b: Tokens) -> Tokens {
        Tokens(input: a.input + b.input, output: a.output + b.output, cacheWrite: a.cacheWrite + b.cacheWrite,
               cacheRead: a.cacheRead + b.cacheRead, cacheWriteHour: a.cacheWriteHour + b.cacheWriteHour)
    }
}

/// Stretches of time during which an agent worked, in seconds since 1970.
public struct Spans: Codable, Hashable, Sendable {
    /// Beyond this silence the agent was waiting for someone, not working.
    static let pause = 600

    private(set) var ranges: [[Int]] = []

    public init() {}

    /// Dates come almost always in order: the last range is the one to extend.
    mutating func add(_ date: Int) {
        if let last = ranges.last, date >= last[0], date <= last[1] + Self.pause {
            ranges[ranges.count - 1][1] = max(last[1], date)
        } else {
            ranges.append([date, date])
        }
    }

    /// Agents working at the same time count once.
    static func union(_ all: [Spans]) -> Spans {
        var result = Spans()
        for range in all.flatMap(\.ranges).sorted(by: { $0[0] < $1[0] }) {
            if let last = result.ranges.last, range[0] <= last[1] {
                result.ranges[result.ranges.count - 1][1] = max(last[1], range[1])
            } else {
                result.ranges.append(range)
            }
        }
        return result
    }

    public var seconds: Int { ranges.reduce(0) { $0 + $1[1] - $1[0] } }
    var start: Int { ranges.map { $0[0] }.min() ?? 0 }
    var end: Int { ranges.map { $0[1] }.max() ?? 0 }

    func since(_ date: Int) -> Spans {
        var result = Spans()
        result.ranges = ranges.filter { $0[1] >= date }.map { [max($0[0], date), $0[1]] }
        return result
    }

    /// Seconds of each day, in local time.
    var byDay: [String: Int] {
        var days: [String: Int] = [:]
        for range in ranges {
            var start = range[0]
            while true {
                let next = min(Day.end(of: start), range[1])
                days[Day.name(start), default: 0] += next - start
                if next >= range[1] { break }
                start = next
            }
        }
        return days
    }
}

/// Days of the user's calendar, as `2026-12-27`.
public enum Day {
    static func name(_ date: Int) -> String {
        var (time, parts) = (time_t(date), tm())
        localtime_r(&time, &parts)
        func two(_ value: Int32) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(parts.tm_year + 1900)-\(two(parts.tm_mon + 1))-\(two(parts.tm_mday))"
    }

    /// First second of the next day. Not a day of 86 400 seconds: two a year are not.
    static func end(of date: Int) -> Int {
        var (time, parts) = (time_t(date), tm())
        localtime_r(&time, &parts)
        (parts.tm_hour, parts.tm_min, parts.tm_sec, parts.tm_isdst) = (0, 0, 0, -1)
        parts.tm_mday += 1
        return max(mktime(&parts), date + 1)
    }

    /// Midnight, `count` days ago: 1 is today only.
    public static func start(last count: Int, now: Date = Date()) -> Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: 1 - count, to: calendar.startOfDay(for: now)) ?? now
    }
}

/// What one transcript file says, kept once the agent has deleted it.
struct Transcript: Codable, Hashable, Sendable {
    /// Work done from one folder, on one branch.
    struct Slice: Codable, Hashable, Sendable {
        var folder: String
        var branch: String?
        /// Day → rate (see `Prices.rate`) → tokens. By day because no one can tell afterwards, once the file is gone.
        var days: [String: [String: Tokens]] = [:]
        var spans = Spans()
    }

    var agent: String
    var session: String
    var title: String?
    var slices: [Slice] = []
    /// How far the file has been read: transcripts only grow, and there are gigabytes of them.
    var offset = 0
    /// A message is written once per block it holds, with the same count each time.
    var recentMessages: [String] = []
    /// Codex says where it is once in a while, and counts from the start of the session.
    var folder: String?
    var branch: String?
    var model: String?
    var counted = Tokens()

    mutating func add(_ tokens: Tokens, _ rate: String, at date: Int, folder: String, branch: String?) {
        let index = slices.lastIndex { $0.folder == folder && $0.branch == branch } ?? slices.endIndex
        if index == slices.endIndex { slices.append(Slice(folder: folder, branch: branch)) }
        if tokens != Tokens() {
            let day = Day.name(date)
            slices[index].days[day, default: [:]][rate] = (slices[index].days[day]?[rate] ?? Tokens()) + tokens
        }
        slices[index].spans.add(date)
    }

    // MARK: Reading

    /// Reads what was added to `file` since last time.
    mutating func update(from file: URL) {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return }
        if data.count < offset { self = Transcript(agent: agent, session: session) }
        let isCodex = agent == "Codex"
        let markers = isCodex
            ? [#""type":"token_count""#, #""type":"turn_context""#, #""type":"session_meta""#]
            : [#""type":"assistant""#, #""type":"ai-title""#, #""type":"custom-title""#]
        let searches = markers.map(Search.init)
        var messages = Set(recentMessages)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            while offset < bytes.count, let end = memchr(base + offset, 10, bytes.count - offset) {
                let line = UnsafeRawBufferPointer(start: base + offset, count: UnsafeRawPointer(end) - (base + offset))
                offset += line.count + 1
                // Most of the volume is tool results and file contents: only lines that matter are decoded.
                guard searches.contains(where: { $0.matches(line) }) else { continue }
                autoreleasepool {
                    let copy = Data(line)
                    guard let json = try? JSONSerialization.jsonObject(with: copy) as? [String: Any] else { return }
                    if isCodex { readCodex(json) } else { readClaude(json, &messages) }
                }
            }
        }
    }

    private mutating func readClaude(_ json: [String: Any], _ messages: inout Set<String>) {
        switch json["type"] as? String {
        case "ai-title": title = json["aiTitle"] as? String ?? title
        case "custom-title": title = json["customTitle"] as? String ?? title
        case "assistant":
            guard let message = json["message"] as? [String: Any], let usage = message["usage"] as? [String: Any],
                  let id = message["id"] as? String, let model = message["model"] as? String, model != "<synthetic>",
                  let folder = json["cwd"] as? String, let date = Self.date(json["timestamp"]) else { return }
            var tokens = Tokens()
            if messages.insert(id).inserted {
                recentMessages = recentMessages.suffix(49) + [id]
                tokens = Tokens(
                    input: usage["input_tokens"] as? Int ?? 0, output: usage["output_tokens"] as? Int ?? 0,
                    cacheWrite: usage["cache_creation_input_tokens"] as? Int ?? 0,
                    cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0,
                    cacheWriteHour: (usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"] as? Int ?? 0)
            }
            let rate = Prices.rate(
                model, prompt: tokens.input + tokens.cacheWrite + tokens.cacheRead, isFast: usage["speed"] as? String == "fast")
            add(tokens, rate, at: date, folder: folder, branch: json["gitBranch"] as? String)
        default: break
        }
    }

    private mutating func readCodex(_ json: [String: Any]) {
        guard let payload = json["payload"] as? [String: Any] else { return }
        folder = payload["cwd"] as? String ?? folder
        branch = (payload["git"] as? [String: Any])?["branch"] as? String ?? branch
        model = payload["model"] as? String ?? model
        guard payload["type"] as? String == "token_count", let folder, let date = Self.date(json["timestamp"]),
              let info = payload["info"] as? [String: Any], let usage = info["total_token_usage"] as? [String: Any]
        else { return }
        let cached = usage["cached_input_tokens"] as? Int ?? 0
        let now = Tokens(
            input: (usage["input_tokens"] as? Int ?? 0) - cached, output: usage["output_tokens"] as? Int ?? 0, cacheRead: cached)
        // A count that goes down has started over.
        let before = now.total + now.cacheRead < counted.total + counted.cacheRead ? Tokens() : counted
        counted = now
        // The count is of the whole session, the price depends on the last message alone.
        let prompt = (info["last_token_usage"] as? [String: Any])?["input_tokens"] as? Int ?? 0
        add(Tokens(input: max(0, now.input - before.input), output: max(0, now.output - before.output),
                   cacheRead: max(0, now.cacheRead - before.cacheRead)),
            Prices.rate(model ?? "?", prompt: prompt), at: date, folder: folder, branch: branch)
    }

    /// `2026-12-27T00:17:01.123Z`: a date formatter would take longer than all the rest.
    static func date(_ value: Any?) -> Int? {
        guard let text = value as? String, text.utf8.count >= 19 else { return nil }
        let digits = text.utf8.prefix(19).split { !(48...57).contains($0) }
            .map { $0.reduce(0) { $0 * 10 + Int32($1) - 48 } }
        guard digits.count == 6 else { return nil }
        var time = tm()
        (time.tm_year, time.tm_mon, time.tm_mday) = (digits[0] - 1900, digits[1] - 1, digits[2])
        (time.tm_hour, time.tm_min, time.tm_sec) = (digits[3], digits[4], digits[5])
        return timegm(&time)
    }
}

/// Looks for a text by jumping over its length at a time (Horspool): the system's `memmem` looks at every byte, and
/// takes most of a minute on a few gigabytes.
private struct Search {
    private let text: [UInt8]
    private var jumps: [Int]

    init(_ text: String) {
        self.text = Array(text.utf8)
        jumps = Array(repeating: self.text.count, count: 256)
        for (index, byte) in self.text.dropLast().enumerated() { jumps[Int(byte)] = self.text.count - 1 - index }
    }

    func matches(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return false }
        return text.withUnsafeBufferPointer { text in
            jumps.withUnsafeBufferPointer { jumps in
                var end = text.count - 1
                while end < bytes.count {
                    let last = bytes[end]
                    if last == text[text.count - 1], memcmp(base + end - (text.count - 1), text.baseAddress!, text.count) == 0 { return true }
                    end += jumps[Int(last)]
                }
                return false
            }
        }
    }
}

/// Reads the transcripts of Claude Code and Codex, and remembers what they said: both delete the old ones.
/// Only counts, dates, folders, branches and titles are kept, on this Mac.
public actor ActivityIndex {
    private struct Saved: Codable {
        var version = 2
        var transcripts: [String: Transcript] = [:]
    }

    private let file: URL
    private let home: URL
    private var saved: Saved?

    public init() {
        self.init(home: FileManager.default.homeDirectoryForCurrentUser, file: Support.url("activity.json"))
    }

    init(home: URL, file: URL) {
        self.home = home
        self.file = file
    }

    /// Up to date with the files. Slow the first time only.
    public func history() -> History {
        let old = saved ?? Support.read(Saved.self, from: file).flatMap { $0.version == Saved().version ? $0 : nil } ?? Saved()
        let grown = files().filter { old.transcripts[$0.path]?.offset != $0.size }.sorted { $0.size > $1.size }
        var new = old
        let lock = NSLock()
        // A few at a time: the disk waits for one reader, and the servers need the other cores. Sorted by size, then
        // dealt out, so that each reader gets about as much.
        let readers = 4
        DispatchQueue.concurrentPerform(iterations: readers) { reader in
            for index in stride(from: reader, to: grown.count, by: readers) {
                let (path, _, agent, session) = grown[index]
                var transcript = old.transcripts[path] ?? Transcript(agent: agent, session: session)
                transcript.update(from: home.appendingPathComponent(path))
                lock.withLock { new.transcripts[path] = transcript }
            }
        }
        if new.transcripts != old.transcripts { Support.write(new, to: file) }
        saved = new
        return History(transcripts: Array(new.transcripts.values))
    }

    /// Paths below the home folder.
    private func files() -> [(path: String, size: Int, agent: String, session: String)] {
        [("Claude", ".claude/projects"), ("Codex", ".codex/sessions")].flatMap { agent, folder in
            Self.transcripts(below: home.appendingPathComponent(folder).path).map { path, size in
                let parts = path.split(separator: "/")
                // `<folder>/<session>/subagents/agent-….jsonl` is part of the session.
                let session = agent == "Claude" && parts.count > 2 ? String(parts[1]) : String(parts[parts.count - 1].dropLast(6))
                return (folder + "/" + path, size, agent, session)
            }
        }
    }

    /// Thousands of files, each time: `FileManager` takes five times longer.
    private static func transcripts(below root: String) -> [(path: String, size: Int)] {
        var roots = [strdup(root), nil]
        defer { free(roots[0]) }
        guard let walk = fts_open(&roots, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else { return [] }
        defer { fts_close(walk) }
        var found: [(String, Int)] = []
        while let entry = fts_read(walk)?.pointee {
            guard Int32(entry.fts_info) == FTS_F else { continue }
            let path = String(cString: entry.fts_path)
            if path.hasSuffix(".jsonl") { found.append((String(path.dropFirst(root.count + 1)), Int(entry.fts_statp.pointee.st_size))) }
        }
        return found
    }
}

/// A Claude Code session running now.
public struct LiveSession: Identifiable, Hashable, Sendable {
    public var id: String
    public var cwd: String
    public var pid: Int32 = 0
    public var title: String?
    /// In a tab of VS Code, rather than in a terminal.
    public var isInEditorTab = false
    /// False once it has given the hand back to its user.
    public var isWorking = true
    /// Start of that state.
    public var since: Date?
    /// Last message of its user.
    public var promptedAt: Date?

    public static func all(in snapshot: ProcessSnapshot) -> [LiveSession] {
        let folder = NSHomeDirectory() + "/.claude/sessions"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap { name in
            guard name.hasSuffix(".json"), let pid = Int32(name.dropLast(5)), let proc = snapshot.procs[pid], Detector.isAgent(proc),
                  // The one asked for the quota.
                  proc.ppid != getpid(),
                  let data = FileManager.default.contents(atPath: folder + "/" + name),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return LiveSession(json, pid: pid)
        }.sorted { $0.id < $1.id }
    }

    init(id: String, cwd: String) { (self.id, self.cwd) = (id, cwd) }

    init?(_ json: [String: Any], pid: Int32) {
        guard let id = json["sessionId"] as? String, let cwd = json["cwd"] as? String else { return nil }
        func date(_ key: String) -> Date? { (json[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        self.init(id: id, cwd: cwd)
        self.pid = pid
        title = json["name"] as? String
        isInEditorTab = json["entrypoint"] as? String == "claude-vscode"
        // Older versions do not say: such a session is never reported as finished.
        isWorking = (json["status"] as? String).map { $0 == "busy" } ?? true
        (since, promptedAt) = (date("statusUpdatedAt"), date("promptedAt"))
    }

    /// Waits for its user since not too long: tabs left open for days are no longer news.
    public func isWaiting(now: Date = Date()) -> Bool {
        !isWorking && since.map { now.timeIntervalSince($0) < 12 * 3600 } ?? false
    }

    /// How long its last turn took.
    public var turn: TimeInterval? {
        guard !isWorking, let since, let promptedAt, since > promptedAt else { return nil }
        return since.timeIntervalSince(promptedAt)
    }

    /// The ones that gave the hand back between two readings. Quick answers are left out: their user has not looked away.
    public static func finished(from old: [LiveSession], to new: [LiveSession]) -> [LiveSession] {
        let working = Set(old.filter(\.isWorking).map(\.id))
        return new.filter { working.contains($0.id) && ($0.turn ?? 0) >= 30 }
    }
}

/// One conversation with an agent, for the part of it spent on a feature.
public struct AgentSession: Identifiable, Hashable, Sendable {
    public var id: String
    public var agent: String
    public var title: String?
    /// Day → rate → tokens.
    var days: [String: [String: Tokens]] = [:]
    public var spans = Spans()
    /// Running now, and on this feature last.
    public var live: LiveSession?

    public var isActive: Bool { live != nil }
    /// By rate: the model, followed by `long` or `fast` when that changes its price.
    public var models: [String: Tokens] { days.values.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) } }
    public var tokens: Tokens { days.values.flatMap(\.values).reduce(Tokens(), +) }
    public var cost: Cost { Prices.cost(models) }
    public var start: Date { Date(timeIntervalSince1970: Double(spans.start)) }
    public var end: Date { Date(timeIntervalSince1970: Double(spans.end)) }

    /// What one model did.
    public struct Use: Sendable {
        public var model: String
        public var tokens: Tokens
        /// Nil when the price of the model is not known.
        public var dollars: Double?
    }

    public var uses: [Use] {
        models.map { Use(model: $0.key, tokens: $0.value, dollars: Prices.dollars($0.value, rate: $0.key)) }.sorted { $0.model < $1.model }
    }

    /// What was done on one day.
    public struct Work: Sendable {
        public var day: String
        public var tokens: Tokens
        public var cost: Cost
        public var seconds: Int
    }

    public var work: [Work] {
        let seconds = spans.byDay
        return Set(days.keys).union(seconds.keys).sorted().map { day in
            let models = days[day] ?? [:]
            return Work(day: day, tokens: models.values.reduce(Tokens(), +), cost: Prices.cost(models), seconds: seconds[day] ?? 0)
        }
    }

    /// Nil when nothing was done since. `date` is a midnight.
    func since(_ date: Date) -> AgentSession? {
        let start = Int(date.timeIntervalSince1970)
        var session = self
        session.days = days.filter { $0.key >= Day.name(start) }
        session.spans = spans.since(start)
        return session.spans.ranges.isEmpty ? nil : session
    }
}

/// Everything done on one branch, in the project and the folders attached to it: the front and the back of a feature
/// usually share its name.
public struct Feature: Identifiable, Hashable, Sendable {
    public var name: String
    /// Nil once removed.
    public var worktree: Worktree?
    public var sessions: [AgentSession]
    /// Of its branch: one per repository, when the front and the back each have theirs.
    public var requests: [ChangeRequest] = []

    public var id: String { name }
    public var tokens: Tokens { sessions.reduce(Tokens()) { $0 + $1.tokens } }
    public var cost: Cost { sessions.reduce(Cost()) { $0 + $1.cost } }
    public var seconds: Int { Self.seconds(of: [self]) }
    /// Agents working at the same time, even on different features, count once.
    public static func seconds(of features: [Feature]) -> Int { Spans.union(features.flatMap { $0.sessions.map(\.spans) }).seconds }
    public var lastWork: Date? { sessions.map(\.end).max() }
    public var isActive: Bool { sessions.contains(where: \.isActive) }
    public var isWorking: Bool { sessions.contains { $0.live?.isWorking ?? false } }
    public func isWaiting(now: Date = Date()) -> Bool { !isWorking && sessions.contains { $0.live?.isWaiting(now: now) ?? false } }

    /// What was done on it since a midnight.
    public func since(_ date: Date) -> Feature {
        var feature = self
        feature.sessions = sessions.compactMap { $0.since(date) }
        return feature
    }
}

public struct History: Sendable {
    var transcripts: [Transcript] = []

    public init() {}
    init(transcripts: [Transcript]) { self.transcripts = transcripts }

    /// Features of `project`, the ones worked on last first. Worktrees no agent worked in are there too.
    /// - Parameters:
    ///   - others: checkouts of the other projects, which may lie inside this one's folders.
    ///   - requests: the ones of its repositories.
    public func features(
        of project: Project, worktrees: [Worktree], annexes: [Annex], known: [String: String], others: [String],
        live: [LiveSession], requests: [ChangeRequest]
    ) -> [Feature] {
        let map = CheckoutMap(project: project, worktrees: worktrees, annexes: annexes, known: known, others: others)
        var work: [(checkout: CheckoutMap.Checkout, slice: Transcript.Slice, transcript: Transcript)] = []
        var places: [String: CheckoutMap.Checkout?] = [:]
        for transcript in transcripts {
            for slice in transcript.slices {
                let place = places[slice.folder] ?? map.checkout(of: slice.folder)
                places[slice.folder] = .some(place)
                if let place { work.append((place, slice, transcript)) }
            }
        }

        // A session opened on `develop` keeps saying so after it moved to a new worktree: there, the base branch stands
        // for the feature the worktree was made for.
        var branches: [String: [String: Int]] = [:]
        for (checkout, slice, _) in work where !checkout.isMain {
            if let branch = Self.feature(slice.branch) { branches[checkout.path, default: [:]][branch, default: 0] += slice.days.values.flatMap(\.values).reduce(1) { $0 + $1.total } }
        }
        func name(_ checkout: CheckoutMap.Checkout, _ branch: String?) -> String {
            if checkout.isMain { return branch.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 } ?? map.mainBranch }
            return Self.feature(branch) ?? checkout.branch.flatMap(Self.feature)
                ?? branches[checkout.path]?.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
                ?? (checkout.path as NSString).lastPathComponent
        }

        var lastWork: [String: (feature: String, end: Int)] = [:]
        var sessions: [String: [String: AgentSession]] = [:]
        for (checkout, slice, transcript) in work {
            let feature = name(checkout, slice.branch)
            let id = transcript.session
            if slice.spans.end > lastWork[id]?.end ?? 0 { lastWork[id] = (feature, slice.spans.end) }
            var session = sessions[feature]?[id]
                ?? AgentSession(id: id, agent: transcript.agent)
            session.title = session.title ?? transcript.title
            session.days.merge(slice.days) { $0.merging($1, uniquingKeysWith: +) }
            session.spans = Spans.union([session.spans, slice.spans])
            sessions[feature, default: [:]][id] = session
        }
        for live in live {
            if let feature = lastWork[live.id]?.feature { sessions[feature]?[live.id]?.live = live }
        }

        var features = sessions.mapValues { sessions in
            sessions.values.sorted { $0.isActive != $1.isActive ? $0.isActive : ($0.spans.end, $0.id) > ($1.spans.end, $1.id) }
        }.reduce(into: [String: Feature]()) { $0[$1.key] = Feature(name: $1.key, sessions: $1.value) }
        for worktree in worktrees {
            var name = name(CheckoutMap.Checkout(path: worktree.path, isMain: worktree.isMain, branch: worktree.branch), worktree.branch)
            // Detached from a branch that is checked out elsewhere.
            if features[name]?.worktree != nil { name = worktree.path }
            features[name, default: Feature(name: name, sessions: [])].worktree = worktree
        }
        let repositories = Dictionary(grouping: Set(requests), by: \.repository)
        for name in features.keys {
            features[name]?.requests = repositories.sorted { $0.key < $1.key }.compactMap { ChangeRequest.current(of: name, among: $0.value) }
        }
        func date(_ feature: Feature) -> Date { feature.lastWork ?? feature.worktree?.lastActivity ?? .distantPast }
        return features.values.sorted { (date($0), $0.name) > (date($1), $1.name) }
    }

    /// Nil when `branch` is one that features are merged into.
    private static func feature(_ branch: String?) -> String? {
        branch.flatMap { $0.isEmpty || $0 == "HEAD" || $0.hasPrefix("HEAD ") || Git.bases.contains($0) ? nil : $0 }
    }
}

/// Tells which checkout of a project a folder is in, the ones that no longer exist included.
private struct CheckoutMap {
    struct Checkout {
        var path: String
        var isMain: Bool
        /// Where it is now, for a worktree that still exists.
        var branch: String?
    }

    private let root: String
    private let worktrees: [String: Worktree]
    /// Deepest first.
    private let places: [String]
    private let others: Set<String>
    let mainBranch: String

    init(project: Project, worktrees: [Worktree], annexes: [Annex], known: [String: String], others: [String]) {
        root = project.root
        self.worktrees = Dictionary(worktrees.map { ($0.path, $0) }) { first, _ in first }
        self.others = Set(others)
        let own = worktrees.map(\.path) + annexes.map(\.path) + known.filter { $0.value == project.root }.keys
        places = Set(own + others).sorted { $0.count > $1.count }
        mainBranch = worktrees.first(where: \.isMain).map(\.branch).flatMap { $0.isEmpty ? nil : $0 } ?? "main"
    }

    func checkout(of folder: String) -> Checkout? {
        guard let place = places.first(where: { Paths.contains($0, folder) }), !others.contains(place) else { return nil }
        if let worktree = worktrees[place], !worktree.isMain { return Checkout(path: place, isMain: false, branch: worktree.branch) }
        let inside = folder.dropFirst(place.count).split(separator: "/").map(String.init)
        let files = FileManager.default
        var path = place
        if inside.count > 2, inside[0] == ".claude", inside[1] == "worktrees" {
            path += "/" + inside[..<3].joined(separator: "/")
        } else if place != root, files.fileExists(atPath: place), !files.fileExists(atPath: place + "/.git"), let first = inside.first {
            // A plain folder of repositories.
            path += "/" + first
            if inside.count > 3, inside[1] == ".claude", inside[2] == "worktrees" { path += "/" + inside[1...3].joined(separator: "/") }
        }
        if path == root { return Checkout(path: path, isMain: true) }
        // In a worktree `.git` is a file, and a folder that is gone was one.
        var isFolder: ObjCBool = false
        let hasGit = files.fileExists(atPath: path + "/.git", isDirectory: &isFolder)
        return Checkout(path: path, isMain: hasGit ? isFolder.boolValue : files.fileExists(atPath: path))
    }
}
