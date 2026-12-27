import XCTest
@testable import MooringsCore

final class LiveSessionTests: XCTestCase {
    private func session(_ id: String, _ status: String?, prompted: Double = 1000, since: Double = 1100, waitingFor: String? = nil) throws -> LiveSession {
        var json: [String: Any] = ["sessionId": id, "cwd": "/p", "name": "Titre", "promptedAt": prompted * 1000, "statusUpdatedAt": since * 1000]
        json["status"] = status
        json["waitingFor"] = waitingFor
        return try XCTUnwrap(LiveSession(json, pid: 7))
    }

    func testAgentIsReportedOnceWhenItGivesTheHandBack() throws {
        let (busy, idle) = (try session("a", "busy"), try session("a", "idle"))
        XCTAssertEqual(LiveSession.finished(from: [busy], to: [idle]).map(\.id), ["a"])
        XCTAssertEqual(idle.turn, 100)
        XCTAssertEqual(LiveSession.finished(from: [idle], to: [idle]), [])
        XCTAssertEqual(LiveSession.finished(from: [], to: [idle]), [], "it was waiting before Moorings started")
        XCTAssertEqual(LiveSession.finished(from: [busy], to: []), [], "closed by its user")
    }

    func testAgentWaitsForHalfADay() throws {
        let idle = try session("a", "idle", since: 1100)
        XCTAssertTrue(idle.isWaiting(now: Date(timeIntervalSince1970: 1100 + 11 * 3600)))
        XCTAssertFalse(idle.isWaiting(now: Date(timeIntervalSince1970: 1100 + 13 * 3600)))
        XCTAssertFalse(try session("a", "busy").isWaiting(now: Date(timeIntervalSince1970: 1200)))
    }

    func testQuickAnswersAndSilentVersionsAreNotReported() throws {
        XCTAssertEqual(LiveSession.finished(from: [try session("a", "busy")], to: [try session("a", "idle", since: 1010)]), [])
        XCTAssertTrue(try session("a", nil).isWorking)
    }

    func testNeedIsToldFromAFinishedTurn() throws {
        XCTAssertNil(try session("a", "idle").need)
        XCTAssertNil(try session("a", "busy").need)
        XCTAssertEqual(try session("a", "waiting", waitingFor: "permission prompt").need, .permission)
        XCTAssertEqual(try session("a", "waiting", waitingFor: "sandbox request").need, .permission)
        XCTAssertEqual(try session("a", "waiting", waitingFor: "input needed").need, .answer)
        XCTAssertEqual(try session("a", "waiting", waitingFor: "something new").need, .answer)
        XCTAssertEqual(LiveSession.finished(from: [try session("a", "busy")], to: [try session("a", "waiting")]), [])
    }

    func testNeedIsReportedOnceAfterTenSeconds() throws {
        let sessions = [try session("a", "waiting", since: 1100), try session("b", "idle", since: 1100)]
        func asking(_ last: Double, _ now: Double) -> [String] {
            LiveSession.asking(sessions, after: Date(timeIntervalSince1970: last), now: Date(timeIntervalSince1970: now)).map(\.id)
        }
        XCTAssertEqual(asking(1102, 1109), [])
        XCTAssertEqual(asking(1109, 1111), ["a"])
        XCTAssertEqual(asking(1111, 1113), [])
        XCTAssertEqual(asking(1200, 1208), [], "it was waiting before Moorings started")
    }
}
