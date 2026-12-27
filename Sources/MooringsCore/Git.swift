import Foundation

public struct Worktree: Identifiable, Hashable, Sendable {
    public var path: String
    /// `Git.detached` when it is on none.
    public var branch: String
    public var isMain: Bool
    public var changes: Int = 0
    /// Last commit or last edit of an uncommitted file, whichever is newer.
    public var lastActivity: Date?
    /// Set once its work is over.
    public var outcome: Outcome?
    /// Pull or merge request of its branch.
    public var request: ChangeRequest?

    public enum Outcome: Hashable, Sendable {
        case merged(into: String)
        /// The remote branch is gone: what a squash merge leaves behind.
        case remoteDeleted
    }

    public var id: String { path }
    /// False for a plain folder, its own single checkout.
    public var isInRepository: Bool { !branch.isEmpty }
    public var branchLabel: String { branch == Git.detached ? tr("HEAD détachée") : branch }
    public var name: String { isMain ? "main" : (path as NSString).lastPathComponent }

    public init(path: String, branch: String, isMain: Bool) {
        self.path = path
        self.branch = branch
        self.isMain = isMain
    }
}

/// Read-only git access, `Creator.create` and `Cleaner.remove` excepted. `GIT_OPTIONAL_LOCKS=0` matters: a plain
/// `git status` takes `index.lock` to refresh the index and would make a commit running in an agent's worktree fail.
public enum Git {
    /// - Parameter timeout: a disk that no longer answers must not hold the menu for ever. Nil for what must not be cut short.
    /// - Returns: -1 when git cannot start or was stopped.
    static func run(
        _ args: [String], in directory: String, withErrors: Bool = false, timeout: TimeInterval? = 30,
        environment: [String: String] = [:]
    ) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // By default git checks the files on many threads: several times the processor time, for no gain on a local disk.
        // A bare repository can be committed in a folder of another, with programs to run in its configuration: only a `.git` counts.
        process.arguments = ["-c", "core.preloadIndex=false", "-c", "safe.bareRepository=explicit", "-C", directory] + args
        process.environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("GIT_") }
            .merging(environment) { $1 }
            .merging(["GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = withErrors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let timer = timeout.map { Tool.stop(process, after: $0) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer?.cancel()
        guard process.terminationReason == .exit else { return (-1, "") }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func isIgnored(_ file: String, in root: String) -> Bool {
        run(["check-ignore", "-q", file], in: root).status == 0
    }

    /// Main checkout first. A folder that is not a git repository is its own single checkout.
    public static func worktrees(of root: String) -> [Worktree] {
        let result = run(["worktree", "list", "--porcelain"], in: root)
        let list = parseWorktrees(result.output).filter { FileManager.default.fileExists(atPath: $0.path) }
        return result.status == 0 && !list.isEmpty ? list : [Worktree(path: root, branch: "", isMain: true)]
    }

    static func parseWorktrees(_ output: String) -> [Worktree] {
        output.components(separatedBy: "\n\n").enumerated().compactMap { index, block in
            var path: String?
            var branch = detached
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
                if line == "bare" { return nil }
            }
            return path.map { Worktree(path: $0, branch: branch, isMain: index == 0) }
        }
    }

    /// - Parameter requests: pull or merge requests of the repository, when they are known.
    public static func details(_ worktree: Worktree, requests: [ChangeRequest] = []) -> Worktree {
        var result = worktree
        let commit = run(["log", "-1", "--format=%ct"], in: worktree.path).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var latest = Double(commit).map(Date.init(timeIntervalSince1970:))
        let files = run(["status", "--porcelain", "--no-renames", "-z"], in: worktree.path).output.split(separator: "\0")
        for entry in files.prefix(300) {
            if let modified = Paths.modified(worktree.path + "/" + entry.dropFirst(3)) { latest = max(latest ?? modified, modified) }
        }
        result.changes = files.count
        result.lastActivity = latest
        result.request = ChangeRequest.current(of: worktree.branch, among: requests)
        result.outcome = outcome(of: result)
        return result
    }

    /// What git itself answers for the branch of a checkout that has none.
    static let detached = "HEAD"

    /// Branches work is merged into, which are never the name of a feature.
    static let bases = ["develop", "main", "master", "dev", "staging"]

    private static func outcome(of worktree: Worktree) -> Worktree.Outcome? {
        guard !worktree.isMain, !bases.contains(worktree.branch) else { return nil }
        let folder = worktree.path
        if let request = worktree.request {
            if request.isOpen { return nil }
            // Not when commits were added since: those were never merged.
            if request.state == .merged, !request.head.isEmpty,
               run(["merge-base", "--is-ancestor", "HEAD", request.head], in: folder).status == 0 { return .merged(into: request.base) }
        }
        let branch = "refs/heads/" + worktree.branch
        let refs = run(["for-each-ref", "--format=%(refname) %(upstream:track)", branch]
            + bases.flatMap { ["refs/heads/" + $0, "refs/remotes/origin/" + $0] }, in: folder).output
            .split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        // Closed without a merge: given up, which is not done.
        if refs.contains([branch, "[gone]"]), worktree.request?.state != .closed { return .remoteDeleted }
        // A worktree that was just created is "merged" too: only one that got commits can be done.
        let moves = run(["reflog", "show", "--format=%gs", branch], in: folder).output.split(separator: "\n")
        guard moves.isEmpty || moves.contains(where: { $0.hasPrefix("commit") || $0.hasPrefix("cherry-pick") }) else { return nil }
        return refs.compactMap(\.first).first {
            $0 != branch && run(["merge-base", "--is-ancestor", "HEAD", $0], in: folder).status == 0
        }.map { .merged(into: ($0 as NSString).lastPathComponent) }
    }
}
