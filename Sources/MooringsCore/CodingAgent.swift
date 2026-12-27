import Foundation

/// A coding agent Moorings knows of: how to recognise its processes, the shells it opens and its presence on a Mac.
public struct CodingAgent: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// Names of its processes, or of the script `node` runs.
    public var processes: Set<String> = []
    /// Set in the environment of the shells it opens.
    public var variables: [String] = []
    /// Its app, when it has one.
    public var app: String?
    /// Below the home folder: what only its use leaves there. A settings folder proves little: skill installers make
    /// them for agents that are not there.
    public var traces: [String] = []
    /// Moorings reads its conversations: notifications, activity and costs.
    public var hasSessions = false

    // Qwen Code comes from Gemini CLI and may set its variable too: it goes first.
    public static let all = [
        CodingAgent(id: "claude", name: "Claude Code", processes: ["claude"], variables: ["CLAUDECODE"], traces: [".claude"], hasSessions: true),
        CodingAgent(id: "codex", name: "Codex", processes: ["codex"], traces: [".codex"], hasSessions: true),
        CodingAgent(
            id: "cursor", name: "Cursor", processes: ["cursor-agent"], variables: ["CURSOR_AGENT", "CURSOR_CONVERSATION_ID"],
            app: "Cursor.app", traces: [".local/share/cursor-agent"]),
        CodingAgent(id: "qwen", name: "Qwen Code", processes: ["qwen"], variables: ["QWEN_CODE"], traces: [".qwen/projects"]),
        CodingAgent(id: "gemini", name: "Gemini CLI", processes: ["gemini"], variables: ["GEMINI_CLI"], traces: [".gemini/tmp"]),
        CodingAgent(
            id: "antigravity", name: "Antigravity", processes: ["agy"], variables: ["ANTIGRAVITY_AGENT"], app: "Antigravity.app"),
        CodingAgent(id: "kimi", name: "Kimi Code", processes: ["kimi"], traces: [".kimi-code/sessions", ".kimi/sessions"]),
        CodingAgent(id: "opencode", name: "OpenCode", processes: ["opencode"], variables: ["OPENCODE"], traces: [".local/share/opencode"]),
        CodingAgent(id: "copilot", name: "GitHub Copilot CLI", processes: ["copilot"], variables: ["COPILOT_CLI"]),
        CodingAgent(id: "codebuddy", name: "CodeBuddy", processes: ["codebuddy", "cbc"], variables: ["CODEBUDDY"]),
        CodingAgent(id: "qoder", name: "Qoder", processes: ["qodercli"]),
        CodingAgent(id: "iflow", name: "iFlow", processes: ["iflow"], variables: ["IFLOW_CLI"]),
        CodingAgent(id: "crush", name: "Crush", processes: ["crush"]),
        CodingAgent(id: "goose", name: "Goose", processes: ["goose"]),
        CodingAgent(id: "aider", name: "Aider", processes: ["aider"])
    ]

    /// Where command line tools get installed. An app does not have the `PATH` of the terminal.
    private static let folders = [".local/bin", ".npm-global/bin", ".bun/bin", ".opencode/bin", "Library/pnpm"]
    private static let systemFolders = ["opt/homebrew/bin", "usr/local/bin"]

    /// Found on this Mac: its command, its app or what its use leaves behind.
    public func isInstalled(
        home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL = URL(fileURLWithPath: "/")
    ) -> Bool {
        var places = traces.map { home.appendingPathComponent($0) }
        for command in processes {
            places += Self.folders.map { home.appendingPathComponent($0 + "/" + command) }
            places += Self.systemFolders.map { root.appendingPathComponent($0 + "/" + command) }
        }
        if let app {
            places += [root.appendingPathComponent("Applications/" + app), home.appendingPathComponent("Applications/" + app)]
        }
        return places.contains { FileManager.default.fileExists(atPath: $0.path) }
    }
}
