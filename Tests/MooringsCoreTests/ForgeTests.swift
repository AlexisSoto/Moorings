import XCTest
@testable import MooringsCore

final class ForgeTests: XCTestCase {
    private func remote(_ address: String) -> Remote? {
        Remote(address) { ["github-work": "github.com", "gl": "altssh.gitlab.com"][$0] ?? $0 }
    }

    func testRemotesInEveryForm() {
        XCTAssertEqual(remote("https://github.com/owner/name.git\n")?.name, "github.com/owner/name")
        XCTAssertEqual(remote("https://user@gitlab.com/group/sub/name.git")?.name, "gitlab.com/group/sub/name")
        XCTAssertEqual(remote("git@github-work:owner/name.git")?.name, "github.com/owner/name")
        XCTAssertEqual(remote("ssh://git@gl:443/group/name.git")?.name, "gitlab.com/group/name")
        XCTAssertEqual(remote("git@gitlab.company.com:group/name")?.kind, .gitlab)
        for other in ["/Users/me/copy.git", "../copy", "file:///Users/me/copy.git", "git@bitbucket.org:a/b.git", ""] {
            XCTAssertNil(remote(other), other)
        }
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testPullRequests() throws {
        let data = try json("""
        {"repository":{"pullRequests":{"nodes":[
        {"number":12,"title":"T","url":"https://u","state":"OPEN","isDraft":false,"isCrossRepository":false,"headRefName":"feat/x","baseRefName":"main","headRefOid":"abc","updatedAt":"2026-12-27T10:00:00Z","mergedAt":null,"reviewDecision":"APPROVED","mergeable":"CONFLICTING","commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"FAILURE"}}}]}},
        {"number":11,"title":"D","url":"file:///Applications/Mail.app","state":"OPEN","isDraft":true,"isCrossRepository":false,"headRefName":"feat/y","baseRefName":"main","headRefOid":"abc","updatedAt":"2026-12-27T10:00:00Z","commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}},
        {"number":10,"title":"F","url":"u","state":"OPEN","isCrossRepository":true,"headRefName":"feat/x"}]}}}
        """)
        let found = try Forge.github(data, try XCTUnwrap(remote("https://github.com/o/n")))
        XCTAssertEqual(found.map(\.label), ["PR #12", "PR #11"], "a fork's branch is not ours")
        XCTAssertEqual(found.map(\.state), [.open, .draft])
        XCTAssertEqual(found.map(\.url), ["https://u", ""], "a click only opens the web")
        XCTAssertEqual(found.map(\.checks), [.failed, nil])
        XCTAssertTrue(found[0].isApproved && found[0].hasConflicts)
        XCTAssertThrowsError(try Forge.github(["repository": NSNull()], try XCTUnwrap(remote("https://github.com/o/n"))))
    }

    func testMergeRequests() throws {
        let data = try json("""
        {"project":{"mergeRequests":{"nodes":[
        {"iid":"206","title":"T","webUrl":"u","state":"merged","draft":false,"sourceBranch":"feat/x","targetBranch":"develop","sourceProjectId":1,"targetProjectId":1,"diffHeadSha":"abc","updatedAt":"2026-12-27T10:00:00Z","mergedAt":"2026-12-27T09:00:00Z","approved":true,"approvedBy":{"nodes":[]},"conflicts":false,"headPipeline":{"status":"RUNNING"}},
        {"iid":"205","state":"opened","sourceBranch":"feat/x","targetBranch":"develop","sourceProjectId":2,"targetProjectId":1}]}}}
        """)
        let found = try Forge.gitlab(data, try XCTUnwrap(remote("https://gitlab.com/g/n")))
        XCTAssertEqual(found.map(\.label), ["MR !206"])
        XCTAssertEqual(found.first?.state, .merged)
        XCTAssertEqual(found.first?.checks, .running)
        XCTAssertEqual(found.first?.isApproved, false, "nobody had to approve, and nobody did")
        XCTAssertNotNil(found.first?.mergedAt)
    }

    private func request(_ label: String, _ state: ChangeRequest.State, _ branch: String, base: String = "develop", at time: Double = 0) -> ChangeRequest {
        ChangeRequest(
            label: label, repository: "g/n", title: "", url: label, state: state, branch: branch, base: base, head: "",
            isApproved: false, hasConflicts: false, updatedAt: Date(timeIntervalSince1970: time))
    }

    func testTheOpenRequestSpeaksForTheBranch() {
        let all = [
            request("1", .open, "feat/x", at: 1), request("2", .closed, "feat/x", at: 9),
            request("3", .closed, "feat/y", at: 1), request("4", .merged, "feat/y", at: 2),
            request("5", .merged, "release", base: "main"), request("6", .merged, "feat/z", base: "release")
        ]
        func current(_ branch: String) -> String? { ChangeRequest.current(of: branch, among: all)?.label }
        XCTAssertEqual(current("feat/x"), "1")
        XCTAssertEqual(current("feat/y"), "4")
        XCTAssertNil(current("release"), "a base is merged over and over")
    }

    func testTheAccountOfLastTimeIsAskedFirstAndAlone() throws {
        let refused = Forge.Failure(message: "non", isRefused: true)
        var asked: [String?] = []
        func ask(_ remembered: String?, _ logins: [String]?, accepts: String?) throws -> String? {
            asked = []
            return try Forge.firstAccepted(remembered, among: {
                try XCTUnwrap(logins, "no need to list the accounts")
            }) { login in
                asked.append(login)
                if login != accepts { throw refused }
            }.1
        }
        XCTAssertEqual(try ask("work", nil, accepts: "work"), "work")
        XCTAssertEqual(try ask("work", ["home", "work", "new"], accepts: "new"), "new")
        XCTAssertEqual(asked, ["work", "home", "new"], "each once")
        XCTAssertNil(try ask(nil, [], accepts: nil), "the token of a variable")
        XCTAssertEqual(asked, [nil])
        XCTAssertThrowsError(try ask("work", ["work"], accepts: "none")) { XCTAssertEqual(($0 as? Forge.Failure)?.message, "non") }
        XCTAssertThrowsError(try ask("work", ["work", "home"], accepts: "none")) {
            XCTAssertEqual(($0 as? Forge.Failure)?.message, "aucun compte gh n'y a accès")
        }
        // A network that is down says nothing about the account.
        XCTAssertThrowsError(try Forge.firstAccepted("work", among: { XCTFail("not refused"); return [] }) { _ in
            throw Forge.Failure(message: "réseau")
        })
    }

    func testAMissingToolSaysSoAndAHangingOneIsStopped() {
        XCTAssertNil(Tool.run("/nowhere/tool", [], [:]))
        let start = Date()
        XCTAssertNil(Tool.run("/bin/sleep", ["30"], [:], timeout: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        // An alias of its own: a git that never ends.
        let hung = Git.run(["-c", "alias.hang=!exec sleep 30", "hang"], in: NSTemporaryDirectory(), timeout: 0.3)
        XCTAssertEqual(hung.status, -1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        // More than a pipe holds, on both sides.
        let result = Tool.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\\\0' a >&2; head -c 300000 /dev/zero | tr '\\\\0' b; exit 3"], [:])
        XCTAssertEqual(result?.status, 3)
        XCTAssertEqual(result?.output.count, 300_000)
        XCTAssertEqual(result?.errors.count, 300_000)
    }
}
