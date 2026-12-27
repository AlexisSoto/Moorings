import Foundation

/// A conversation with an agent running now.
public struct LiveSession: Identifiable, Hashable, Sendable {
    /// What keeps an agent from going on without its user.
    public enum Need: String, Encodable, Sendable { case permission, answer }

    public var id: String
    public var cwd: String
    /// Name of the tool, as in `AgentSession.agent`.
    public var agent = "Claude"
    public var pid: Int32 = 0
    public var title: String?
    /// In a tab of VS Code, rather than in a terminal.
    public var isInEditorTab = false
    /// False once it has given the hand back to its user.
    public var isWorking = true
    /// Set when it stopped in the middle of its work. Nil once it has finished.
    public var need: Need?
    /// Start of that state.
    public var since: Date?
    /// Last message of its user.
    public var promptedAt: Date?

    public static func all(in snapshot: ProcessSnapshot) -> [LiveSession] {
        distinct(claude(in: snapshot) + CodexSessions.all(in: snapshot))
    }

    /// Sorted. Of a conversation resumed in two places, the one that moved last.
    static func distinct(_ sessions: [LiveSession]) -> [LiveSession] {
        Dictionary(grouping: sessions, by: \.id).values
            .compactMap { $0.max { ($0.since ?? .distantPast, $0.pid) < ($1.since ?? .distantPast, $1.pid) } }
            .sorted { $0.id < $1.id }
    }

    private static func claude(in snapshot: ProcessSnapshot) -> [LiveSession] {
        let folder = NSHomeDirectory() + "/.claude/sessions"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap { name in
            guard name.hasSuffix(".json"), let pid = Int32(name.dropLast(5)), let proc = snapshot.procs[pid], Detector.isAgent(proc),
                  // The one asked for the quota.
                  proc.ppid != getpid(),
                  let data = FileManager.default.contents(atPath: folder + "/" + name),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return LiveSession(json, pid: pid)
        }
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
        let status = json["status"] as? String
        isWorking = status.map { $0 == "busy" } ?? true
        if status == "waiting" {
            need = ["permission prompt", "sandbox request"].contains(json["waitingFor"] as? String) ? .permission : .answer
        }
        (since, promptedAt) = (date("statusUpdatedAt"), date("promptedAt"))
    }

    /// Waits for its user since not too long: tabs left open for days are no longer news.
    public func isWaiting(now: Date = Date()) -> Bool {
        !isWorking && since.map { now.timeIntervalSince($0) < 12 * 3600 } ?? false
    }

    /// How long its last turn took.
    public var turn: TimeInterval? {
        guard !isWorking, need == nil, let since, let promptedAt, since > promptedAt else { return nil }
        return since.timeIntervalSince(promptedAt)
    }

    /// The ones that gave the hand back between two readings. Quick answers are left out: their user has not looked away.
    public static func finished(from old: [LiveSession], to new: [LiveSession]) -> [LiveSession] {
        let working = Set(old.filter(\.isWorking).map(\.id))
        return new.filter { working.contains($0.id) && ($0.turn ?? 0) >= 30 }
    }

    /// The ones stopped for ten seconds, between two readings: a user in front of them has answered by then.
    public static func asking(_ sessions: [LiveSession], after last: Date, now: Date) -> [LiveSession] {
        sessions.filter { session in
            guard session.need != nil, let since = session.since else { return false }
            let due = since.addingTimeInterval(10)
            return due > last && due <= now
        }
    }
}
