import Foundation

/// A place servers of a project run from, besides its worktrees.
public struct Annex: Identifiable, Hashable, Sendable {
    public var path: String
    /// A worktree that was removed while its server kept running.
    public var isDeleted: Bool

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    /// Annexes of each project, by path. A worktree of a followed project is never another one's annex.
    /// - Returns: also the worktrees known from now on, see `KnownWorktrees`.
    public static func all(
        of checkouts: [(project: Project, worktrees: [Worktree])]
    ) -> (annexes: [String: [Annex]], known: [String: String]) {
        let known = KnownWorktrees.remember(checkouts)
        let followed = Set(checkouts.flatMap { $0.worktrees.map(\.path) })
        let annexes = checkouts.map { project, worktrees in
            (project.path, all(of: project, worktrees: worktrees, known: known).filter { !followed.contains($0.path) })
        }
        return (Dictionary(annexes) { first, _ in first }, known)
    }

    /// - Parameter known: see `KnownWorktrees`.
    static func all(of project: Project, worktrees: [Worktree], known: [String: String]) -> [Annex] {
        let files = FileManager.default
        let current = Set(worktrees.map(\.path))
        let folders = (project.folders ?? []).map(Paths.real).flatMap { folder in
            files.fileExists(atPath: folder + "/.git") ? Git.worktrees(of: folder).map(\.path) : [folder]
        }
        let deleted = known.filter { $0.value == project.root && !files.fileExists(atPath: $0.key) }.keys
        return (folders.map { Annex(path: $0, isDeleted: false) } + deleted.sorted().map { Annex(path: $0, isDeleted: true) })
            .filter { !current.contains($0.path) }
    }
}

/// Every worktree seen so far → its project. Once a worktree is removed, git no longer tells whose it was, yet its
/// servers may still run and its sessions still count.
enum KnownWorktrees {
    static let file = Support.url("worktrees.json")

    static func load() -> [String: String] { Support.read([String: String].self, from: file) ?? [:] }

    /// - Returns: the ones known from now on.
    static func remember(_ worktrees: [(project: Project, worktrees: [Worktree])]) -> [String: String] {
        let known = load()
        var all = known
        for (project, worktrees) in worktrees {
            for worktree in worktrees where !worktree.isMain { all[worktree.path] = project.root }
        }
        if all != known { Support.write(all, to: file) }
        return all
    }
}
