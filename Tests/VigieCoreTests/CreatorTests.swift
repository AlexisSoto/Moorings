import XCTest
@testable import VigieCore

final class CreatorTests: XCTestCase {
    private var folder = ""
    private var app: String { folder + "/app" }

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("vigie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent("app"), withIntermediateDirectories: true)
        folder = Paths.real(temporary.path)
        git(["init", "-q", "-b", "develop"], app)
        try "/.env\n/trees/\n".write(toFile: app + "/.gitignore", atomically: true, encoding: .utf8)
        commit("init", app)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    @discardableResult
    private func git(_ args: [String], _ path: String) -> String {
        let identity = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        let result = Git.run(identity + args, in: path, withErrors: true)
        XCTAssertEqual(result.status, 0, "\(args) \(result.output)")
        return result.output.trimmingCharacters(in: .newlines)
    }

    private func commit(_ message: String, _ path: String) {
        git(["add", "-A"], path)
        git(["commit", "-qm", message, "--allow-empty"], path)
    }

    /// `app` gets a remote, whose `develop` is one commit ahead and which alone has `feat/remote`.
    private func addRemote() {
        git(["clone", "-q", app, folder + "/other"], folder)
        git(["remote", "add", "origin", folder + "/other"], app)
        commit("ahead", folder + "/other")
        git(["branch", "feat/remote"], folder + "/other")
        git(["fetch", "-q", "origin"], app)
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
        XCTAssertEqual(git(["rev-parse", "HEAD"], worktree.path), git(["rev-parse", "origin/develop"], app))
        XCTAssertNotEqual(Git.run(["rev-parse", "@{upstream}"], in: worktree.path).status, 0)
    }

    /// Local commits not pushed yet are part of what the user works on.
    func testLocalBaseWinsOnceItHasCommitsOfItsOwn() async throws {
        addRemote()
        commit("mine", app)
        XCTAssertEqual(Creator.branches(of: app).base, "develop")
        let worktree = try await Creator.create("feat", in: app)
        XCTAssertEqual(git(["rev-parse", "HEAD"], worktree.path), git(["rev-parse", "develop"], app))
    }

    func testExistingBranches() async throws {
        addRemote()
        git(["branch", "old"], app)
        let list = Creator.branches(of: app)
        XCTAssertEqual(Set(list.free.map { "\($0.remote ?? "-") \($0.name)" }), ["- old", "origin feat/remote"])
        XCTAssertEqual(Set(list.local), ["develop", "old"])

        let old = try await Creator.create("old", in: app)
        XCTAssertEqual(old.branch, "old")
        let remote = try await Creator.create("feat/remote", in: app)
        XCTAssertEqual(git(["rev-parse", "--abbrev-ref", "@{upstream}"], remote.path), "origin/feat/remote")
        XCTAssertEqual(Creator.branches(of: app).free, [])
        await assertRefused("old", "déjà dans")
    }

    func testRefusals() async {
        for name in ["", "-b", "--force", "a..b", "a b", "@{-1}", "a.lock"] { await assertRefused(name, "nom de branche") }
        await assertRefused("feat", from: "nowhere", "n'existe pas")
        await assertRefused("feat", from: "--all", "n'existe pas")
        git(["branch", "old"], app)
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
