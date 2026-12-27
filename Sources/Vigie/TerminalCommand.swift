import Foundation
import VigieCore

/// The `vigie` command: a link to this app in `~/.local/bin`.
enum TerminalCommand {
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
    static let url = folder.appendingPathComponent("vigie")

    static var isInstalled: Bool {
        guard let executable = Bundle.main.executableURL else { return false }
        return destination(of: url) == executable.path
    }

    static func install() throws {
        guard let executable = Bundle.main.executableURL else { return }
        // Run from the disk image, or from the temporary copy macOS makes of a downloaded app: the link would soon be dead.
        guard !executable.path.hasPrefix("/Volumes/"), !executable.path.contains("/AppTranslocation/") else {
            throw LaunchError(message: tr("Glisse d'abord Vigie dans le dossier Applications, puis rouvre l'app depuis là."))
        }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if (try? files.attributesOfItem(atPath: url.path)) != nil {
            guard destination(of: url) != nil else {
                throw LaunchError(message: tr("\(url.path) existe déjà et n'est pas un lien : commande non installée."))
            }
            try files.removeItem(at: url)
        }
        try files.createSymbolicLink(at: url, withDestinationURL: executable)
        let old = folder.appendingPathComponent("serverbar")
        if destination(of: old)?.hasSuffix("/ServerBar.app/Contents/MacOS/ServerBar") == true { try? files.removeItem(at: old) }
    }

    /// Nil when it is not a link.
    private static func destination(of link: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }
}
