import Foundation

public struct Worktree: Identifiable, Hashable, Sendable {
    public var path: String
    public var branch: String
    public var isMain: Bool
    public var changes: Int = 0
    /// Last commit or last edit of an uncommitted file, whichever is newer.
    public var lastActivity: Date?

    public var id: String { path }
    public var name: String { isMain ? "main" : (path as NSString).lastPathComponent }

    public init(path: String, branch: String, isMain: Bool) {
        self.path = path
        self.branch = branch
        self.isMain = isMain
    }
}

/// Read-only git access. `GIT_OPTIONAL_LOCKS=0` matters: a plain `git status` takes `index.lock` to refresh the index
/// and would make a commit running in an agent's worktree fail.
public enum Git {
    static func run(_ args: [String], in directory: String) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory] + args
        process.environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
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
            var branch = "HEAD détachée"
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
                if line == "bare" { return nil }
            }
            return path.map { Worktree(path: $0, branch: branch, isMain: index == 0) }
        }
    }

    public static func details(_ worktree: Worktree) -> Worktree {
        var result = worktree
        let commit = run(["log", "-1", "--format=%ct"], in: worktree.path).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var latest = Double(commit).map(Date.init(timeIntervalSince1970:))
        let files = run(["status", "--porcelain", "--no-renames", "-z"], in: worktree.path).output.split(separator: "\0")
        for entry in files.prefix(300) {
            let file = worktree.path + "/" + entry.dropFirst(3)
            let attributes = try? FileManager.default.attributesOfItem(atPath: file)
            if let modified = attributes?[.modificationDate] as? Date { latest = max(latest ?? modified, modified) }
        }
        result.changes = files.count
        result.lastActivity = latest
        return result
    }
}
