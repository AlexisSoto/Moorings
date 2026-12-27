import XCTest
@testable import MooringsCore

final class EditorWindowTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = Paths.real(NSTemporaryDirectory()) + "/moorings-" + UUID().uuidString
        for folder in ["ide", "app", "api", "storage/a", "storage/b"] {
            try FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ text: String, _ path: String) throws {
        try text.write(toFile: root + "/" + path, atomically: true, encoding: .utf8)
    }

    /// Editor 10, its windows 11 (app and api) and 12 (app), its terminals 13; 99.lock was left by a closed window.
    private func window(ofAgentUnder parent: Int32, cwd: String) throws -> EditorWindow? {
        try write(#"{"workspaceFolders":["\#(root)/app","\#(root)/api"]}"#, "ide/21.lock")
        try write(#"{"workspaceFolders":["\#(root)/app"]}"#, "ide/22.lock")
        try write(#"{"workspaceFolders":["\#(root)/app/sub"]}"#, "ide/99.lock")
        func proc(_ pid: Int32, _ ppid: Int32, _ ports: [Int] = []) -> Proc { Proc(pid: pid, ppid: ppid, path: "", cwd: "", ports: ports) }
        let snapshot = ProcessSnapshot([proc(10, 1), proc(11, 10, [5, 21]), proc(12, 10, [22]), proc(13, 10), proc(14, parent)])
        var agent = LiveSession(id: "a", cwd: root + cwd)
        agent.pid = 14
        return EditorWindow.of(agent, in: snapshot, locks: root + "/ide")
    }

    func testAgentInATabBelongsToTheWindowThatStartedIt() throws {
        XCTAssertEqual(try window(ofAgentUnder: 11, cwd: "/app")?.folders, [root + "/app", root + "/api"])
        XCTAssertEqual(try window(ofAgentUnder: 12, cwd: "/app")?.folders, [root + "/app"])
    }

    func testAgentInATerminalIsFoundByItsFolder() throws {
        XCTAssertEqual(try window(ofAgentUnder: 13, cwd: "/api")?.folders, [root + "/app", root + "/api"])
        XCTAssertEqual(try window(ofAgentUnder: 13, cwd: "/app/sub")?.folders.first, root + "/app", "99 is closed")
        XCTAssertNil(try window(ofAgentUnder: 13, cwd: "/elsewhere"))
    }

    func testWorkspaceIsOpenedByItsFile() throws {
        try write("{ // mine\n \"folders\": [{\"path\": \"app\"}, {\"path\": \"./api\"},] }", "both.code-workspace")
        try write(#"{"workspace":"file://\#(root)/both.code-workspace"}"#, "storage/a/workspace.json")
        try write(#"{"folder":"file://\#(root)/app"}"#, "storage/b/workspace.json")
        func path(_ folders: String...) -> String? { EditorWindow(folders: folders.map { root + $0 }).path(storage: root + "/storage") }
        XCTAssertEqual(path("/app", "/api"), root + "/both.code-workspace")
        XCTAssertEqual(path("/app"), root + "/app")
        XCTAssertEqual(path("/new"), root + "/new")
        XCTAssertNil(path("/new", "/api"), "any of its folders would open in a new window")
    }
}
