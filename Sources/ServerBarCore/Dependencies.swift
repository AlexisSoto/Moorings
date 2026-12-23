import CryptoKit
import Foundation

/// Tells whether `node_modules` still matches the lockfile, which a pull or a branch update changes silently.
public enum Dependencies {
    private static let record = ".serverbar-lock"
    /// Rewritten by package managers on every install.
    private static let installMarkers = [
        ".package-lock.json", ".modules.yaml", ".pnpm-workspace-state-v1.json", ".pnpm-workspace-state.json",
        ".yarn-integrity", ".yarn-state.yml"
    ]

    /// False when `node_modules` is missing: launching installs it anyway.
    public static func areStale(in worktree: String) -> Bool {
        let modules = worktree + "/node_modules"
        guard let lockfile = lockfile(in: worktree), let changed = modified(lockfile),
              let installed = ([modules] + installMarkers.map { modules + "/" + $0 }).compactMap(modified).max(),
              // An install writes the lockfile and its own marker a few seconds apart.
              changed > installed.addingTimeInterval(10)
        else { return false }
        // Same content as the last install from here: only the date changed (branch switched back and forth).
        return (try? String(contentsOfFile: modules + "/" + record, encoding: .utf8)) != hash(lockfile)
    }

    /// "Already up to date" installs touch nothing: without this the lockfile would look newer forever.
    static func recordInstall(in worktree: String) {
        let modules = worktree + "/node_modules"
        guard FileManager.default.fileExists(atPath: modules), let hash = lockfile(in: worktree).flatMap(hash) else { return }
        try? hash.write(toFile: modules + "/" + record, atomically: true, encoding: .utf8)
    }

    private static func lockfile(in root: String) -> String? {
        PackageManager(root: root).lockfiles.map { root + "/" + $0 }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func hash(_ file: String) -> String? {
        FileManager.default.contents(atPath: file).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
