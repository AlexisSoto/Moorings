import XCTest
@testable import MooringsCore

final class LegacyTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("moorings-\(UUID().uuidString)")
        try write("old", ".config/vigie/config.json")
        try write("log", "Library/Logs/Vigie/app.log")
        try write("index", "Library/Application Support/Vigie/activity.json")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    func testMovesConfigAndLogs() {
        Legacy.moveFiles(in: home)
        XCTAssertEqual(read(".config/moorings/config.json"), "old")
        XCTAssertEqual(read("Library/Logs/Moorings/app.log"), "log")
        XCTAssertEqual(read("Library/Application Support/Moorings/activity.json"), "index")
        XCTAssertNil(read(".config/vigie/config.json"))
    }

    func testKeepsAnExistingConfig() throws {
        try write("new", ".config/moorings/config.json")
        Legacy.moveFiles(in: home)
        XCTAssertEqual(read(".config/moorings/config.json"), "new")
        XCTAssertEqual(read(".config/vigie/config.json"), "old")
    }

    func testReplacesTheFormerSkillAndKeepsTheUsers() throws {
        try write("<!-- Written by Vigie, which replaces it when it updates. -->", ".claude/skills/vigie/SKILL.md")
        try write("mine", ".agents/skills/vigie/SKILL.md")
        AgentSkill.replaceFormer(home: home)
        XCTAssertEqual(read(".claude/skills/moorings/SKILL.md"), AgentSkill.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/vigie").path))
        XCTAssertEqual(read(".agents/skills/vigie/SKILL.md"), "mine")
        XCTAssertNil(read(".agents/skills/moorings/SKILL.md"))
    }

    private func write(_ text: String, _ path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8)
    }
}
