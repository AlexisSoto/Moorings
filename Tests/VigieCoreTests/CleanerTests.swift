import XCTest
@testable import VigieCore

/// Nothing may be lost: each case is a way `git worktree remove` or a hasty cleaner would lose something.
final class CleanerTests: XCTestCase {
    private var folder = ""
    private var app: String { folder + "/app" }
    private var feat: String { folder + "/feat" }

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("vigie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent("app"), withIntermediateDirectories: true)
        folder = Paths.real(temporary.path)
        git(["init", "-q", "-b", "develop"], app)
        try write("/.env\n/notes/\nnode_modules\n", app + "/.gitignore")
        try write("A=1", app + "/.env")
        commit("init", app)
        git(["worktree", "add", "-q", feat, "-b", "feat"], app)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func git(_ args: [String], _ path: String) {
        let identity = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        let result = Git.run(identity + args, in: path, withErrors: true)
        XCTAssertEqual(result.status, 0, "\(args) \(result.output)")
    }

    private func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func commit(_ message: String, _ path: String) {
        git(["add", "-A"], path)
        git(["commit", "-qm", message], path)
    }

    private func worktree() throws -> Worktree {
        Git.details(try XCTUnwrap(Git.worktrees(of: app).first { $0.path == feat }))
    }

    private func inspect(_ procs: [Proc] = []) throws -> Cleanup {
        Cleaner.inspect(try worktree(), main: app, snapshot: ProcessSnapshot(procs), live: [])
    }

    private func assertKept(_ reason: String, line: UInt = #line) throws {
        let cleanup = try inspect()
        XCTAssertTrue(cleanup.blockers.contains { $0.contains(reason) }, "\(cleanup.blockers)", line: line)
        XCTAssertThrowsError(try Cleaner.remove(worktree(), main: app), line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feat), line: line)
    }

    /// A squash leaves no trace in the history: only the request knows.
    func testRequestTellsWhetherTheBranchIsDone() throws {
        try write("x", feat + "/x.txt")
        commit("x", feat)
        let head = Git.run(["rev-parse", "HEAD"], in: feat).output.trimmingCharacters(in: .newlines)
        func outcome(_ state: ChangeRequest.State) throws -> Worktree.Outcome? {
            let request = ChangeRequest(
                label: "MR !1", repository: "g/n", title: "", url: "https://u", state: state, branch: "feat", base: "develop", head: head,
                isApproved: false, hasConflicts: false)
            let worktree = Git.details(try worktree(), requests: [request])
            XCTAssertEqual(worktree.request, request)
            XCTAssertTrue(Cleaner.prompt([Cleanup(worktree: worktree, blockers: [], localCommits: 0)], of: Project(name: "app", path: app, command: "x")).contains("https://u"))
            return worktree.outcome
        }
        XCTAssertEqual(try outcome(.merged), .merged(into: "develop"))
        XCTAssertNil(try outcome(.open))
        XCTAssertNil(try outcome(.closed))
        try write("y", feat + "/y.txt")
        commit("y", feat)
        XCTAssertNil(try outcome(.merged), "a commit was added after the merge")
    }

    func testMergedWorktreeIsReadyAndItsBranchIsKept() throws {
        XCTAssertNil(try worktree().outcome, "just created: nothing is done yet")
        try write("x", feat + "/x.txt")
        commit("x", feat)
        XCTAssertNil(try worktree().outcome)
        XCTAssertFalse(try inspect().isReady)
        git(["merge", "-q", "feat"], app)
        XCTAssertEqual(try worktree().outcome, .merged(into: "develop"))
        // What a dev server and Vigie leave: not worth keeping.
        try write("x", feat + "/node_modules/a/index.js")
        try FileManager.default.createSymbolicLink(atPath: feat + "/.env", withDestinationPath: app + "/.env")
        let cleanup = try inspect()
        XCTAssertTrue(cleanup.isReady, "\(cleanup.blockers)")
        try Cleaner.remove(worktree(), main: app)
        XCTAssertFalse(FileManager.default.fileExists(atPath: feat))
        XCTAssertTrue(FileManager.default.fileExists(atPath: app + "/.env"))
        XCTAssertEqual(Git.run(["rev-parse", "--verify", "-q", "refs/heads/feat"], in: app).status, 0)
    }

