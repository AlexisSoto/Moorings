import XCTest
@testable import MooringsCore

final class ActivityTests: XCTestCase {
    private var home = URL(fileURLWithPath: "/")
    private let app = "/p/app"

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("moorings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func message(_ id: String, _ time: String, _ folder: String, _ branch: String, output: Int = 10) -> String {
        #"{"type":"assistant","timestamp":"2026-12-27T\#(time).000Z","cwd":"\#(folder)","gitBranch":"\#(branch)","message":{"id":"\#(id)","model":"m","usage":{"input_tokens":1,"output_tokens":\#(output),"cache_creation_input_tokens":100,"cache_read_input_tokens":5000}}}"# + "\n"
    }

    private func append(_ text: String, _ path: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = (try? Data(contentsOf: file)) ?? Data()
        try (old + Data(text.utf8)).write(to: file)
    }

    private func index() -> ActivityIndex { ActivityIndex(home: home, file: home.appendingPathComponent("activity.json")) }

    private func features(
        _ history: History, worktrees: [Worktree] = [], folders: [Annex] = [], known: [String: String] = [:],
        others: [String] = [], live: [String] = []
    ) -> [Feature] {
        history.features(
            of: Project(name: "app", path: app, command: "x"),
            worktrees: [Worktree(path: app, branch: "develop", isMain: true)] + worktrees, annexes: folders, known: known,
            others: others, live: live.map { LiveSession(id: $0, cwd: app) }, requests: [])
    }

