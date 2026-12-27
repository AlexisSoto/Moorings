import XCTest
@testable import VigieCore

final class DetectorTests: XCTestCase {
    private let main = "/p/app"
    private let agentTree = "/p/app/.claude/worktrees/feat"

    private func servers(_ procs: [Proc]) -> [DevServer] {
        Detector.servers(in: ProcessSnapshot(procs), worktrees: [main, agentTree], scanRoots: ["/p"])
    }

    private func proc(
        _ pid: Int32, _ ppid: Int32, _ path: String, _ cwd: String, env: [String: String] = [:], ports: [Int] = [],
        args: [String] = [], start: Double = 100
    ) -> Proc {
        Proc(pid: pid, ppid: ppid, start: Date(timeIntervalSince1970: start), path: path, cwd: cwd,
             args: args, env: env, ports: ports)
    }

    func testNestedWorktreeWinsOverMainCheckout() {
        let found = servers([proc(10, 1, "/bin/node", agentTree + "/apps/web", ports: [3000])])
        XCTAssertEqual(found.map(\.worktree), [agentTree])
    }

    func testRootIsNpmAndNeverTheAgentOrItsShell() {
        let env = ["CLAUDECODE": "1", "CLAUDE_PID": "5"]
        let found = servers([
            proc(5, 2, "/x/native-binary/claude", main, ports: [60000], start: 1),
            proc(6, 5, "/bin/zsh", main),
            proc(7, 6, "/bin/node", main, env: env),
            proc(8, 7, "/bin/sh", main, env: env),
            proc(9, 8, "/bin/node", main, env: env, ports: [5173])
        ])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.root.pid, 7)
        XCTAssertEqual(found.first?.origin, .agent(active: true))
        XCTAssertEqual(found.first?.needsConfirmation, true)
    }

    func testRecycledAgentPidIsNotAnActiveSession() {
        let found = servers([
            proc(5, 2, "/x/native-binary/claude", main, start: 500),
            proc(9, 1, "/bin/node", main, env: ["CLAUDECODE": "1", "CLAUDE_PID": "5"], ports: [5173], start: 100)
        ])
        XCTAssertEqual(found.first?.origin, .agent(active: false))
    }

    func testOnlyServersNobodyWorksNextToAreOrphans() {
        let env = ["CLAUDECODE": "1", "CLAUDE_PID": "5"]
        let left = proc(9, 1, "/bin/node", agentTree, env: env, ports: [5173])
        XCTAssertEqual(servers([left]).map(\.isOrphan), [true])
        XCTAssertEqual(servers([left, proc(6, 2, "/x/native-binary/claude", main)]).map(\.isOrphan), [true])
        XCTAssertEqual(servers([left, proc(6, 2, "/x/native-binary/claude", agentTree)]).map(\.isOrphan), [false])
        XCTAssertEqual(servers([proc(9, 1, "/bin/node", main, env: ["CLAUDECODE": "1"], ports: [5173])]).map(\.isOrphan), [false])
        XCTAssertEqual(servers([proc(9, 1, "/bin/node", main, ports: [5173])]).map(\.isOrphan), [false])
        let other = proc(9, 1, "/bin/node", "/p/other/web", env: env, ports: [5173])
        XCTAssertEqual(servers([other]).map(\.isOrphan), [true])
        XCTAssertEqual(servers([other, proc(6, 2, "/x/native-binary/claude", "/p/other")]).map(\.isOrphan), [false])
    }

    func testMcpServerSpawnedByAgentIsIgnored() {
        XCTAssertTrue(servers([
            proc(5, 2, "/home/.local/share/claude/versions/2.1.0", main),
            proc(6, 5, "/bin/node", main),
            proc(7, 6, "/bin/node", main, ports: [9000])
        ]).isEmpty)
    }

    func testStartingServerNeedsTheMarkerOfItsOwnWorktree() {
        let marker = [ProcessSnapshot.marker: agentTree]
        XCTAssertEqual(servers([proc(9, 1, "/bin/node", agentTree, env: marker)]).first?.ports, [])
        XCTAssertTrue(servers([proc(9, 1, "/bin/java", "/home/.gradle", env: marker)]).isEmpty)
        XCTAssertTrue(servers([proc(9, 1, "/bin/node", agentTree)]).isEmpty)
    }

    func testMonorepoServersAreGrouped() {
        let found = servers([
            proc(6, 1, "/bin/node", main), proc(7, 6, "/bin/sh", main), proc(8, 7, "/bin/turbo", main),
            proc(9, 8, "/bin/node", main + "/apps/a", ports: [3001]),
            proc(10, 8, "/bin/node", main + "/apps/b", ports: [3000])
        ])
        XCTAssertEqual(found.map(\.ports), [[3000, 3001]])
    }

    func testUnknownProjectIsReportedAndEditorIsNot() {
        let found = servers([
            proc(9, 1, "/bin/node", "/p/other", ports: [4000]),
            proc(10, 1, "/Applications/Code.app/Contents/MacOS/Code", "/p/other", ports: [4001]),
            proc(11, 1, "/bin/node", "/elsewhere", ports: [4002]),
            proc(12, 1, "/sdk/platform-tools/adb", "/p/other", ports: [5037])
        ])
        XCTAssertEqual(found.map(\.ports), [[4000]])
        XCTAssertNil(found.first?.worktree)
    }

    func testWorktreeListParsing() {
        let list = Git.parseWorktrees("""
        worktree /p/app
        HEAD abc
        branch refs/heads/develop

        worktree /p/app/.claude/worktrees/x
        HEAD def
        detached

        """)
        XCTAssertEqual(list.map(\.name), ["main", "x"])
        XCTAssertEqual(list.map(\.branch), ["develop", "HEAD détachée"])
    }

    func testArgumentParsingKeepsOnlyTrackedVariables() {
        var bytes: [UInt8] = [2, 0, 0, 0]
        bytes += Array("/bin/node\0\0\0node\0a.js\0SECRET=x\0CLAUDECODE=1\0".utf8)
        let (args, env) = ProcessSnapshot.parseArguments(bytes[...])
        XCTAssertEqual(args, ["node", "a.js"])
        XCTAssertEqual(env, ["CLAUDECODE": "1"])
    }
}