    func testDeletedRemoteBranchMeansDone() throws {
        git(["clone", "-q", "--bare", app, folder + "/remote.git"], folder)
        git(["remote", "add", "origin", folder + "/remote.git"], app)
        try write("x", feat + "/x.txt")
        commit("x", feat)
        git(["push", "-q", "-u", "origin", "feat"], feat)
        XCTAssertNil(try worktree().outcome)
        git(["push", "-q", "origin", "--delete", "feat"], app)
        XCTAssertEqual(try worktree().outcome, .remoteDeleted)
        XCTAssertEqual(try inspect().localCommits, 2)
    }

    func testUncommittedWorkIsKeptEvenWhenGitIsToldNotToShowIt() throws {
        git(["config", "status.showUntrackedFiles", "no"], app)
        try write("x", feat + "/idea.md")
        try assertKept("idea.md")
    }

    func testIgnoredFilesThatExistNowhereElseAreKept() throws {
        try write("A=1", feat + "/.env")
        XCTAssertTrue(try inspect().isSafe, "same as the main checkout's")
        try write("A=2", feat + "/.env")
        try assertKept(".env")
        try write("A=1", feat + "/.env")
        try write("x", feat + "/notes/plan.md")
        try assertKept("notes")
    }

    func testHiddenChangesAreKept() throws {
        git(["update-index", "--skip-worktree", ".gitignore"], feat)
        try assertKept(".gitignore")
    }

    func testCommitsOutsideOfAnyBranchAreKept() throws {
        git(["checkout", "-q", "--detach"], feat)
        try write("x", feat + "/x.txt")
        commit("x", feat)
        try assertKept("aucune branche")
    }

    func testLockedOrUnreadableWorktreeIsKept() throws {
        git(["worktree", "lock", feat], app)
        try assertKept("Verrouillé")
        let gone = Worktree(path: folder + "/nowhere", branch: "x", isMain: false)
        XCTAssertFalse(Cleaner.inspect(gone, main: app, snapshot: ProcessSnapshot([]), live: []).isSafe)
        let main = try XCTUnwrap(Git.worktrees(of: app).first)
        XCTAssertFalse(Cleaner.inspect(main, main: app, snapshot: ProcessSnapshot([]), live: []).isSafe)
    }

    func testAgentOrServerInsideKeepsIt() throws {
        func proc(_ path: String, ports: [Int] = []) -> Proc {
            Proc(pid: 9, ppid: 1, start: Date(), path: path, cwd: feat + "/src", args: [], env: [:], ports: ports)
        }
        XCTAssertEqual(try inspect([proc("/x/claude")]).blockers, ["Un agent y travaille"])
        XCTAssertEqual(try inspect([proc("/bin/node", ports: [3000])]).blockers, ["Un serveur y tourne"])
        XCTAssertEqual(try inspect([proc("/bin/zsh")]).blockers, [])
    }

    func testPromptCarriesTheFactsAndTheRules() throws {
        try write("x", feat + "/idea.md")
        let text = Cleaner.prompt([try inspect()], of: Project(name: "toy", path: app, command: "x"))
        for part in [feat, "idea.md", "git worktree remove", "--force", "pas fusionnée"] { XCTAssertTrue(text.contains(part), part) }
    }

    func testAnnexesAreAttachedReposAndDeletedWorktrees() throws {
        let other = folder + "/back"
        try write("x", other + "/a.txt")
        git(["init", "-q", "-b", "develop"], other)
        commit("init", other)
        git(["worktree", "add", "-q", folder + "/back-feat", "-b", "feat"], other)
        var config = Config(projects: [Project(name: "toy", path: app, command: "x"), Project(name: "b", path: "/b", command: "x")])
        config.attach(folder + "/back-feat", to: "/b")
        config.attach(folder + "/back-feat", to: app)
        XCTAssertEqual(config.projects.map(\.folders), [[other], nil])
        let annexes = Annex.all(
            of: config.projects[0], worktrees: Git.worktrees(of: app),
            known: [folder + "/gone": app, feat: app, "/elsewhere": "/b"])
        XCTAssertEqual(annexes, [
            Annex(path: other, isDeleted: false), Annex(path: folder + "/back-feat", isDeleted: false),
            Annex(path: folder + "/gone", isDeleted: true)
        ])
    }
}
