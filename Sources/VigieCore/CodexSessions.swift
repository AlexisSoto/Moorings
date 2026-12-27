import Foundation

/// Codex conversations open now. Codex lists them nowhere: a process holds open the lock, or the transcript, of each of
/// its threads, and the end of a transcript tells whether a turn is under way.
enum CodexSessions {
    static func all(in snapshot: ProcessSnapshot, home: String = NSHomeDirectory() + "/.codex") -> [LiveSession] {
        let found = snapshot.procs.values
            // The one asked for the quota.
            .filter { $0.name.hasPrefix("codex") && $0.ppid != getpid() }
            .flatMap { proc in threads(in: ProcessSnapshot.openFiles(of: proc.pid)).map { (thread: $0, proc: proc) } }
        guard !found.isEmpty else { return [] }
        let titles = titles(FileManager.default.contents(atPath: home + "/session_index.jsonl") ?? Data())
        var seen: Set<String> = []
        return found.compactMap { thread, proc in
            guard seen.insert(thread).inserted, let path = transcript(of: thread, in: home + "/sessions"),
                  var session = session(at: path, startedAt: proc.start) else { return nil }
            (session.pid, session.title) = (proc.pid, titles[thread])
            return session
        }
    }

    /// Thread ids among the files a process has open.
    static func threads(in files: [String]) -> Set<String> {
        Set(files.compactMap { file in
            let name = (file as NSString).lastPathComponent
            let isLock = file.contains("/thread-writer-locks/") && name.hasSuffix(".lock")
            guard isLock || (name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")) else { return nil }
            let id = String((name as NSString).deletingPathExtension.suffix(36))
            return UUID(uuidString: id) == nil ? nil : id
        })
    }

    /// `2026/12/27/rollout-2026-12-27T02-27-00-<id>.jsonl`. The id starts with its date, which saves looking everywhere.
    static func transcript(of thread: String, in folder: String) -> String? {
        guard let milliseconds = UInt64(thread.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { return nil }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        // The folder is named in local time, and the Mac may have changed time zone since.
        for shift in [0, -1, 1] {
            let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date.addingTimeInterval(Double(shift) * 86400))
            let path = folder + String(format: "/%04d/%02d/%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            if let name = names.first(where: { $0.hasSuffix("-\(thread).jsonl") }) { return path + "/" + name }
        }
        return nil
    }

    /// Nil for the threads Codex opens by itself: subagents, reviews.
    static func session(at path: String, startedAt start: Date) -> LiveSession? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        let tail: UInt64 = 256 * 1024
        guard let head = try? file.read(upToCount: Int(tail)), let size = try? file.seekToEnd() else { return nil }
        guard let first = head.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
              let meta = (try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any])?["payload"] as? [String: Any],
              let cwd = meta["cwd"] as? String, meta["parent_thread_id"] as? String == nil, !(meta["source"] is [String: Any])
        else { return nil }

        // Its id in the index of past sessions.
        var session = LiveSession(id: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, cwd: cwd)
        session.agent = "Codex"
        var end = head
        if size > tail {
            try? file.seek(toOffset: size - tail)
            end = (try? file.readToEnd()) ?? Data()
        }
        guard let (kind, date, payload) = lastTurn(in: end) else {
            // No turn yet, or one so long that its start is out of reach.
            session.isWorking = size > tail
            return session
        }
        func seconds(_ key: String) -> Date? { (payload[key] as? Double).map(Date.init(timeIntervalSince1970:)) }
        // A turn cut short with the process that ran it has no end.
        session.isWorking = kind == "task_started" && date >= start
        session.since = seconds("completed_at") ?? date
        // An interrupted turn is no news: its user did it.
        if kind != "turn_aborted" { session.promptedAt = seconds("started_at") ?? (kind == "task_started" ? date : nil) }
        return session
    }

    private static let turnKinds = ["task_started", "task_complete", "turn_aborted"]

    /// The last line that starts or ends a turn.
    private static func lastTurn(in data: Data) -> (kind: String, date: Date, payload: [String: Any])? {
        let marks = turnKinds.map { Data("\"\($0)\"".utf8) }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            // Lines can be long: their start is enough to leave most of them out.
            let start = line.prefix(200)
            guard marks.contains(where: { start.range(of: $0) != nil }),
                  let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any], let kind = payload["type"] as? String,
                  turnKinds.contains(kind),
                  let date = Transcript.date(json["timestamp"]) else { continue }
            return (kind, Date(timeIntervalSince1970: Double(date)), payload)
        }
        return nil
    }

    /// The last name given to each thread.
    static func titles(_ index: Data) -> [String: String] {
        index.split(separator: UInt8(ascii: "\n")).reduce(into: [:]) { titles, line in
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = json["id"] as? String, let name = json["thread_name"] as? String, !name.isEmpty else { return }
            titles[id] = name
        }
    }
}
