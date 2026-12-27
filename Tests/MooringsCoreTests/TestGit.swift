import XCTest
@testable import MooringsCore

/// Git for the repositories tests make, whatever the settings of the user.
enum TestGit {
    @discardableResult
    static func run(_ args: [String], in path: String) -> String {
        let settings = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        let result = Git.run(settings + args, in: path, withErrors: true)
        XCTAssertEqual(result.status, 0, "\(args) \(result.output)")
        return result.output.trimmingCharacters(in: .newlines)
    }

    static func commit(_ message: String, in path: String) {
        run(["add", "-A"], in: path)
        run(["commit", "-qm", message, "--allow-empty"], in: path)
    }
}
