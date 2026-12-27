import Foundation

/// A branch a new worktree can take: git refuses the ones checked out elsewhere.
public struct Branch: Identifiable, Hashable, Sendable {
    public var name: String
    /// The remote it is only on, nil for a local one.
    public var remote: String?
    public var lastCommit: Date?
    public var id: String { name }
}

/// What a project offers to start a feature from.
public struct BranchList: Hashable, Sendable {
    /// Without a worktree, last committed to first.
    public var free: [Branch] = []
    /// Every local branch, the ones held by a worktree included: what a new one can start from.
    public var local: [String] = []
    /// Where a new branch starts unless told otherwise.
    public var base = "HEAD"
}

/// Adds worktrees: a new branch, or one that exists, in a folder next to the other worktrees. Never `--force`, and
/// nothing is fetched: what git knows is what there is.
public enum Creator {
    public static func branches(of root: String) -> BranchList {
        var list = branches(of: root, worktrees: Git.worktrees(of: root))
        list.base = base(of: root, local: list.local)
        return list
    }

    /// Without `base`, which takes more git to find.
    private static func branches(of root: String, worktrees: [Worktree]) -> BranchList {
        var list = BranchList()
        let held = Set(worktrees.map(\.branch))
        let refs = Git.run(
            ["for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(committerdate:unix)", "refs/heads", "refs/remotes"], in: root)
        guard refs.status == 0 else { return list }
        var remote: [Branch] = []
        for line in refs.output.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            let date = fields.last.flatMap { Double($0) }.map(Date.init(timeIntervalSince1970:))
            if fields[0].hasPrefix("refs/heads/") {
                let name = String(fields[0].dropFirst("refs/heads/".count))
                list.local.append(name)
                if !held.contains(name) { list.free.append(Branch(name: name, lastCommit: date)) }
            } else {
                let parts = fields[0].dropFirst("refs/remotes/".count).split(separator: "/", maxSplits: 1).map(String.init)
                // `origin/HEAD` only points to another one.
                if parts.count == 2, parts[1] != "HEAD" { remote.append(Branch(name: parts[1], remote: parts[0], lastCommit: date)) }
            }
        }
        var known = Set(list.local)
        list.free += remote.filter { known.insert($0.name).inserted }
        list.free.sort { ($0.lastCommit ?? .distantPast) > ($1.lastCommit ?? .distantPast) }
        return list
    }

    /// The branch work is merged into. The remote's copy when it is ahead: nobody updates `develop` before every feature.
    private static func base(of root: String, local: [String]) -> String {
        let current = Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: root).output.trimmingCharacters(in: .newlines)
        guard let base = ([current] + Git.bases).first(where: { Git.bases.contains($0) && local.contains($0) }) else {
            return current.isEmpty ? "HEAD" : current
        }
        let remote = "origin/" + base
        return Git.run(["merge-base", "--is-ancestor", "refs/heads/" + base, "refs/remotes/" + remote], in: root).status == 0 ? remote : base
    }

    /// What was typed, as a branch name: spaces are the usual slip.
    public static func name(from text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    static func isValid(_ name: String, in root: String) -> Bool {
        // `--branch` alone would also accept `@{-1}`, the previous branch.
        !name.hasPrefix("-") && Git.run(["check-ref-format", "refs/heads/" + name], in: root).status == 0
    }

    /// Where the worktree of `branch` goes: with the others when they share a folder, else in `<repository>-worktrees`
    /// next to the main checkout. Never inside a checkout that does not ignore it: an agent's `git add -A` would take it.
    public static func folder(for branch: String, main: String, worktrees: [Worktree]) -> String {
        let around = (main as NSString).deletingLastPathComponent
        // Codex gives each of its worktrees a folder of its own, elsewhere: nothing to follow there.
        let parents = worktrees.filter { !$0.isMain }.map { ($0.path as NSString).deletingLastPathComponent }
            .filter { Paths.contains(around, $0) }
        let counts = Dictionary(parents.map { ($0, 1) }, uniquingKeysWith: +)
        let parent = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
            .first { !Paths.contains(main, $0) || Git.isIgnored($0 + "/new", in: main) } ?? main + "-worktrees"
        let short = parent + "/" + (branch as NSString).lastPathComponent
        // `feat/cart` and `fix/cart` cannot share a folder.
        return FileManager.default.fileExists(atPath: short) ? parent + "/" + branch.replacingOccurrences(of: "/", with: "-") : short
    }

    /// Adds a worktree on `branch`, which is created from `base` when it exists nowhere.
    public static func create(_ branch: String, from base: String? = nil, in main: String) async throws -> Worktree {
        // Hooks and filters (Git LFS) run during the checkout: they need the tools the user has in a terminal.
        let path = await ShellEnvironment.shared.values()["PATH"]
        return try await Tool.waiting { Result { try create(branch, from: base, in: main, path: path) } }.get()
    }

    private static func create(_ branch: String, from base: String?, in main: String, path: String?) throws -> Worktree {
        guard isValid(branch, in: main) else { throw LaunchError(message: "« \(branch) » n'est pas un nom de branche valide.") }
        let worktrees = Git.worktrees(of: main)
        if let holder = worktrees.first(where: { $0.branch == branch }) {
            throw LaunchError(message: "La branche « \(branch) » est déjà dans \(holder.path).")
        }
        let folder = folder(for: branch, main: main, worktrees: worktrees)
        guard !FileManager.default.fileExists(atPath: folder) else { throw LaunchError(message: "Le dossier \(folder) existe déjà.") }

        let list = branches(of: main, worktrees: worktrees)
        var arguments = ["worktree", "add"]
        if let found = list.free.first(where: { $0.name == branch }) {
            if let base { throw LaunchError(message: "La branche « \(branch) » existe déjà : elle ne peut pas partir de \(base).") }
            arguments += found.remote.map { ["--track", "-b", branch, folder, "refs/remotes/\($0)/\(branch)"] } ?? [folder, branch]
        } else {
            // `--no-track`: a branch started from origin/develop must not push there.
            arguments += ["--no-track", "-b", branch, folder, try commit(base ?? self.base(of: main, local: list.local), in: main)]
        }
        let result = Git.run(arguments, in: main, withErrors: true, timeout: nil, environment: path.map { ["PATH": $0] } ?? [:])
        // Git reports the failure of a `post-checkout` hook as its own, though the worktree is there.
        guard let created = Git.worktrees(of: main).first(where: { $0.path == Paths.real(folder) }) else {
            throw LaunchError(message: "git n'a pas créé le worktree.\n" + result.output.trimmingCharacters(in: .newlines))
        }
        return created
    }

    private static func commit(_ base: String, in main: String) throws -> String {
        let result = Git.run(["rev-parse", "--verify", "--quiet", "--end-of-options", base + "^{commit}"], in: main)
        guard result.status == 0 else { throw LaunchError(message: "« \(base) » n'existe pas dans ce dépôt.") }
        return result.output.trimmingCharacters(in: .newlines)
    }
}
