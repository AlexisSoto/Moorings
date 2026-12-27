import XCTest
@testable import MooringsCore

final class AgentSkillTests: XCTestCase {
    private var home = URL(fileURLWithPath: "/")

    override func setUpWithError() throws { home = URL(fileURLWithPath: try TestFolder.make()) }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func path(_ path: String) -> String { home.appendingPathComponent(path).path }

    private func make(_ folder: String) throws {
        try FileManager.default.createDirectory(atPath: path(folder), withIntermediateDirectories: true)
    }

    private var agents: [CodingAgent] { AgentSkill.installedAgents(home: home, root: home) }

    func testOnlyTheAgentsOfThisMacLearnIt() throws {
        XCTAssertThrowsError(try AgentSkill.install(home: home, agents: agents))
        try make(".claude")
        try AgentSkill.install(home: home, agents: agents)
        XCTAssertTrue(AgentSkill.isInstalled(home: home, agents: agents))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path(".agents")))
        try make(".codex")
        XCTAssertFalse(AgentSkill.isInstalled(home: home, agents: agents))
        try AgentSkill.install(home: home, agents: agents)
        XCTAssertEqual(try String(contentsOfFile: path(".agents/skills/moorings/SKILL.md"), encoding: .utf8), AgentSkill.text)
        XCTAssertTrue(AgentSkill.text.hasPrefix("---\nname: moorings\ndescription: "))
    }

    func testFindsAgentsByTheirCommandTheirAppOrTheirUse() throws {
        // A settings folder alone, as a skill installer leaves it.
        try make(".qwen/skills")
        XCTAssertEqual(agents, [])
        try make("Applications/Cursor.app")
        try make(".local/bin/kimi")
        try make(".gemini/tmp")
        XCTAssertEqual(agents.map(\.id), ["cursor", "gemini", "kimi"])
        try AgentSkill.install(home: home, agents: agents)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path(".agents/skills/moorings/SKILL.md")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path(".claude")))
    }

    func testReplacesItsOwnFileOnly() throws {
        let file = path(".claude/skills/moorings/SKILL.md")
        try make(".claude/skills/moorings")
        try (AgentSkill.text + "old").write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentSkill.isInstalled(home: home, agents: agents))
        try AgentSkill.install(home: home, agents: agents)
        XCTAssertTrue(AgentSkill.isInstalled(home: home, agents: agents))
        try "mine".write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AgentSkill.install(home: home, agents: agents))
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "mine")
    }
}
