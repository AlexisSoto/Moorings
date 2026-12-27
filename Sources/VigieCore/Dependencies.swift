import CryptoKit
import Foundation

/// Tells whether what `Project.install` installs is there and still matches its lockfile, which a pull or a branch update
/// changes silently.
public enum Dependencies {
    /// What one tool installs.
    private struct Kit {
        var root: String
        /// In the checkout; nil when it goes elsewhere on the Mac (gems, Poetry), where nothing tells it is there.
        var folder: String?
        var lockfiles: [String] = []

        var lockfile: String? {
            lockfiles.map { root + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) }
        }

        /// Nil when nothing is there.
        var place: String? {
            folder.map { root + "/" + $0 }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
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
        let kits = kits(of: project, in: worktree)
        if kits.contains(where: { $0.place.map { FileManager.default.fileExists(atPath: "\($0)/\(incomplete)") } ?? false }) { return true }
        let known = record(of: worktree)
        return kits.contains { $0.place == nil && known?.kits[$0.id] == nil }
    }

    /// False when they are missing: launching installs them anyway.
    public static func areStale(_ project: Project, in worktree: String) -> Bool {
        guard !areMissing(project, in: worktree) else { return false }
        let known = record(of: worktree)
        return kits(of: project, in: worktree).contains { kit in
            guard let lockfile = kit.lockfile else { return false }
            guard let place = kit.place else { return known?.kits[kit.id] != hash(lockfile) }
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
    static func installed(_ project: Project, in worktree: String) {
        var elsewhere: [String: String] = [:]
        for kit in kits(of: project, in: worktree) {
            let hash = kit.lockfile.flatMap(hash)
            guard let place = kit.place else {
                elsewhere[kit.id] = hash ?? ""
                continue
            }
            try? FileManager.default.removeItem(atPath: "\(place)/\(incomplete)")
            try? hash?.write(toFile: "\(place)/\(mark)", atomically: true, encoding: .utf8)
        }
        note(elsewhere.isEmpty ? nil : Record(date: .now, kits: elsewhere), of: worktree)
    }

    static func failed(_ project: Project, in worktree: String) {
        for place in kits(of: project, in: worktree).compactMap(\.place) {
            FileManager.default.createFile(atPath: "\(place)/\(incomplete)", contents: nil)
        }
        note(nil, of: worktree)
    }

    /// The command tells: a repository often holds the lockfiles of several tools.
    private static func kits(of project: Project, in worktree: String) -> [Kit] {
        guard let install = project.install else { return [] }
        let root = project.workplace(in: worktree)
        let home = PackageManager.home(of: root, upTo: worktree)
        let node = Kit(root: home, folder: "node_modules", lockfiles: PackageManager(root: home).lockfiles)
        let tools = [
            ("npm|pnpm|yarn|bun", node),
            ("composer", Kit(root: root, folder: "vendor", lockfiles: ["composer.lock"])),
            ("mix", Kit(root: root, folder: "deps", lockfiles: ["mix.lock"])),
            ("uv", Kit(root: root, folder: ".venv", lockfiles: ["uv.lock"])),
            ("poetry", Kit(root: root, lockfiles: ["poetry.lock"])),
            ("pipenv", Kit(root: root, lockfiles: ["Pipfile.lock"])),
            ("bundle", Kit(root: root, lockfiles: ["Gemfile.lock"]))
        ]
        var kits = tools.filter { words, _ in
            install.range(of: #"(?<![\w./-])(?:"# + words + #")(?![\w-])"#, options: .regularExpression) != nil
        }.map(\.1)
        if let folder = install.firstMatch(of: #/-m venv ([\w.-]+)/#)?.1 {
            kits.append(Kit(root: root, folder: String(folder), lockfiles: ["requirements.txt"]))
        }
        guard kits.isEmpty else { return kits }
        return [FileManager.default.fileExists(atPath: root + "/package.json") ? node : Kit(root: root)]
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
