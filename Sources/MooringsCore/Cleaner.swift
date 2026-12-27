import Foundation

/// Whether a worktree can go, and what would go with it.
public struct Cleanup: Identifiable, Hashable, Sendable {
    public var worktree: Worktree
    /// What would be lost or disturbed. Nothing is removed while there is one.
    public var blockers: [String]
    /// Commits no remote has. They stay in the branch, which is always kept.
    public var localCommits: Int

    public var id: String { worktree.path }
    public var isSafe: Bool { blockers.isEmpty }
    /// Done, and nothing to lose: the ones worth offering to remove.
    public var isReady: Bool { isSafe && worktree.outcome != nil }
}

/// Removes worktrees without losing anything: what git itself would silently delete (ignored files, hidden changes)
/// is looked for first, and whatever cannot be read counts as a reason to keep.
public enum Cleaner {
    /// Folders and files a command brings back.
    private static let generated: Set<String> = [
        "node_modules", "dist", "build", "target", "coverage", ".next", ".nuxt", ".nitro", ".output",
        ".turbo", ".cache", ".vite", ".astro", ".svelte-kit", ".parcel-cache", ".angular", ".expo", ".nx", ".gradle",
        ".venv", "venv", "__pycache__", ".pytest_cache", "playwright-report", "test-results", "storybook-static",
        ".eslintcache", ".DS_Store"
    ]

    static func isGenerated(_ file: String) -> Bool {
        file.split(separator: "/").contains { generated.contains(String($0)) }
            || file.hasPrefix(".husky/_") || file.hasSuffix(".log") || file.hasSuffix(".tsbuildinfo")
    }

    /// - Parameter main: main checkout, whose copy of an ignored file makes the worktree's one expendable.
    public static func inspect(_ worktree: Worktree, main: String, snapshot: ProcessSnapshot, live: [LiveSession]) -> Cleanup {
        var blockers: [String] = []
        let path = worktree.path
        func list(_ files: [String]) -> String {
            let names = files.prefix(4).joined(separator: ", ")
            return files.count > 4 ? tr("\(names) et \(files.count - 4) de plus") : names
        }

        let agents = snapshot.procs.values.filter(Detector.isAgent).map(\.cwd) + live.map(\.cwd)
        if agents.contains(where: { Paths.contains(path, $0) }) { blockers.append(tr("Un agent y travaille")) }
        if !Detector.servers(in: snapshot, worktrees: [path], scanRoots: []).isEmpty { blockers.append(tr("Un serveur y tourne")) }

        let folder = Git.run(["rev-parse", "--absolute-git-dir"], in: path)
        // Explicit options: the user's configuration may hide untracked files.
        let status = Git.run(
            ["status", "--porcelain", "--no-renames", "--untracked-files=all", "--ignore-submodules=none", "-z"], in: path)
        let ignored = Git.run(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], in: path)
        let flags = Git.run(["ls-files", "-v", "-z"], in: path)
        let holders = Git.run(["for-each-ref", "--count=1", "--format=%(refname)", "--contains", "HEAD"], in: path)
        let commits = Git.run(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: path)
        guard !worktree.isMain, [folder, status, ignored, flags, holders, commits].allSatisfy({ $0.status == 0 }) else {
            return Cleanup(worktree: worktree, blockers: blockers + [tr("Son état git est illisible")], localCommits: 0)
        }

