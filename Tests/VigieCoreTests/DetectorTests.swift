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

    func testOnlyAppOfAnAgentServerIsWhatItRuns() {
        let targets = ["web", "docs"].map { Target(name: $0, command: "", ports: []) }
        let env = ["CLAUDECODE": "1", "CLAUDE_PID": "5"]
        let claude = proc(5, 2, "/x/native-binary/claude", main, start: 1)
        let web = proc(9, 1, "/bin/node", main + "/apps/web", env: env, ports: [5173])
        XCTAssertEqual(servers([claude, web]).first?.target(among: targets)?.name, "web")
        let whole = proc(8, 1, "/bin/node", main, env: env)
        let both = [("web", 5173), ("docs", 5174)].enumerated().map { index, app in
            proc(Int32(20 + index), 8, "/bin/node", main + "/apps/" + app.0, env: env, ports: [app.1])
        }
        let found = servers([claude, whole] + both)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found.first?.target(among: targets))
    }

    func testWholeProjectRunsOnItsOwnPortsAndAnAppAnywhere() throws {
        let targets = ["web", "docs"].map { Target(name: $0, command: "", ports: []) }
        var project = Project(name: "app", path: main, command: "", port: 3000)
        let whole = try XCTUnwrap(servers([proc(9, 1, "/bin/node", main, ports: [3000])]).first)
        let side = try XCTUnwrap(servers([proc(9, 1, "/bin/node", main, ports: [9229])]).first)
        XCTAssertTrue(whole.runs(nil, of: project, among: targets))
        XCTAssertFalse(side.runs(nil, of: project, among: targets), "tests or a preview, on another port")
        project.port = nil
        XCTAssertTrue(side.runs(nil, of: project, among: targets), "no port is expected")
        // One app alone is not the project.
        let web = try XCTUnwrap(servers([proc(9, 1, "/bin/node", main + "/apps/web", ports: [5173])]).first)
        XCTAssertTrue(web.runs(targets[0], of: project, among: targets))
        XCTAssertFalse(web.runs(targets[1], of: project, among: targets))
        XCTAssertFalse(web.runs(nil, of: project, among: targets))
    }

    func testCustomAddressIsTheMainServers() {
        var project = Project(name: "app", path: main, command: "", port: 3000, url: "https://app.test:{port}/admin")
        XCTAssertEqual(project.url(port: 3000)?.absoluteString, "https://app.test:3000/admin")
        XCTAssertEqual(project.url(port: 3001)?.absoluteString, "http://localhost:3001")
        project.port = nil
        XCTAssertEqual(project.url(port: 3001)?.absoluteString, "https://app.test:3001/admin")
    }

    func testObstacleIsTheServerOfAnotherActiveAgent() throws {
        let project = Project(name: "app", path: main, command: "", port: 3000)
        let found = servers([
            proc(5, 2, "/x/native-binary/claude", main, start: 1),
            proc(9, 1, "/bin/node", main, env: ["CLAUDECODE": "1", "CLAUDE_PID": "5"], ports: [3000]),
            proc(10, 1, "/bin/node", agentTree, ports: [3001])
        ])
        let agent = try XCTUnwrap(found.first { $0.root.pid == 9 })
        XCTAssertEqual(Launcher.obstacle(to: nil, of: project, among: found)?.id, agent.id)
        XCTAssertNil(Launcher.obstacle(to: nil, of: project, among: found, restarting: agent))
        XCTAssertNil(Launcher.obstacle(to: nil, of: project, among: found.filter { $0.id != agent.id }))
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

    func testDockerListensForTheCommandThatRunsIt() {
        let engine = proc(3, 1, "/Applications/Docker.app/Contents/MacOS/com.docker.backend", "/", ports: [5432, 6379])
        let env = [ProcessSnapshot.marker: main, ProcessSnapshot.targetMarker: "db", ProcessSnapshot.portMarker: "5432"]
        let compose = [proc(9, 1, "/Applications/Docker.app/Contents/Resources/bin/docker", main, env: env)]
        XCTAssertEqual(servers(compose).map(\.isUp), [false])
        XCTAssertEqual(servers(compose + [engine]).map(\.ports), [[5432]])
        // The port is another server's: this one is still waiting for it.
        XCTAssertEqual(servers(compose + [proc(20, 1, "/bin/postgres", agentTree, ports: [5432])]).map(\.isUp).filter { !$0 }.count, 1)
    }

    func testCommandsFollowTheProjectTheyWereLaunchedWith() throws {
        func launched(_ pid: Int32, _ worktree: String, _ target: String?, ports: [Int] = []) -> Proc {
            var env = [ProcessSnapshot.marker: worktree]
            env[ProcessSnapshot.targetMarker] = target
            if target == "worker" || target == "mails" { env[ProcessSnapshot.workerMarker] = "1" }
            return proc(pid, 1, "/bin/node", worktree, env: env, ports: ports)
        }
        var project = Project(name: "app", path: main, command: "npm run dev", port: 5173)
        project.commands = [
            .init(name: "worker", command: "", together: true), .init(name: "mails", command: ""),
            .init(name: "db", command: "", port: 5432, together: true)
        ]
        let found = servers([
            launched(10, main, nil, ports: [5173]), launched(11, main, "worker"), launched(12, main, "mails"),
            launched(13, main, "db", ports: [5432]), launched(14, agentTree, "worker")
        ])
        XCTAssertEqual(found.filter(\.isUp).count, 5)
        func pids(_ servers: [DevServer]) -> Set<Int32> { Set(servers.map(\.root.pid)) }
        // Switching takes along what was launched with the project, there only, and nothing else.
        XCTAssertEqual(pids(Launcher.replaced(by: nil, of: project, among: found)), [10, 11, 13])
        let worker = try XCTUnwrap(found.first { $0.root.pid == 11 })
        XCTAssertEqual(pids(Launcher.withCompanions([worker], of: project, among: found)), [11])
        XCTAssertFalse(worker.runs(nil, of: project, among: []))
        // A worker runs in each worktree, what holds a port once.
        XCTAssertEqual(Launcher.missing(of: project, in: main, among: []).map(\.name), ["worker", "db"])
        XCTAssertEqual(Launcher.missing(of: project, in: "/p/other", among: found).map(\.name), ["worker"])
        // The project, still starting, is not in the way of its own command.
        let starting = servers([launched(20, main, nil)])
        XCTAssertFalse(starting[0].isUp)
        XCTAssertEqual(Launcher.replaced(by: project.companions[1], of: project, among: starting), [])
        XCTAssertEqual(pids(Launcher.replaced(by: nil, of: project, among: starting)), [20])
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
        XCTAssertEqual(list.map(\.branch), ["develop", "HEAD"])
        XCTAssertEqual(list.map(\.branchLabel), ["develop", "HEAD détachée"])
    }

    func testArgumentParsingKeepsOnlyTrackedVariables() {
        var bytes: [UInt8] = [2, 0, 0, 0]
        bytes += Array("/bin/node\0\0\0node\0a.js\0SECRET=x\0CLAUDECODE=1\0".utf8)
        let (args, env) = ProcessSnapshot.parseArguments(bytes[...])
        XCTAssertEqual(args, ["node", "a.js"])
        XCTAssertEqual(env, ["CLAUDECODE": "1"])
    }
}
