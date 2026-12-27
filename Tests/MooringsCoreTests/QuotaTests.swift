import XCTest
@testable import MooringsCore

final class QuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ used: Double, elapsed: Double, length: TimeInterval = 18000) -> Quota.Window {
        Quota.Window(used: used, resetsAt: now.addingTimeInterval(length * (1 - elapsed / 100)), length: length)
    }

    func testPaceIsComparedWithTheTimeGone() throws {
        let calm = window(46, elapsed: 65)
        XCTAssertEqual(try XCTUnwrap(calm.elapsed(now: now)), 65, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(calm.projection(now: now)), 70.8, accuracy: 0.1)
        XCTAssertEqual(calm.level(now: now), .calm)
        XCTAssertNil(calm.runsOut(now: now))

        // 60 % in half of the 5 h: the rest lasts 1 h 40.
        let fast = window(60, elapsed: 50)
        XCTAssertEqual(fast.level(now: now), .fast)
        XCTAssertEqual(try XCTUnwrap(fast.runsOut(now: now)).timeIntervalSince(now), 6000, accuracy: 1)
    }

    func testNothingIsConcludedTooEarly() {
        XCTAssertNil(window(8, elapsed: 2).projection(now: now))
        XCTAssertEqual(window(8, elapsed: 6).level(now: now), .calm)
        XCTAssertEqual(window(92, elapsed: 99).level(now: now), .critical)
        XCTAssertNil(window(100, elapsed: 50).runsOut(now: now), "it already has")
    }

    func testAPassedResetEmptiesTheWindow() {
        let quota = Quota(service: .claude, session: window(80, elapsed: 100), week: window(20, elapsed: 30, length: 604_800), readAt: now)
        let later = quota.current(now: now.addingTimeInterval(1))
        XCTAssertEqual(later.session, Quota.Window(used: 0, resetsAt: nil, length: 18000))
        XCTAssertEqual(later.week, quota.week)
        XCTAssertTrue(quota.hasReset(now: now))
        XCTAssertFalse(later.hasReset(now: now))
    }

    func testHeadlineIsTheSessionUnlessAnotherLimitIsCloser() {
        let claude = Quota(service: .claude, session: window(46, elapsed: 65), week: window(60, elapsed: 80), readAt: now)
        var chatGPT = Quota(service: .chatGPT, session: window(5, elapsed: 50), week: window(20, elapsed: 50), readAt: now)
        XCTAssertEqual(Quota.headline([claude], now: now), .init(used: 46, level: .calm))
        chatGPT.week = window(95, elapsed: 97)
        XCTAssertEqual(Quota.headline([chatGPT], now: now), .init(used: 95, level: .critical))
        XCTAssertNil(Quota.headline([], now: now))
    }

    func testAveragesTwoServices() {
        // Claude alone would run out, but ChatGPT has room for the rest.
        let claude = Quota(service: .claude, session: window(60, elapsed: 40), week: window(20, elapsed: 50), readAt: now)
        var chatGPT = Quota(service: .chatGPT, session: window(0, elapsed: 50), week: window(10, elapsed: 50), readAt: now)
        XCTAssertEqual(Quota.headline([claude], now: now), .init(used: 60, level: .fast))
        XCTAssertEqual(Quota.headline([claude, chatGPT], now: now), .init(used: 30, level: .calm))
        chatGPT.session = window(50, elapsed: 40)
        XCTAssertEqual(Quota.headline([claude, chatGPT], now: now), .init(used: 55, level: .fast))
        // Only one of them has a session.
        chatGPT.session = nil
        XCTAssertEqual(Quota.headline([claude, chatGPT], now: now)?.used, 60)
    }

    func testReadsWhatClaudeCodeWroteDown() throws {
        let json = """
        {"cachedUsageUtilization": {"fetchedAtMs": 1798332995820, "utilization": {
          "five_hour": {"utilization": 46, "resets_at": "2026-12-27T02:40:00+00:00"},
          "seven_day": {"utilization": 22, "resets_at": "2027-01-01T06:00:00+00:00"}, "seven_day_opus": null,
          "limits": [
            {"group": "session", "percent": 46, "resets_at": "2026-12-27T02:40:00+00:00", "scope": null},
            {"group": "weekly", "percent": 3, "resets_at": "2027-01-01T06:00:00+00:00", "scope": {"model": {"display_name": "Fable"}}}]}}}
        """
        let quota = try XCTUnwrap(Quota.claude(Data(json.utf8)))
        XCTAssertEqual(quota.session?.used, 46)
        XCTAssertEqual(quota.session?.resetsAt, Date(timeIntervalSince1970: 1_798_339_200))
        XCTAssertEqual(quota.week?.used, 22)
        XCTAssertEqual(quota.scoped.map(\.scope), ["Fable"])
        XCTAssertNil(Quota.claude(Data(#"{"cachedUsageUtilization": {"fetchedAtMs": 1, "utilization": {"five_hour": null}}}"#.utf8)), "no subscription")
        XCTAssertNil(Quota.claude(Data("{}".utf8)))
    }

    func testReadsTheAnswerOfCodex() throws {
        func answer(_ limits: [String: Any]) -> [String: Any] { ["id": 2, "result": ["rateLimits": limits]] }
        let start = now.timeIntervalSince1970
        let idle = try XCTUnwrap(Quota.codex(answer([
            "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": start + 18000],
            "secondary": ["usedPercent": 19, "windowDurationMins": 10080, "resetsAt": start + 500_000]]), readAt: now))
        XCTAssertEqual(idle.session, Quota.Window(used: 0, resetsAt: nil, length: 18000), "not started")
        XCTAssertEqual(idle.week?.resetsAt, now.addingTimeInterval(500_000))
        let weekly = try XCTUnwrap(Quota.codex(answer([
            "primary": ["usedPercent": 5, "windowDurationMins": 10080, "resetsAt": start + 500_000], "secondary": NSNull()]), readAt: now))
        XCTAssertNil(weekly.session)
        XCTAssertEqual(weekly.week?.used, 5)
        XCTAssertNil(Quota.codex(["id": 2, "error": ["message": "not signed in"]], readAt: now))
    }

    func testAsksOneRequestAfterTheOther() throws {
        // Answers with the number of the request, after some noise.
        let script = #"while read -r line; do n=$((n+1)); echo '{"method":"noise"}'; echo "{\"id\":$n,\"seen\":$n}"; done"#
        let answer = Tool.ask("/bin/sh", ["-c", script], [:], [["id": 1], ["id": 2]])
        XCTAssertEqual(answer?["seen"] as? Int, 2)
        XCTAssertNil(Tool.ask("/usr/bin/true", [], [:], [["id": 1]]), "ended without an answer")
        XCTAssertNil(Tool.ask("/bin/sleep", ["30"], [:], [["id": 1]], timeout: 0.3), "never answers")
    }
}
