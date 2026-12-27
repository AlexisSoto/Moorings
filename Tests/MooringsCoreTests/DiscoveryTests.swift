import XCTest
@testable import MooringsCore

final class DiscoveryTests: XCTestCase {
    private var folder = ""

    override func setUpWithError() throws { folder = try TestFolder.make() }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func write(_ path: String, _ text: String = "") throws {
        try TestFolder.write(folder + "/" + path, text)
    }

    private func repository(_ name: String) { XCTAssertEqual(Git.run(["init", "-q", folder + "/" + name], in: folder).status, 0) }

    func testMonorepoApps() throws {
        try write("mono/package.json", #"{"scripts":{"dev":"turbo dev"}}"#)
        try write("mono/pnpm-workspace.yaml")
        try write("mono/pnpm-lock.yaml")
        try write("mono/.gitignore", ".env*\nnode_modules\n")
        try write("mono/apps/play/package.json", #"{"name":"@x/play","scripts":{"dev":"vite"}}"#)
        try write("mono/apps/play/vite.config.ts", "server: { port: 5173, proxy: {} }, preview: { port: 9999 }")
        try write("mono/apps/play/.env.local")
        try write("mono/apps/api/package.json", #"{"name":"@x/api","scripts":{"dev":"nest start"}}"#)
        try write("mono/apps/api/src/main.ts", "await app.listen(process.env.PORT ?? 3001)")
        try write("mono/apps/e2e/package.json", #"{"name":"@x/e2e","scripts":{"test":"playwright"}}"#)
        repository("mono")

        let project = try XCTUnwrap(Discovery.completeProject(at: folder + "/mono"))
        XCTAssertEqual(project.command, "pnpm run dev")
        XCTAssertEqual(project.install, "pnpm install --frozen-lockfile")
        XCTAssertEqual(project.links, ["apps/play/.env.local"])
        XCTAssertNil(project.port)
        XCTAssertEqual(project.ports, [3001, 5173])
        XCTAssertEqual(Discovery.targets(of: project), [
            Target(name: "api", command: "pnpm --filter '@x/api' run dev", ports: [3001]),
            Target(name: "play", command: "pnpm --filter '@x/play' run dev", ports: [5173])
        ])
    }

    func testStrictPortMeansOneWorktreeAtATime() throws {
        try write("app/package.json", #"{"scripts":{"dev":"vite"}}"#)
        try write("app/vite.config.js", "server: { port: 4321, strictPort: true }")
        XCTAssertEqual(Discovery.project(at: folder + "/app")?.port, 4321)
        try write("app/vite.config.js", "server: { port: 4321 }")
        XCTAssertNil(Discovery.project(at: folder + "/app")?.port)
    }

    func testCandidatesAreMainCheckoutsWithAScriptAndActiveAgentsFirst() throws {
        for name in ["a", "group/b", "empty"] { repository(name) }
        try write("a/package.json", #"{"scripts":{"dev":"vite"}}"#)
        try write("group/b/package.json", #"{"scripts":{"start":"node ."}}"#)
        try write("worktree/package.json", #"{"scripts":{"dev":"vite"}}"#)
        try write("worktree/.git", "gitdir: /elsewhere")
        let agent = Proc(
            pid: 5, ppid: 1, start: .now, path: "/x/native-binary/claude", cwd: folder + "/group/b/src", args: [], env: [:], ports: [])
        let found = Discovery.candidates(in: [folder], snapshot: ProcessSnapshot([agent]))
        XCTAssertEqual(found.map(\.location), ["group/b", "a"])
        XCTAssertEqual(found.map(\.hasActiveAgent), [true, false])
    }

    func testUnfollowingKeepsTheSettings() throws {
        try write("a/package.json", #"{"scripts":{"dev":"vite"}}"#)
        repository("a")
        var config = Config(projects: [])
        try config.follow(folder + "/a")
        config.projects[0].name = "Mon app"
        config.unfollow(folder + "/a")
        XCTAssertTrue(config.followed.isEmpty)
        XCTAssertEqual(try config.follow(folder + "/a").name, "Mon app")
        XCTAssertEqual(config.projects.count, 1)
        XCTAssertThrowsError(try config.follow(folder)) { XCTAssertTrue($0 is UnknownCommand) }
    }

    func testCommandGivenByTheUser() throws {
        repository("go")
        try write("go/cmd/main.go")
        var config = Config(projects: [])
        XCTAssertThrowsError(try config.follow(folder + "/go/cmd"))
        XCTAssertTrue(config.projects.isEmpty)
        let project = try config.follow(folder + "/go/cmd", command: "go run ./cmd")
        XCTAssertEqual([project.path, project.command, project.install], [folder + "/go", "go run ./cmd", nil])
        XCTAssertEqual(try config.follow(folder + "/go", command: "air").command, "air")
        XCTAssertEqual(try config.follow(folder + "/go").command, "air")
    }

    func testProjectInASubfolder() throws {
        repository("app")
        try write("app/.gitignore", ".env\n")
        try write("app/it's back/.env")
        try write("app/it's back/package.json", #"{"scripts":{"dev":"vite"}}"#)
        var config = Config(projects: [])
        let project = try config.follow(folder + "/app/it's back")
        XCTAssertEqual(project.path, folder + "/app")
        XCTAssertEqual([project.name, project.subfolder, project.command, project.install], ["app", "it's back", "npm run dev", "npm install"])
        XCTAssertEqual(project.links, ["it's back/.env"])

        // The other app is not silently left out; the rest of the repository is the same project.
        try write("app/api/package.json", #"{"scripts":{"dev":"node ."}}"#)
        try write("app/docs/a.md")
        XCTAssertThrowsError(try config.follow(folder + "/app/api")) { XCTAssertTrue($0.localizedDescription.contains("it's back")) }
        XCTAssertEqual(try config.follow(folder + "/app/docs").subfolder, "it's back")
        config.unfollow(folder + "/app")
        XCTAssertEqual(try config.follow(folder + "/app/it's back"), project)
        XCTAssertThrowsError(try config.follow(folder + "/absent", command: "x"))
    }

    func testSubfolderOfAWorkspaceIsInstalledFromItsTop() throws {
        try write("app/package.json", #"{"workspaces":["web"]}"#)
        try write("app/yarn.lock")
        try write("app/web/package.json", #"{"scripts":{"dev":"vite"}}"#)
        var project = try XCTUnwrap(Discovery.project(at: folder + "/app", subfolder: "web"))
        XCTAssertEqual([project.command, project.install], ["yarn run dev", "yarn install --frozen-lockfile"])
        XCTAssertTrue(Dependencies.areMissing(project, in: folder + "/app"))
        try write("app/node_modules/x")
        XCTAssertFalse(Dependencies.areMissing(project, in: folder + "/app"))

        // Not a workspace: each folder has its own packages.
        try write("app/package.json", "{}")
        project = try XCTUnwrap(Discovery.project(at: folder + "/app", subfolder: "web"))
        XCTAssertEqual([project.command, project.install], ["npm run dev", "npm install"])
    }
}
