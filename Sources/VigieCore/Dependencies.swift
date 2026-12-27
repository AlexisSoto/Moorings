import CryptoKit
import Foundation

/// Tells whether what `Project.install` installs is there and still matches its lockfile, which a pull or a branch update
/// changes silently.
public enum Dependencies {
    /// What one tool installs.
    private struct Kit {
        /// In the checkout; nil when it goes elsewhere on the Mac (gems, Poetry), where nothing tells it is there.
        var folder: String?
        var lockfiles: [String] = []

        func lockfile(in root: String) -> String? {
            lockfiles.map { root + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) }
        }

        func isPresent(in root: String) -> Bool {
            folder.map { FileManager.default.fileExists(atPath: root + "/" + $0) } ?? false
        }

        var id: String { folder ?? lockfiles.first ?? "" }
    }

    /// An install that left no folder in the checkout: only this tells it was done.
    private struct Record: Codable {
        var date: Date
        /// Kit → hash of its lockfile, empty without one.
        var kits: [String: String]
    }

    private static let mark = ".serverbar-lock"
    /// Left by a failed install, whose half-filled folder would otherwise pass for a complete one.
    private static let incomplete = ".serverbar-incomplete"
    /// Rewritten by package managers on every install.
    private static let installMarkers = [
        ".package-lock.json", ".modules.yaml", ".pnpm-workspace-state-v1.json", ".pnpm-workspace-state.json",
        ".yarn-integrity", ".yarn-state.yml", "composer/installed.json"
    ]

    /// Whether launching has to install first.
    static func areMissing(_ project: Project, in worktree: String) -> Bool {
        guard let install = project.install else { return false }
        let (kits, root) = kits(of: install, in: worktree)
        if kits.contains(where: { kit in
            kit.folder.map { FileManager.default.fileExists(atPath: "\(root)/\($0)/\(incomplete)") } ?? false
        }) { return true }
        let known = record(of: worktree)
        return kits.contains { !$0.isPresent(in: root) && known?.kits[$0.id] == nil }
    }

    /// False when they are missing: launching installs them anyway.
    public static func areStale(_ project: Project, in worktree: String) -> Bool {
        guard let install = project.install, !areMissing(project, in: worktree) else { return false }
        let (kits, root) = kits(of: install, in: worktree)
        let known = record(of: worktree)
        return kits.contains { kit in
            guard let lockfile = kit.lockfile(in: root) else { return false }
            guard let folder = kit.folder, kit.isPresent(in: root) else { return known?.kits[kit.id] != hash(lockfile) }
            let place = root + "/" + folder
            guard let changed = Paths.modified(lockfile),
                  let installed = ([place] + installMarkers.map { place + "/" + $0 }).compactMap(Paths.modified).max(),
                  // An install writes the lockfile and its own marker a few seconds apart.
                  changed > installed.addingTimeInterval(10)
            else { return false }
            // Same content as the last install from here: only the date changed (branch switched back and forth).
            return (try? String(contentsOfFile: place + "/" + mark, encoding: .utf8)) != hash(lockfile)
        }
    }

    /// "Already up to date" installs touch nothing: without this the lockfile would look newer forever.
    static func installed(_ install: String, in worktree: String) {
        let (kits, root) = kits(of: install, in: worktree)
        var elsewhere: [String: String] = [:]
        for kit in kits {
            let hash = kit.lockfile(in: root).flatMap(hash)
            guard let folder = kit.folder, kit.isPresent(in: root) else {
                elsewhere[kit.id] = hash ?? ""
                continue
            }
            try? FileManager.default.removeItem(atPath: "\(root)/\(folder)/\(incomplete)")
            try? hash?.write(toFile: "\(root)/\(folder)/\(mark)", atomically: true, encoding: .utf8)
        }
        note(elsewhere.isEmpty ? nil : Record(date: .now, kits: elsewhere), of: worktree)
    }

    static func failed(_ install: String, in worktree: String) {
        let (kits, root) = kits(of: install, in: worktree)
        for case let folder? in kits.map(\.folder) {
            FileManager.default.createFile(atPath: "\(root)/\(folder)/\(incomplete)", contents: nil)
        }
        note(nil, of: worktree)
    }

    /// The command tells: a repository often holds the lockfiles of several tools.
    private static func kits(of install: String, in worktree: String) -> (kits: [Kit], root: String) {
        func mentions(_ words: String) -> Bool {
            install.range(of: #"(?<![\w./-])(?:"# + words + #")(?![\w-])"#, options: .regularExpression) != nil
        }
        // See `Config.follow`: the project is in a subfolder.
        let subfolder = install.firstMatch(of: #/^cd '([^']+)' && /#).map { "/" + $0.1 } ?? ""
        let root = worktree + subfolder
        let node = Kit(folder: "node_modules", lockfiles: PackageManager(root: root).lockfiles)
        var kits: [Kit] = []
        if mentions("npm|pnpm|yarn|bun") { kits.append(node) }
        if mentions("composer") { kits.append(Kit(folder: "vendor", lockfiles: ["composer.lock"])) }
        if mentions("mix") { kits.append(Kit(folder: "deps", lockfiles: ["mix.lock"])) }
        if mentions("uv") { kits.append(Kit(folder: ".venv", lockfiles: ["uv.lock"])) }
        if let folder = install.firstMatch(of: #/-m venv ([\w.-]+)/#)?.1 {
            kits.append(Kit(folder: String(folder), lockfiles: ["requirements.txt"]))
        }
        if mentions("poetry") { kits.append(Kit(lockfiles: ["poetry.lock"])) }
        if mentions("pipenv") { kits.append(Kit(lockfiles: ["Pipfile.lock"])) }
        if mentions("bundle") { kits.append(Kit(lockfiles: ["Gemfile.lock"])) }
        if kits.isEmpty { kits = [FileManager.default.fileExists(atPath: root + "/package.json") ? node : Kit()] }
        return (kits, root)
    }

    // MARK: Records

    private static let records = Support.url("installs.json")

    /// Nil when the worktree was made since: it only has the path of the one that was installed.
    private static func record(of worktree: String) -> Record? {
        guard let record = Support.read([String: Record].self, from: records)?[worktree],
              let created = (try? FileManager.default.attributesOfItem(atPath: worktree))?[.creationDate] as? Date,
              record.date >= created else { return nil }
        return record
    }

    private static func note(_ record: Record?, of worktree: String) {
        var all = Support.read([String: Record].self, from: records) ?? [:]
        guard record != nil || all[worktree] != nil else { return }
        all[worktree] = record
        Support.write(all.filter { FileManager.default.fileExists(atPath: $0.key) }, to: records)
    }

    private static func hash(_ file: String) -> String? {
        FileManager.default.contents(atPath: file).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}
