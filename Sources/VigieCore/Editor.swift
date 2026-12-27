import Foundation

/// An app that opens a folder of code.
public struct Editor: Hashable, Sendable, Identifiable {
    /// Bundle identifier.
    public var id: String
    /// What sets VS Code and the editors made from it apart: they run agents in tabs, that a link can bring back.
    public var family: Family?

    public struct Family: Hashable, Sendable {
        var scheme: String
        /// Folder of its data in `Application Support`.
        var support: String

        public var storage: String { NSHomeDirectory() + "/Library/Application Support/\(support)/User/workspaceStorage" }

        /// Tab of a Claude Code session.
        public func tab(of session: String) -> URL? { URL(string: "\(scheme)://anthropic.claude-code/open?session=\(session)") }
    }

    private init(_ id: String, _ scheme: String? = nil, _ support: String? = nil) {
        self.id = id
        if let scheme, let support { family = Family(scheme: scheme, support: support) }
    }

    /// The first one installed is used until the user picks another.
    public static let all = [
        Editor("com.microsoft.VSCode", "vscode", "Code"),
        Editor("com.todesktop.230313mzl4w4u92", "cursor", "Cursor"),
        Editor("com.exafunction.windsurf", "windsurf", "Windsurf"),
        Editor("com.google.antigravity", "antigravity", "Antigravity"),
        Editor("com.microsoft.VSCodeInsiders", "vscode-insiders", "Code - Insiders"),
        Editor("com.vscodium", "vscodium", "VSCodium"),
        Editor("dev.zed.Zed"), Editor("com.sublimetext.4"), Editor("com.panic.Nova"),
        Editor("com.jetbrains.WebStorm"), Editor("com.jetbrains.PhpStorm"), Editor("com.jetbrains.intellij"),
        Editor("com.jetbrains.intellij.ce"), Editor("com.jetbrains.pycharm"), Editor("com.jetbrains.pycharm.ce"),
        Editor("com.jetbrains.rubymine"), Editor("com.jetbrains.goland"), Editor("com.jetbrains.rustrover"),
        Editor("com.jetbrains.rider"), Editor("com.google.android.studio"), Editor("com.apple.dt.Xcode")
    ]
}
