import Foundation

/// The app was called ServerBar: brings over what it left, once. The `SERVER_BAR_…` variables of servers and the files written in
/// `node_modules` keep their names, so that servers launched before the change are still recognized.
public enum Legacy {
    public static let bundleIdentifier = "fr.alexissoto.serverbar"

    private static let folders = [
        (".config/server-bar", ".config/vigie"),
        ("Library/Logs/ServerBar", "Library/Logs/Vigie")
    ]

    /// Moves the config and logs. Never replaces a folder that already exists.
    public static func moveFiles(in home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        for (old, new) in folders {
            // Fails, as intended, when there is nothing to move or something in the way.
            try? FileManager.default.moveItem(at: home.appendingPathComponent(old), to: home.appendingPathComponent(new))
        }
    }
}