        let state = folder.output.trimmingCharacters(in: .newlines)
        let files = FileManager.default
        if files.fileExists(atPath: state + "/locked") { blockers.append(tr("Verrouillé (git worktree lock)")) }
        if ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
            .contains(where: { files.fileExists(atPath: state + "/" + $0) }) {
            blockers.append(tr("Une opération git y est en cours (rebase, merge…)"))
        }
        let changes = status.output.split(separator: "\0").map { String($0.dropFirst(3)) }
        if !changes.isEmpty { blockers.append(tr("Non commité : \(list(changes))")) }
        // Lowercase: assume-unchanged, S: skip-worktree. Their changes do not show in `git status`.
        let hidden = flags.output.split(separator: "\0").filter { $0.first == "S" || $0.first?.isLowercase == true }
            .map { String($0.dropFirst(2)) }.filter { files.fileExists(atPath: path + "/" + $0) }
        if !hidden.isEmpty { blockers.append(tr("Modifications masquées à git : \(list(hidden))")) }
        let lost = ignored.output.split(separator: "\0").map { $0.hasSuffix("/") ? String($0.dropLast()) : String($0) }
            .filter { !isGenerated($0) && !isSpare($0, in: path, main: main) }
        if !lost.isEmpty { blockers.append(tr("Ignoré par git, sans copie identique dans le checkout principal : \(list(lost))")) }
        if holders.output.isEmpty { blockers.append(tr("Ses commits ne sont dans aucune branche")) }
        return Cleanup(
            worktree: worktree, blockers: blockers,
            localCommits: Int(commits.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    private static func isSpare(_ file: String, in path: String, main: String) -> Bool {
        let files = FileManager.default
        let copy = path + "/" + file
        // attributesOfItem does not follow links: removing one leaves what it points to.
        if (try? files.attributesOfItem(atPath: copy))?[.type] as? FileAttributeType == .typeSymbolicLink { return true }
        return files.contentsEqual(atPath: copy, andPath: main + "/" + file)
    }

    /// The branch is kept, and `--force` is never used: git has the last word.
    public static func remove(_ worktree: Worktree, main: String) throws {
        // Looked at again: an agent may have come back since the list was drawn.
        let snapshot = ProcessSnapshot.current()
        let cleanup = inspect(worktree, main: main, snapshot: snapshot, live: LiveSession.all(in: snapshot))
        guard cleanup.isSafe else {
            throw LaunchError(message: tr("« \(worktree.name) » conservé.") + "\n" + cleanup.blockers.joined(separator: "\n"))
        }
        let result = Git.run(["worktree", "remove", worktree.path], in: main, withErrors: true, timeout: nil)
        guard result.status == 0 else {
            throw LaunchError(message: tr("git n'a pas supprimé « \(worktree.name) ».") + "\n" + result.output.trimmingCharacters(in: .newlines))
        }
    }

    /// Instructions for an agent, to paste into it: what is known of each worktree and what it must not do.
    public static func prompt(_ cleanups: [Cleanup], of project: Project) -> String {
        let list = cleanups.map { cleanup in
            let worktree = cleanup.worktree
            let outcome = switch worktree.outcome {
            case .merged(let base): tr("fusionnée dans \(base)")
            case .remoteDeleted: tr("branche distante supprimée, sans doute fusionnée : à vérifier")
            case nil: tr("pas fusionnée")
            }
            var lines = ["- `\(worktree.path)`", "  - " + tr("branche `\(worktree.branchLabel)` : \(outcome)")]
            if let request = worktree.request {
                let state = switch request.state {
                case .open: tr("ouverte")
                case .draft: tr("en brouillon")
                case .merged: tr("fusionnée dans \(request.base)")
                case .closed: tr("fermée sans fusion")
                }
                lines.append("  - " + tr("\(request.label) \(state) : \(request.url)"))
            }
            if cleanup.localCommits > 0 { lines.append("  - " + tr(cleanup.localCommits, one: "1 commit absent de tout dépôt distant", many: "\(cleanup.localCommits) commits absents de tout dépôt distant")) }
            lines += cleanup.blockers.isEmpty ? ["  - " + tr("rien à perdre d'après Moorings")] : cleanup.blockers.map { "  - " + tr("à régler : \($0)") }
            return lines.joined(separator: "\n")
        }
        return tr("""
        Nettoie ces worktrees du projet \(project.name) sans perdre aucune donnée. Checkout principal : `\(project.root)`.

        \(list.joined(separator: "\n"))

        Ces informations ont pu changer. Pour chaque worktree, un par un :

        1. Revérifie son état : `git status --porcelain --untracked-files=all`, `git ls-files --others --ignored --exclude-standard --directory`, `git log --oneline HEAD --not --remotes`, et qu'aucun agent ni serveur n'y tourne. Si l'un y tourne, passe au suivant.
        2. S'il reste des modifications non commitées, des fichiers ignorés utiles (`.env`, notes, données) ou des commits hors de toute branche, montre-les-moi et demande-moi quoi en faire. Ne commite, ne déplace et ne jette rien sans mon accord.
        3. Quand il n'y a plus rien à perdre, supprime-le depuis le checkout principal avec `git worktree remove <chemin>`.

        Interdits : `--force`, `rm -rf`, `git clean`, `git reset --hard`, `git checkout -- .`, `git stash drop`, `git branch -D`, et tout push.
        Garde les branches. À la fin, résume ce qui a été supprimé, ce qui a été conservé et pourquoi, et liste les branches fusionnées que je pourrais supprimer avec `git branch -d`.
        """)
    }
}
