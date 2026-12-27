import XCTest
@testable import MooringsCore

final class CreatorTests: XCTestCase {
    private var folder = ""
    private var app: String { folder + "/app" }
    private var project: Project { Project(name: "app", path: app, command: "x", links: [".env"]) }

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("moorings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent("app"), withIntermediateDirectories: true)
        folder = Paths.real(temporary.path)
        TestGit.run(["init", "-q", "-b", "develop"], in: app)
        try "/.env\n/trees/\n".write(toFile: app + "/.gitignore", atomically: true, encoding: .utf8)
        TestGit.commit("init", in: app)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    /// `app` gets a remote, whose `develop` is one commit ahead and which alone has `feat/remote`.
    private func addRemote() {
        TestGit.run(["clone", "-q", app, folder + "/other"], in: folder)
        TestGit.run(["remote", "add", "origin", folder + "/other"], in: app)
        TestGit.commit("ahead", in: folder + "/other")
        TestGit.run(["branch", "feat/remote"], in: folder + "/other")
        TestGit.run(["fetch", "-q", "origin"], in: app)
    }

    private func create(_ branch: String) async throws -> Worktree {
        let (worktree, problem) = try await Creator.create(branch, of: project)
        XCTAssertNil(problem)
        return worktree
    }

    private func assertRefused(_ branch: String, from base: String? = nil, _ reason: String, line: UInt = #line) async {
        do {
            _ = try await Creator.create(branch, from: base, of: project)
            XCTFail("created", line: line)
        } catch { XCTAssertTrue(error.localizedDescription.contains(reason), error.localizedDescription, line: line) }
    }

    func testNewBranchStartsFromTheFreshestBaseAndTracksNothing() async throws {
        addRemote()
        let worktree = try await create("feat/cart")
        XCTAssertEqual(worktree, Worktree(path: folder + "/app-worktrees/cart", branch: "feat/cart", isMain: false))
        XCTAssertEqual(TestGit.run(["rev-parse", "HEAD"], in: worktree.path), TestGit.run(["rev-parse", "origin/develop"], in: app))
        XCTAssertNotEqual(Git.run(["rev-parse", "@{upstream}"], in: worktree.path).status, 0)
    }

    /// Local commits not pushed yet are part of what the user works on.
    func testLocalBaseWinsOnceItHasCommitsOfItsOwn() async throws {
        addRemote()
        TestGit.commit("mine", in: app)
        XCTAssertEqual(Creator.branches(of: app).base, "develop")
        let worktree = try await create("feat")
        XCTAssertEqual(TestGit.run(["rev-parse", "HEAD"], in: worktree.path), TestGit.run(["rev-parse", "develop"], in: app))
    }

    func testExistingBranches() async throws {
        addRemote()
        TestGit.run(["branch", "old"], in: app)
        let list = Creator.branches(of: app)
        XCTAssertEqual(Set(list.free.map { "\($0.remote ?? "-") \($0.name)" }), ["- old", "origin feat/remote"])
        XCTAssertEqual(Set(list.local), ["develop", "old"])

        let old = try await create("old")
        XCTAssertEqual(old.branch, "old")
        let remote = try await create("feat/remote")
        XCTAssertEqual(TestGit.run(["rev-parse", "--abbrev-ref", "@{upstream}"], in: remote.path), "origin/feat/remote")
        XCTAssertEqual(Creator.branches(of: app).free, [])
        await assertRefused("old", "déjà dans")
    }

    func testRemoteNameIsNotPartOfTheBranch() async throws {
        addRemote()
        let worktree = try await create("origin/feat/remote")
        XCTAssertEqual(worktree.branch, "feat/remote")
        await assertRefused("origin/develop", "déjà dans")
    }

    /// A clone made for a feature has no local copy of the branch it will be merged into.
    func testBaseOnlyOnTheRemote() {
        addRemote()
        TestGit.run(["switch", "-q", "-c", "feat/a"], in: app)
        TestGit.run(["branch", "-D", "develop"], in: app)
        XCTAssertEqual(Creator.branches(of: app).base, "origin/develop")
    }

    func testBranchOfADeletedFolderIsNotOffered() async throws {
        let worktree = try await create("feat")
        try FileManager.default.removeItem(atPath: worktree.path)
        XCTAssertEqual(Creator.branches(of: app).free, [])
        await assertRefused("feat", "git worktree prune")
    }

    func testProjectInASubfolder() async throws {
        try FileManager.default.createDirectory(atPath: app + "/web", withIntermediateDirectories: true)
        let created = try await Creator.create("feat", of: Project(name: "web", path: app + "/web", command: "x"))
        XCTAssertEqual(created.worktree.path, app + "-worktrees/feat")
    }

    func testRefusals() async {
        for name in ["", "-b", "--force", "a..b", "a b", "@{-1}", "a.lock"] { await assertRefused(name, "nom de branche") }
        await assertRefused("feat", from: "nowhere", "n'existe pas")
        await assertRefused("feat", from: "--all", "n'existe pas")
        TestGit.run(["branch", "old"], in: app)
        await assertRefused("old", from: "develop", "existe déjà")
        XCTAssertEqual(Git.worktrees(of: app).count, 1)
        XCTAssertEqual(Creator.name(from: "  my new  cart "), "my-new-cart")
    }

    func testFolderFollowsTheOtherWorktrees() throws {
        func folder(_ paths: String..., branch: String = "feat/x") -> String {
            Creator.folder(for: branch, main: app, worktrees: paths.map { Worktree(path: $0, branch: "", isMain: false) })
        }
        XCTAssertEqual(folder(), app + "-worktrees/x")
        XCTAssertEqual(folder(self.folder + "/wt/a", self.folder + "/wt/b", self.folder + "/c"), self.folder + "/wt/x")
        // One folder per worktree, elsewhere, as Codex does.
        XCTAssertEqual(folder("/elsewhere/1a2b/app"), app + "-worktrees/x")
        // In the checkout: only where git ignores it.
        XCTAssertEqual(folder(app + "/trees/a"), app + "/trees/x")
        XCTAssertEqual(folder(app + "/src/a"), app + "-worktrees/x")
        XCTAssertEqual(folder(branch: "main"), app + "-worktrees/app-main")

        try FileManager.default.createDirectory(atPath: app + "-worktrees/x", withIntermediateDirectories: true)
        XCTAssertEqual(folder(), app + "-worktrees/feat-x")
    }

    /// Where an agent works from makes worktrees of its own.
    func testFolderIsNotInsideAnotherWorktree() async throws {
        let feat = try await create("feat")
        TestGit.run(["worktree", "add", "-q", "-b", "sub", feat.path + "/sub/a"], in: app)
        TestGit.run(["worktree", "add", "-q", "-b", "sub2", feat.path + "/sub/b"], in: app)
        let next = try await create("next")
        XCTAssertEqual(next.path, app + "-worktrees/next")
    }

    /// Git exits with the hook's status, once the worktree is there.
    func testFailingHookDoesNotHideTheWorktree() async throws {
        let hook = app + "/.git/hooks/post-checkout"
        try FileManager.default.createDirectory(atPath: app + "/.git/hooks", withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        let created = try await Creator.create("feat", of: project)
        XCTAssertEqual(created.worktree.branch, "feat")
        XCTAssertNotNil(created.problem)
    }

    func testSharedFilesAreLinked() async throws {
        try "A=1".write(toFile: app + "/.env", atomically: true, encoding: .utf8)
        let worktree = try await create("feat")
        XCTAssertEqual(try String(contentsOfFile: worktree.path + "/.env", encoding: .utf8), "A=1")
    }
}
