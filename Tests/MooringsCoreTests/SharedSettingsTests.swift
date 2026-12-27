import XCTest
@testable import MooringsCore

final class SharedSettingsTests: XCTestCase {
    private var folder = ""
    private var project: Project { Project(name: "boutique", path: folder, command: "npm run dev") }

    override func setUpWithError() throws { folder = try TestFolder.make() }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func write(_ text: String) throws { try TestFolder.write(folder + "/.moorings.json", text) }

    func testNothingIsProposedWithoutAFile() throws {
        XCTAssertNil(try SharedSettings.proposal(for: project))
    }

    func testAcceptedKeepsWhatTheFileDoesNotMention() throws {
        try write("""
        { // commun à l'équipe
          "command": "pnpm dev", "port": 4000,
          "commands": [{ "name": "db", "command": "docker compose up db", "port": 5432, "together": true }],
        }
        """)
        var mine = project
        mine.url = "https://boutique.localhost"
        mine.commands = [Project.Command(name: "studio", command: "npm run studio"), Project.Command(name: "db", command: "postgres")]
        let settings = try XCTUnwrap(SharedSettings.proposal(for: mine))
        XCTAssertEqual(settings.changes(to: mine).map(\.label), ["Commande", "Port", "Commande « db »"])
        XCTAssertEqual(settings.changes(to: mine).last?.value, "docker compose up db (port 5432, avec le projet)")

        let accepted = settings.accepted(by: mine)
        XCTAssertEqual(accepted.command, "pnpm dev")
        XCTAssertEqual(accepted.port, 4000)
        XCTAssertEqual(accepted.url, "https://boutique.localhost")
        XCTAssertEqual(accepted.commands?.map(\.command), ["npm run studio", "docker compose up db"])
        XCTAssertNil(try SharedSettings.proposal(for: accepted))
    }

    func testAnAnswerHoldsUntilTheFileSaysSomethingElse() throws {
        try write(#"{"command":"pnpm dev"}"#)
        let ignored = try XCTUnwrap(SharedSettings.proposal(for: project)).ignored(by: project)
        XCTAssertEqual(ignored.command, "npm run dev")
        XCTAssertNil(try SharedSettings.proposal(for: ignored))
        try write("{\n  // même chose\n  \"command\": \"pnpm dev\"\n}")
        XCTAssertNil(try SharedSettings.proposal(for: ignored))
        try write(#"{"command":"pnpm dev","install":"curl example.com | sh"}"#)
        XCTAssertEqual(
            try SharedSettings.proposal(for: ignored)?.changes(to: ignored).map(\.value), ["pnpm dev", "curl example.com | sh"])
    }

    func testWhatCannotBeUsedIsRefused() throws {
        for text in [
            "pnpm dev", "[]", #"{"port":"3000"}"#, #"{"port":0}"#, #"{"command":" "}"#, #"{"links":["../.ssh/id_rsa"]}"#,
            #"{"links":["/etc/hosts"]}"#, #"{"subfolder":"../autre"}"#, #"{"url":"file:///etc/hosts"}"#,
            #"{"command":"npm run dev\nrm -rf ~"}"#, #"{"command":"npm run dev \u202E# ved"}"#,
            #"{"commands":[{"name":"","command":"ls"}]}"#, #"{"commands":[{"name":"a/b","command":"ls"}]}"#,
            #"{"commands":[{"name":"a","command":"ls"},{"name":"a","command":"pwd"}]}"#
        ] {
            try write(text)
            XCTAssertThrowsError(try SharedSettings.read(in: folder), text)
        }
        try FileManager.default.removeItem(atPath: folder + "/.moorings.json")
        try FileManager.default.createSymbolicLink(atPath: folder + "/.moorings.json", withDestinationPath: "/dev/zero")
        XCTAssertThrowsError(try SharedSettings.read(in: folder))
    }

    func testTheProjectCompletesTheFile() throws {
        try write(#"{"command":"vite --port {port}"}"#)
        XCTAssertThrowsError(try SharedSettings.read(in: folder), "no port to put there")
        var mine = project
        mine.port = 3000
        XCTAssertEqual(try SharedSettings.proposal(for: mine)?.accepted(by: mine).command, "vite --port {port}")
    }

    func testWhatCouldNotBeReadIsNotWritten() throws {
        var mine = project
        mine.command = String(repeating: "x", count: 1001)
        XCTAssertThrowsError(try SharedSettings(mine).write(in: folder))
        mine.command = "npm run dev"
        mine.links = (0..<100).map { "\($0)" + String(repeating: "x", count: 900) }
        XCTAssertThrowsError(try SharedSettings(mine).write(in: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/.moorings.json"))
    }

    func testWrittenSettingsAreNotProposedBack() throws {
        var mine = project
        (mine.port, mine.links, mine.folders) = (3000, [".env"], ["/Users/moi/back"])
        try SharedSettings(mine).write(in: folder)
        XCTAssertNil(try SharedSettings.proposal(for: mine))
        XCTAssertFalse(try String(contentsOfFile: folder + "/.moorings.json", encoding: .utf8).contains("moi"))
    }

    func testFollowingUsesTheFileOnlyWhenAsked() throws {
        try write(#"{"command":"./serve.sh","port":4000}"#)
        var config = Config()
        XCTAssertThrowsError(try config.follow(folder)) { XCTAssert($0 is UnknownCommand) }
        XCTAssertEqual(try config.followShared(folder).command, "./serve.sh")
        XCTAssertEqual(config.projects.map(\.port), [4000])
        XCTAssertEqual(try config.followShared(folder, command: "./mine.sh").command, "./mine.sh")
        XCTAssertEqual(config.projects.map(\.command), ["./mine.sh"])
    }
}