    func testMessagesCountOnceAcrossReadingsAndOutliveTheirFile() async throws {
        let path = ".claude/projects/-p-app/s1.jsonl"
        try append(message("a", "10:00:00", app, "feat/x") + message("a", "10:00:05", app, "feat/x"), path)
        // Still being written.
        let next = message("b", "10:05:00", app, "feat/x")
        try append(String(next.prefix(40)), path)
        let index = index()
        var found = features(await index.history()).first { $0.name == "feat/x" }
        XCTAssertEqual(found?.tokens, Tokens(input: 1, output: 10, cacheWrite: 100, cacheRead: 5000))

        try append(String(next.dropFirst(40)) + message("a", "10:05:10", app, "feat/x")
            + #"{"type":"ai-title","aiTitle":"Titre"}"# + "\n", path)
        try append(message("c", "10:06:00", app, "feat/x"), ".claude/projects/-p-app/s1/subagents/agent-1.jsonl")
        _ = await index.history()
        try FileManager.default.removeItem(at: home.appendingPathComponent(".claude"))
        // Another run of the app.
        found = features(await self.index().history()).first { $0.name == "feat/x" }
        XCTAssertEqual(found?.tokens.total, 333)
        XCTAssertEqual(found?.sessions.map(\.id), ["s1"])
        XCTAssertEqual(found?.sessions.first?.title, "Titre")
        XCTAssertEqual(found?.seconds, 310, "the subagent's only message lasted no time")
    }

    func testTimeLeavesOutPausesAndCountsParallelAgentsOnce() {
        var (a, b) = (Spans(), Spans())
        for date in [0, 300, 5000, 5100] { a.add(date) }
        for date in [200, 500] { b.add(date) }
        XCTAssertEqual(a.seconds, 400)
        XCTAssertEqual(Spans.union([a, b]).seconds, 600)
    }

    func testWorkGoesToItsFeatureWhereverItWasDone() async throws {
        let (feat, gone, back) = (app + "/.claude/worktrees/x", "/p/app-y", "/p/back")
        try append(
            message("1", "10:00:00", app, "develop") + message("2", "10:01:00", feat + "/src", "feat/x")
                // Says `develop` though it works in the worktree.
                + message("3", "10:02:00", feat, "develop"), ".claude/projects/a/s1.jsonl")
        try append(message("4", "11:00:00", back + "/api-x/src", "feat/x"), ".claude/projects/b/s2.jsonl")
        try append(message("5", "09:00:00", gone, "feat/y"), ".claude/projects/c/s3.jsonl")
        try append(message("6", "09:00:00", "/p/app/nested", "feat/z") + message("7", "09:00:00", "/q", "feat/q"), ".claude/projects/d/s4.jsonl")
        let found = features(
            await index().history(), worktrees: [Worktree(path: feat, branch: "feat/x", isMain: false)],
            folders: [Annex(path: back, isDeleted: false)], known: [gone: app], others: ["/p/app/nested"], live: ["s1", "s4"])
        // `/p/back` does not exist here: it is one checkout. The nested project is another one's.
        XCTAssertEqual(found.map(\.name), ["feat/x", "develop", "feat/y"])
        XCTAssertEqual(found.map { Set($0.sessions.map(\.id)) }, [["s1", "s2"], ["s1"], ["s3"]])
        XCTAssertEqual(found.map(\.isActive), [true, false, false])
        XCTAssertEqual(found.map { $0.worktree?.path }, [feat, app, nil])
    }

    func testCodexCountsAreCumulative() async throws {
        func count(_ time: String, _ input: Int, _ cached: Int, _ output: Int) -> String {
            #"{"timestamp":"2026-12-27T\#(time)Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)}}}}"# + "\n"
        }
        try append(
            #"{"timestamp":"2026-12-27T10:00:00Z","type":"session_meta","payload":{"id":"c","cwd":"/p/app","git":{"branch":"feat/x"}}}"# + "\n"
                + count("10:00:10", 100, 40, 5) + count("10:00:10", 100, 40, 5) + count("10:01:10", 300, 200, 15),
            ".codex/sessions/2026/12/27/rollout-c.jsonl")
        let found = features(await index().history()).first { $0.name == "feat/x" }
        XCTAssertEqual(found?.tokens, Tokens(input: 100, output: 15, cacheRead: 200))
        XCTAssertEqual(found?.sessions.first?.agent, "Codex")
        XCTAssertEqual(found?.seconds, 60)
    }

    func testCostIsKeptByDayAndModel() async throws {
        func line(_ id: String, _ time: String, _ model: String) -> String {
            #"{"type":"assistant","timestamp":"\#(time)","cwd":"/p/app","gitBranch":"feat/x","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":1000000,"output_tokens":0,"cache_creation_input_tokens":1000000,"cache_creation":{"ephemeral_1h_input_tokens":1000000,"ephemeral_5m_input_tokens":0}}}}"# + "\n"
        }
        // Noon in UTC two days apart: two days in any time zone.
        try append(
            line("a", "2026-12-20T12:00:00Z", "claude-opus-5-6") + line("b", "2026-12-22T12:00:00Z", "claude-sonnet-5-6")
                + line("c", "2026-12-22T12:05:00Z", "claude-opus-5-6"), ".claude/projects/a/s1.jsonl")
        let found = features(await index().history()).first { $0.name == "feat/x" }
        let feature = try XCTUnwrap(found)
        XCTAssertEqual(feature.cost, Cost(dollars: 12 + 6 + 12))
        XCTAssertEqual(feature.sessions.first?.work.map(\.cost.dollars), [12, 18])
        XCTAssertEqual(feature.sessions.first?.work.map(\.seconds), [0, 300])
        XCTAssertEqual(feature.sessions.first?.uses.map(\.model), ["claude-opus-5-6", "claude-sonnet-5-6"])

        let last = try XCTUnwrap(Transcript.date("2026-12-22T12:00:00Z"))
        let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: Double(last)))
        XCTAssertEqual(feature.since(midnight).cost.dollars, 18)
        XCTAssertEqual(feature.since(midnight).seconds, 300)
        XCTAssertTrue(feature.since(midnight.addingTimeInterval(5 * 86_400)).sessions.isEmpty)
    }

    func testCodexCostDependsOnTheModelAndTheLengthOfEachMessage() async throws {
        func count(_ time: String, _ total: Int, _ last: Int) -> String {
            #"{"timestamp":"2026-12-27T\#(time)Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":0},"last_token_usage":{"input_tokens":\#(last)}}}}"# + "\n"
        }
        try append(
            #"{"timestamp":"2026-12-27T10:00:00Z","type":"session_meta","payload":{"id":"c","cwd":"/p/app","git":{"branch":"feat/x"}}}"# + "\n"
                + #"{"timestamp":"2026-12-27T10:00:01Z","type":"turn_context","payload":{"cwd":"/p/app","model":"gpt-6.2-sol"}}"# + "\n"
                + count("10:00:10", 200_000, 200_000) + count("10:01:10", 500_000, 300_000), ".codex/sessions/2026/12/27/rollout-c.jsonl")
        let feature = features(await index().history()).first { $0.name == "feat/x" }
        XCTAssertEqual(feature?.cost.dollars ?? 0, 0.2 * 2 + 0.3 * 4, accuracy: 1e-9)
        XCTAssertEqual(feature?.cost.isPartial, false)
    }

    func testTimeIsSplitAtMidnight() {
        let midnight = Int(Day.start(last: 1, now: Date(timeIntervalSince1970: 1_798_330_621)).timeIntervalSince1970)
        var spans = Spans()
        spans.add(midnight - 100)
        spans.add(midnight + 50)
        XCTAssertEqual(spans.byDay, [Day.name(midnight - 1): 100, Day.name(midnight): 50])
    }

    func testDates() {
        XCTAssertEqual(Transcript.date("2026-12-27T00:17:01.123Z"), 1_798_330_621)
        XCTAssertNil(Transcript.date("hier"))
    }

    /// `MOORINGS_BENCH=1`: reads the real transcripts of this Mac.
    func testRealHistory() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MOORINGS_BENCH"] != nil)
        let index = ActivityIndex(home: URL(fileURLWithPath: NSHomeDirectory()), file: home.appendingPathComponent("activity.json"))
        for _ in 0..<2 {
            let start = Date()
            let history = await index.history()
            print("bench", history.transcripts.count, Date().timeIntervalSince(start))
        }
        print("bench bytes", try Data(contentsOf: home.appendingPathComponent("activity.json")).count)
    }
}
