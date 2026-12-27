import XCTest
@testable import VigieCore

final class CreatorTests: XCTestCase {
    private var folder = ""
    private var app: String { folder + "/app" }

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("vigie-\(UUID().uuidString)")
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

    private func assertRefused(_ branch: String, from base: String? = nil, _ reason: String, line: UInt = #line) async {
        do {
            _ = try await Creator.create(branch, from: base, in: app)
            XCTFail("created", line: line)
        } catch { XCTAssertTrue(error.localizedDescription.contains(reason), error.localizedDescription, line: line) }
    }

    func testNewBranchStartsFromTheFreshestBaseAndTracksNothing() async throws {
        addRemote()
        let worktree = try await Creator.create("feat/cart", in: app)
        XCTAssertEqual(worktree, Worktree(path: folder + "/app-worktrees/cart", branch: "feat/cart", isMain: false))
        XCTAssertEqual(TestGit.run(["rev-parse", "HEAD"], in: worktree.path), TestGit.run(["rev-parse", "origin/develop"], in: app))
        XCTAssertNotEqual(Git.run(["rev-parse", "@{upstream}"], in: worktree.path).status, 0)
    }

    /// Local commits not pushed yet are part of what the user works on.
    func testLocalBaseWinsOnceItHasCommitsOfItsOwn() async throws {
        addRemote()
        TestGit.commit("mine", in: app)
        XCTAssertEqual(Creator.branches(of: app).base, "develop")
        let worktree = try await Creator.create("feat", in: app)
        XCTAssertEqual(TestGit.run(["rev-parse", "HEAD"], in: worktree.path), TestGit.run(["rev-parse", "develop"], in: app))
    }

    func testExistingBranches() async throws {
        addRemote()
        TestGit.run(["branch", "old"], in: app)
        let list = Creator.branches(of: app)
        XCTAssertEqual(Set(list.free.map { "\($0.remote ?? "-") \($0.name)" }), ["- old", "origin feat/remote"])
        XCTAssertEqual(Set(list.local), ["develop", "old"])

        let old = try await Creator.create("old", in: app)
        XCTAssertEqual(old.branch, "old")
        let remote = try await Creator.create("feat/remote", in: app)
        XCTAssertEqual(TestGit.run(["rev-parse", "--abbrev-ref", "@{upstream}"], in: remote.path), "origin/feat/remote")
        XCTAssertEqual(Creator.branches(of: app).free, [])
        await assertRefused("old", "déjà dans")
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

        try FileManager.default.createDirectory(atPath: app + "-worktrees/x", withIntermediateDirectories: true)
        XCTAssertEqual(folder(), app + "-worktrees/feat-x")
    }

    /// Git exits with the hook's status, once the worktree is there.
    func testFailingHookDoesNotHideTheWorktree() async throws {
        let hook = app + "/.git/hooks/post-checkout"
        try FileManager.default.createDirectory(atPath: app + "/.git/hooks", withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        let worktree = try await Creator.create("feat", in: app)
        XCTAssertEqual(worktree.branch, "feat")
    }

    func testSharedFilesAreLinked() async throws {
        try "A=1".write(toFile: app + "/.env", atomically: true, encoding: .utf8)
        let worktree = try await Creator.create("feat", in: app)
        try Launcher.link(Project(name: "app", path: app, command: "x", links: [".env"]), into: worktree)
        XCTAssertEqual(try String(contentsOfFile: worktree.path + "/.env", encoding: .utf8), "A=1")
    }
}
