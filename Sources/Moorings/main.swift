import AppKit
import Foundation
import MooringsCore

let arguments = Array(CommandLine.arguments.dropFirst())
// Typed in a terminal without a command: explain rather than start a second menu bar app. macOS passes `-NS…` options.
let command = arguments.first.flatMap { $0.hasPrefix("-") && !["-h", "--help"].contains($0) ? nil : $0 }
    ?? (arguments.isEmpty && isatty(STDIN_FILENO) == 1 ? "help" : nil)
Legacy.moveFiles()
if let command {
    Task {
        let status = await CLI.run(command, Array(arguments.dropFirst()))
        exit(status)
    }
    RunLoop.main.run()
} else {
    MainActor.assumeIsolated { AppDelegate.main() }
}
