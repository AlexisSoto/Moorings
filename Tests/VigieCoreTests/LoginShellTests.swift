import XCTest
@testable import VigieCore

final class LoginShellTests: XCTestCase {
    private var home = ""

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        home = Paths.real(temporary.path)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    /// With an empty home: the test must not depend on, nor write in, the user's own configuration.
    private func run(_ shell: LoginShell, _ command: String) throws -> Tool.Result {
        let environment = ["HOME": home, "PATH": "/usr/bin:/bin", "TERM": "dumb"]
        return try XCTUnwrap(Tool.run(shell.path, shell.arguments(command, usesNvmrc: true), environment))
    }

    /// The trap a server is launched with, quotes and a syntax fish does not have.
    private let command = "trap 'echo \"fin $?\"' EXIT\nfor word in 'a b' \"c\"; do echo \"<$word>\"; done; A=1 env | grep ^A=; exit 7"

    func testEveryShellRunsTheSameCommand() throws {
        for path in ["/bin/zsh", "/bin/bash"] {
            let result = try run(LoginShell(path: path), command)
            XCTAssertEqual(result.output, "<a b>\n<c>\nA=1\nfin 7\n", path)
            XCTAssertEqual(result.status, 7, path)
        }
    }

    func testFish() throws {
        let places = [ProcessInfo.processInfo.environment["FISH"], "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
        guard let fish = places.compactMap({ $0 }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("fish n'est pas installé (FISH=/chemin/fish)")
        }
        let configuration = home + "/.config/fish"
        try FileManager.default.createDirectory(atPath: configuration, withIntermediateDirectories: true)
        try "set -gx FROM_FISH yes".write(toFile: configuration + "/config.fish", atomically: true, encoding: .utf8)
        let result = try run(LoginShell(path: fish), "echo $FROM_FISH\n" + command)
        XCTAssertEqual(result.output, "yes\n<a b>\n<c>\nA=1\nfin 7\n", result.errors)
        XCTAssertEqual(result.status, 7)
    }

    func testAnUnknownShellIsReplaced() {
        XCTAssertEqual(LoginShell(path: "/opt/homebrew/bin/nu").path, "/bin/zsh")
        XCTAssertEqual(LoginShell(path: "/opt/homebrew/bin/bash").path, "/opt/homebrew/bin/bash")
    }

    func testLanguageExistsForPrograms() {
        XCTAssertEqual(LoginShell.language(Locale(identifier: "fr_FR")), "fr_FR.UTF-8")
        XCTAssertEqual(LoginShell.language(Locale(identifier: "zh-Hans_CN")), "zh_CN.UTF-8")
        XCTAssertEqual(LoginShell.language(Locale(identifier: "en_FR")), "en_US.UTF-8")
    }
}
