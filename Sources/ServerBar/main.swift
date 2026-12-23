import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if let command = arguments.first, CLI.commands.contains(command) {
    Task {
        let status = await CLI.run(command, Array(arguments.dropFirst()))
        exit(status)
    }
    RunLoop.main.run()
} else {
    ServerBarApp.main()
}
