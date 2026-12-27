import XCTest
@testable import MooringsCore

final class WorkspacesTests: XCTestCase {
    private var folder = ""

    override func setUpWithError() throws { folder = try TestFolder.make() }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func write(_ path: String, _ text: String = "") throws { try TestFolder.write(folder + "/" + path, text) }

    func testListInYaml() {
        let block = "# apps\npackages:\n  - 'apps/*' # front\n\n  # libraries\n  - \"packages/**\"\n  - '!**/test'\ncatalog:\n  - no\n"
        XCTAssertEqual(Workspaces.packages(yaml: block), ["apps/*", "packages/**", "!**/test"])
        XCTAssertEqual(Workspaces.packages(yaml: "packages: ['a', \"b/*\"]\nother: [c]"), ["a", "b/*"])
        XCTAssertEqual(Workspaces.packages(yaml: "packages: [\n  a,\n  b,\n]\n"), ["a", "b"])
        XCTAssertEqual(Workspaces.packages(yaml: "packages:\n- a\nallowBuilds:\n  - esbuild\n"), ["a"])
        XCTAssertEqual(Workspaces.packages(yaml: "onlyBuiltDependencies:\n  - esbuild\n"), [])
    }

    func testFoldersOfPatterns() throws {
        for path in ["apps/web", "apps/blog/cms", "packages/ui/test", "packages/ui/node_modules/x", "serveur", "docs"] {
            try write(path + "/package.json", "{}")
        }
        try write("package.json", #"{"workspaces":{"packages":["./apps/*","packages/**","!**/test","serveur","../ailleurs"]}}"#)
        XCTAssertEqual(Workspaces.folders(in: folder), ["apps/blog", "apps/web", "packages", "packages/ui", "serveur"])
        try write("package.json", #"{"workspaces":[]}"#)
        XCTAssertEqual(Workspaces.folders(in: folder), ["apps/blog", "apps/web"])
    }

    func testLibrariesAreNotApps() {
        let scripts = [
            "a": "tsc --watch", "b": "NODE_ENV=x npx tsup --watch", "c": "rimraf dist && vite build --watch",
            "d": "pnpm run \"/^dev:.*/\"", "dev:js": "rollup -cw", "dev:types": "tsc -w", "e": "npm run d", "loop": "npm run loop",
            "A": "vite", "B": "nest start --watch", "C": "tsup --watch --onSuccess 'node dist'", "D": "tsc -w & node --watch dist",
            "E": "webpack serve", "F": "npm run A", "G": "turbo dev", "H": "pnpm --filter x dev"
        ]
        let libraries = scripts.keys.filter { Workspaces.onlyBuilds($0, among: scripts) }
        XCTAssertEqual(libraries.sorted(), ["a", "b", "c", "d", "dev:js", "dev:types", "e"])
    }

    func testAppsOutsideOfApps() throws {
        try write("package.json", #"{"scripts":{"dev":"turbo dev"},"workspaces":["front","libs/*","tools/*"]}"#)
        try write("front/package.json", #"{"name":"@x/front","scripts":{"dev":"vite --port 4000"}}"#)
        try write("libs/ui/package.json", #"{"name":"@x/ui","scripts":{"dev":"tsc --watch"}}"#)
        try write("libs/front/package.json", #"{"name":"@x/other","scripts":{"dev":"vite"}}"#)
        var project = try XCTUnwrap(Discovery.project(at: folder))
        XCTAssertEqual(Discovery.targets(of: project), [Target(name: "front", command: "npm run dev -w 'front'", ports: [4000])])
        project.commands = [.init(name: "worker", command: "npm run jobs"), .init(name: "front", command: "npm run mine", port: 4001)]
        XCTAssertEqual(Discovery.targets(of: project), [
            Target(name: "worker", command: "npm run jobs", ports: [], isCommand: true),
            Target(name: "front", command: "npm run mine", ports: [4001], isCommand: true)
        ])
    }

    // MARK: Repositories nobody has looked at yet

    func testNamesThatWouldLeaveTheirQuotesAreNoApps() throws {
        try write("package.json", #"{"workspaces":["apps/*"]}"#)
        try write("pnpm-lock.yaml")
        let names = ["good": "@x/good", "quote": "x'; touch /tmp/x; '", "slash": #"x\\"#, "line": #"x\ny"#, "escape": #"x\u001b]0;y"#, "dash": "--dir=x",
                     "reversed": #"a\u202eb"#, "unseen": #"a\u200bb"#]
        for (folder, name) in names { try write("apps/\(folder)/package.json", #"{"name":"\#(name)","scripts":{"dev":"vite"}}"#) }
        try write("apps/it's/package.json", #"{"name":"plain","scripts":{"dev":"vite"}}"#)
        let project = try XCTUnwrap(Discovery.project(at: folder))
        XCTAssertEqual(Discovery.targets(of: project).map(\.command), ["pnpm --filter '@x/good' run dev"])
    }

    func testOnlyFilesOfAReasonableSizeAreRead() throws {
        try write("package.json", #"{"scripts":{"dev":"vite"}}"#)
        XCTAssertNotNil(Discovery.project(at: folder))
        for target in ["/dev/zero", "/dev/tty", folder] {
            try FileManager.default.removeItem(atPath: folder + "/package.json")
            try FileManager.default.createSymbolicLink(atPath: folder + "/package.json", withDestinationPath: target)
            XCTAssertNil(Discovery.project(at: folder), target)
        }
        XCTAssertEqual(mkfifo(folder + "/pipe", 0o600), 0)
        XCTAssertNil(Support.contents(folder + "/pipe"))
        try write("large", String(repeating: "x", count: 101))
        XCTAssertNil(Support.contents(folder + "/large", upTo: 100))
        XCTAssertEqual(Support.contents(folder + "/large", upTo: 101)?.count, 101)
        try write("empty")
        XCTAssertEqual(Support.contents(folder + "/empty"), Data())
    }

    func testPatternsThatNeverEnd() throws {
        for path in ["a/b/c/d/e/f", "a/b/c/d/x", "a/" + String(repeating: "a", count: 200)] { try write(path + "/package.json", "{}") }
        let start = Date()
        let deep = Array(repeating: "**", count: 40).joined(separator: "/")
        try write("package.json", #"{"workspaces":["\#(deep)/x","!\#(deep)/y","\#(deep)/\#(String(repeating: "*a", count: 40))b"]}"#)
        XCTAssertEqual(Workspaces.folders(in: folder), ["a/b/c/d/x"])

        let long = Dictionary(uniqueKeysWithValues: (0..<2500).map { (String(repeating: "a", count: 190) + String($0), "tsc") })
        for pattern in ["/^(a+)+$/", "/.*.*x/", "/^a.*/"] {
            XCTAssertFalse(Workspaces.onlyBuilds("dev", among: long.merging(["dev": "npm run " + pattern]) { $1 }), pattern)
        }
        XCTAssertTrue(Workspaces.onlyBuilds("dev", among: ["dev": "pnpm run \"/^types:.+$/\"", "js": "vite", "types:a": "tsc"]))
        // Each calls the next one many times.
        let again = { (name: String) in Array(repeating: "npm run " + name, count: 30).joined(separator: ";") }
        XCTAssertTrue(Workspaces.onlyBuilds("a", among: ["a": again("b"), "b": again("c"), "c": again("d"), "d": "tsc"]))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testALinkDoesNotLeadOutOfTheRepository() throws {
        let outside = try TestFolder.make()
        defer { try? FileManager.default.removeItem(atPath: outside) }
        try TestFolder.write(outside + "/web/package.json", "{}")
        try FileManager.default.createSymbolicLink(atPath: folder + "/apps", withDestinationPath: outside)
        try write("package.json", #"{"workspaces":["apps/**"]}"#)
        XCTAssertEqual(Workspaces.folders(in: folder), [])
    }

    /// Git runs what the configuration of a repository names, and a bare one is made of plain files that can be committed.
    func testARepositoryHiddenInAFolderRunsNothing() throws {
        let hidden = folder + "/docs"
        TestGit.run(["init", "-q", folder], in: "/")
        TestGit.run(["init", "-q", "--bare", hidden], in: "/")
        try write("run.sh", "#!/bin/sh\ntouch '\(folder)/ran'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/run.sh")
        try write("docs/config", "[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = ..\n\tfsmonitor = \(folder)/run.sh\n")
        _ = Git.details(Worktree(path: hidden, branch: "main", isMain: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/ran"))
    }
}
