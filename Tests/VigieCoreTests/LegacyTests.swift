import XCTest
@testable import VigieCore

final class LegacyTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("vigie-\(UUID().uuidString)")
        try write("old", ".config/server-bar/config.json")
        try write("log", "Library/Logs/ServerBar/app.log")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    func testMovesConfigAndLogs() {
        Legacy.moveFiles(in: home)
        XCTAssertEqual(read(".config/vigie/config.json"), "old")
        XCTAssertEqual(read("Library/Logs/Vigie/app.log"), "log")
        XCTAssertNil(read(".config/server-bar/config.json"))
    }

    func testKeepsAnExistingConfig() throws {
        try write("new", ".config/vigie/config.json")
        Legacy.moveFiles(in: home)
        XCTAssertEqual(read(".config/vigie/config.json"), "new")
        XCTAssertEqual(read(".config/server-bar/config.json"), "old")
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
