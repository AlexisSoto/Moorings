import Foundation
import MooringsCore

/// The `moorings` command: a link to this app in `~/.local/bin`.
enum TerminalCommand {
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
    static let url = folder.appendingPathComponent("moorings")

    static var isInstalled: Bool {
        guard let executable = Bundle.main.executableURL else { return false }
        return destination(of: url) == executable.path
    }

    static func install() throws {
        guard let executable = Bundle.main.executableURL else { return }
        // Run from the disk image, or from the temporary copy macOS makes of a downloaded app: the link would soon be dead.
        guard !executable.path.hasPrefix("/Volumes/"), !executable.path.contains("/AppTranslocation/") else {
            throw LaunchError(message: tr("Glisse d'abord Moorings dans le dossier Applications, puis rouvre l'app depuis là."))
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
        removeFormer()
    }

    /// The command under the former name of the app gives way to the new one. Nothing to do when it was never installed.
    static func replaceFormer() {
        guard isFormer else { return }
        try? install()
    }

    private static var former: URL { folder.appendingPathComponent("vigie") }

    private static var isFormer: Bool { destination(of: former)?.hasSuffix("/Vigie.app/Contents/MacOS/Vigie") == true }

    private static func removeFormer() {
        if isFormer { try? FileManager.default.removeItem(at: former) }
    }

    /// Nil when it is not a link.
    private static func destination(of link: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }
}
