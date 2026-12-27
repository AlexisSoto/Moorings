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
    /// `feat` for `origin/feat`, of every remote branch.
    var remote: [String: String] = [:]

    /// What was typed, without the remote it may start with: `origin/feat` is a way to say `feat`, not a new branch.
    public func localName(_ name: String) -> String { local.contains(name) ? name : remote[name] ?? name }
}

/// Adds worktrees: a new branch, or one that exists, in a folder next to the other worktrees. Never `--force`, and
/// nothing is fetched: what git knows is what there is.
public enum Creator {
    public static func branches(of root: String) -> BranchList {
        var list = knownBranches(of: root)
        list.base = base(of: root, list)
        return list
    }

    /// Without `base`, which takes more git to find.
    private static func knownBranches(of root: String) -> BranchList {
        var list = BranchList()
        let refs = Git.run(
            ["for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(committerdate:unix)%09%(worktreepath)", "refs/heads", "refs/remotes"], in: root)
        guard refs.status == 0 else { return list }
        var remote: [Branch] = []
        for line in refs.output.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let date = Double(fields[1]).map(Date.init(timeIntervalSince1970:))
            if fields[0].hasPrefix("refs/heads/") {
                let name = String(fields[0].dropFirst("refs/heads/".count))
                list.local.append(name)
                // Git also keeps the ones of worktrees whose folder was deleted by hand, until `git worktree prune`.
                if fields[2].isEmpty { list.free.append(Branch(name: name, lastCommit: date)) }
            } else {
                let parts = fields[0].dropFirst("refs/remotes/".count).split(separator: "/", maxSplits: 1).map(String.init)
                // `origin/HEAD` only points to another one.
                guard parts.count == 2, parts[1] != "HEAD" else { continue }
                remote.append(Branch(name: parts[1], remote: parts[0], lastCommit: date))
                list.remote[parts[0] + "/" + parts[1]] = parts[1]
            }
        }
        var known = Set(list.local)
        list.free += remote.filter { known.insert($0.name).inserted }
        list.free.sort { ($0.lastCommit ?? .distantPast) > ($1.lastCommit ?? .distantPast) }
        return list
    }

    /// The branch work is merged into. The remote's copy when it is ahead: nobody updates `develop` before every feature.
    /// Or when it is the only one, as in a clone made for another branch.
    private static func base(of root: String, _ list: BranchList) -> String {
        let current = Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: root).output.trimmingCharacters(in: .newlines)
        guard let base = ([current] + Git.bases).first(where: {
            Git.bases.contains($0) && (list.local.contains($0) || list.remote["origin/" + $0] != nil)
        }) else {
            return current.isEmpty ? "HEAD" : current
        }
        let remote = "origin/" + base
        guard list.local.contains(base) else { return remote }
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
    static func folder(for branch: String, main: String, worktrees: [Worktree]) -> String {
        let around = (main as NSString).deletingLastPathComponent
        // Codex gives each of its worktrees a folder of its own, elsewhere: nothing to follow there.
        let parents = worktrees.filter { !$0.isMain }.map { ($0.path as NSString).deletingLastPathComponent }
            .filter { Paths.contains(around, $0) }
        let counts = Dictionary(parents.map { ($0, 1) }, uniquingKeysWith: +)
        let parent = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
            .first { parent in
                // The deepest one: a worktree may itself be in a checkout that ignores it.
                let holder = Paths.deepest([main] + worktrees.map(\.path), holding: parent, folder: \.self)
                return holder.map { Git.isIgnored(parent + "/new", in: $0) } ?? true
            } ?? main + "-worktrees"
        // Moorings calls the main checkout `main`: `moorings start main` must not mean two things.
        guard branch != "main" else { return parent + "/" + (main as NSString).lastPathComponent + "-main" }
        let short = parent + "/" + (branch as NSString).lastPathComponent
        // `feat/cart` and `fix/cart` cannot share a folder.
        return FileManager.default.fileExists(atPath: short) ? parent + "/" + branch.replacingOccurrences(of: "/", with: "-") : short
    }

    /// Adds a worktree on `branch`, which is created from `base` when it exists nowhere, with the shared files of `project`.
    /// - Returns: the worktree, and what went wrong once it was there: it stays, but is not ready to run.
    public static func create(
        _ branch: String, from base: String? = nil, of project: Project
    ) async throws -> (worktree: Worktree, problem: String?) {
        // Hooks and filters (Git LFS) run during the checkout: they need the tools the user has in a terminal.
        let path = await ShellEnvironment.shared.values()["PATH"]
        return try await Tool.waiting {
            Result {
                var (worktree, problem) = try create(branch, from: base, in: project.root, path: path)
                do { try Launcher.link(project, into: worktree) } catch { problem = problem ?? error.localizedDescription }
                return (worktree, problem)
            }
        }.get()
    }

    private static func create(_ name: String, from base: String?, in root: String, path: String?) throws -> (Worktree, String?) {
        guard isValid(name, in: root) else { throw LaunchError(message: tr("« \(name) » n'est pas un nom de branche valide.")) }
        let list = knownBranches(of: root)
        let branch = list.localName(name)
        let worktrees = Git.worktrees(of: root)
        if let holder = worktrees.first(where: { $0.branch == branch }) {
            throw LaunchError(message: tr("La branche « \(branch) » est déjà dans \(holder.path)."))
        }
        // A project may be a folder of its repository.
        let main = worktrees.first(where: \.isMain)?.path ?? root
        let folder = folder(for: branch, main: main, worktrees: worktrees)
        guard !FileManager.default.fileExists(atPath: folder) else { throw LaunchError(message: tr("Le dossier \(folder) existe déjà.")) }

        var arguments = ["worktree", "add"]
        if let found = list.free.first(where: { $0.name == branch }) {
            if let base { throw LaunchError(message: tr("La branche « \(branch) » existe déjà : elle ne peut pas partir de \(base).")) }
            arguments += found.remote.map { ["--track", "-b", branch, folder, "refs/remotes/\($0)/\(branch)"] } ?? [folder, branch]
        } else if list.local.contains(branch) {
            throw LaunchError(message: tr("La branche « \(branch) » est retenue par un worktree dont le dossier n'existe plus : « git worktree prune » la libère."))
        } else {
            // `--no-track`: a branch started from origin/develop must not push there.
            arguments += ["--no-track", "-b", branch, folder, try commit(base ?? self.base(of: root, list), in: main)]
        }
        let result = Git.run(arguments, in: main, withErrors: true, timeout: nil, environment: path.map { ["PATH": $0] } ?? [:])
        let output = result.output.trimmingCharacters(in: .newlines)
        guard let created = Git.worktrees(of: main).first(where: { $0.path == Paths.real(folder) }) else {
            throw LaunchError(message: tr("git n'a pas créé le worktree.") + "\n" + output)
        }
        // Git reports the failure of a `post-checkout` hook as its own, though the worktree is there.
        return (created, result.status == 0 ? nil : tr("Le worktree est créé, mais git signale une erreur, d'un hook sans doute.") + "\n" + output)
    }

    private static func commit(_ base: String, in main: String) throws -> String {
        let result = Git.run(["rev-parse", "--verify", "--quiet", "--end-of-options", base + "^{commit}"], in: main)
        guard result.status == 0 else { throw LaunchError(message: tr("« \(base) » n'existe pas dans ce dépôt.")) }
        return result.output.trimmingCharacters(in: .newlines)
    }
}
