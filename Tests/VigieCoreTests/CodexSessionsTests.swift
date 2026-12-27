import XCTest
@testable import VigieCore

final class CodexSessionsTests: XCTestCase {
    private let thread = "01a2b51b-adf0-7e23-81f1-ef69f3cb73bd"
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "codex-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func line(_ type: String, _ time: String, _ extra: String = "") -> String {
        #"{"timestamp":"2026-12-27T\#(time).000Z","type":"event_msg","payload":{"type":"\#(type)"\#(extra)}}"#
    }

    private func session(_ lines: [String], meta: String = #""source":"vscode""#, started: Date = .distantPast) throws -> LiveSession? {
        let path = root + "/rollout-2026-12-27T02-27-00-\(thread).jsonl"
        let first = #"{"timestamp":"2026-12-27T01:27:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"/p/app",\#(meta)}}"#
        try ([first] + lines).joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        return CodexSessions.session(at: path, startedAt: started)
    }

    func testThreadsAreFoundAmongOpenFiles() {
        XCTAssertEqual(CodexSessions.threads(in: [
            "/h/.codex/thread-writer-locks/\(thread).lock", "/h/.codex/thread-writer-locks/.coordination.lock",
            "/h/.codex/sessions/2026/12/27/rollout-2026-12-27T02-27-00-\(thread).jsonl", "/h/.codex/logs.sqlite", "/p/app/yarn.lock"
        ]), [thread])
    }

    func testTranscriptIsFoundFromTheDateInItsId() throws {
        let date = Date(timeIntervalSince1970: Double(try XCTUnwrap(UInt64("01a2b51badf0", radix: 16))) / 1000)
        for shift in [-86400.0, 0, 86400] {
            let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date + shift)
            let folder = root + String(format: "/\(Int(shift))/%04d/%02d/%02d", try XCTUnwrap(day.year), try XCTUnwrap(day.month), try XCTUnwrap(day.day))
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let path = folder + "/rollout-x-\(thread).jsonl"
            FileManager.default.createFile(atPath: path, contents: nil)
            XCTAssertEqual(CodexSessions.transcript(of: thread, in: root + "/\(Int(shift))"), path)
        }
        XCTAssertNil(CodexSessions.transcript(of: thread, in: root + "/nowhere"))
    }

    func testLastTurnTellsTheState() throws {
        let begin = line("task_started", "01:30:00")
        let working = try XCTUnwrap(session([begin]))
        XCTAssertEqual([working.agent, working.cwd, working.id], ["Codex", "/p/app", "rollout-2026-12-27T02-27-00-" + thread])
        XCTAssertTrue(working.isWorking)

        let done = try XCTUnwrap(session([begin, line("task_complete", "01:32:00", #","started_at":1000,"completed_at":1120"#), line("token_count", "01:32:01")]))
        XCTAssertFalse(done.isWorking)
        XCTAssertEqual(done.turn, 120)
        XCTAssertEqual(LiveSession.finished(from: [working], to: [done]).count, 1)

        let stopped = try XCTUnwrap(session([begin, line("turn_aborted", "01:32:00")]))
        XCTAssertFalse(stopped.isWorking)
        XCTAssertEqual(LiveSession.finished(from: [working], to: [stopped]), [], "its user stopped it")
        XCTAssertFalse(try XCTUnwrap(session([])).isWorking, "nothing asked yet")
        XCTAssertFalse(try XCTUnwrap(session([begin], started: Date())).isWorking, "cut short with an earlier process")
    }

    func testLongTurnIsStillWork() throws {
        let filler = #"{"type":"response_item","payload":{"text":"\#(String(repeating: "x", count: 1000)) \"task_complete\""}}"#
        let long = Array(repeating: filler, count: 600)
        XCTAssertTrue(try XCTUnwrap(session([line("task_started", "01:30:00")] + long)).isWorking)
        XCTAssertFalse(try XCTUnwrap(session(long + [line("task_complete", "01:32:00")])).isWorking)
    }

    func testThreadsOfCodexItselfAreLeftOut() throws {
        XCTAssertNil(try session([], meta: #""source":{"subagent":{"other":"guardian"}}"#))
        XCTAssertNil(try session([], meta: #""source":"vscode","parent_thread_id":"x""#))
    }

    func testLastTitleWins() {
        let index = Data("{\"id\":\"a\",\"thread_name\":\"Un\"}\nnope\n{\"id\":\"a\",\"thread_name\":\"Deux\"}\n".utf8)
        XCTAssertEqual(CodexSessions.titles(index), ["a": "Deux"])
    }

    func testOpenFilesOfThisProcess() throws {
        let path = root + "/open.txt"
        FileManager.default.createFile(atPath: path, contents: nil)
        let file = try XCTUnwrap(FileHandle(forReadingAtPath: path))
        defer { try? file.close() }
        XCTAssertTrue(ProcessSnapshot.openFiles(of: getpid()).contains { $0.hasSuffix("/open.txt") })
    }
}
