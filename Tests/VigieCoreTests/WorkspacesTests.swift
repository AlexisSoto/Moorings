import XCTest
@testable import VigieCore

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
            Target(name: "worker", command: "npm run jobs", ports: [], isWorker: true, isCommand: true), Target(name: "front", command: "npm run mine", ports: [4001], isCommand: true)
        ])
    }
}
