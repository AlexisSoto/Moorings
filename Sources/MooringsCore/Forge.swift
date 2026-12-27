import Foundation

/// A GitHub pull request or a GitLab merge request.
public struct ChangeRequest: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case open, draft, merged, closed }
    public enum Checks: String, Codable, Sendable { case running, passed, failed }

    /// `PR #12` or `MR !12`.
    public var label: String
    /// `owner/name`, groups included.
    public var repository: String
    public var title: String
    public var url: String
    public var state: State
    public var branch: String
    public var base: String
    /// Last commit it holds.
    public var head: String
    public var checks: Checks?
    public var isApproved: Bool
    public var hasConflicts: Bool
    public var updatedAt: Date?
    public var mergedAt: Date?

    public var isOpen: Bool { state == .open || state == .draft }

    /// The one that tells where `branch` stands: the open one, else the last. A base such as `develop` is merged over and
    /// over: only an open one says something about it.
    static func current(of branch: String, among requests: [ChangeRequest]) -> ChangeRequest? {
        let isBase = Git.bases.contains(branch) || requests.contains { $0.base == branch }
        return requests.filter { $0.branch == branch && ($0.isOpen || !isBase) }.max {
            ($0.isOpen ? 1 : 0, $0.updatedAt ?? .distantPast) < ($1.isOpen ? 1 : 0, $1.updatedAt ?? .distantPast)
        }
    }
}

/// Where a repository is hosted.
struct Remote: Hashable, Sendable {
    enum Kind: Sendable { case github, gitlab }

    var kind: Kind
    var host: String
    var path: String

    var name: String { host + "/" + path }

    /// - Parameter resolve: the real host behind an alias of `~/.ssh/config`, how one Mac keeps several accounts apart.
    init?(_ address: String, resolve: (String) -> String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String, path: String
        if let url = URL(string: text), let scheme = url.scheme, let name = url.host, scheme != "file" {
            (host, path) = (scheme.contains("ssh") ? resolve(name) : name, url.path)
        } else if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") {
            let name = text[..<colon].split(separator: "@").last.map(String.init) ?? ""
            (host, path) = (resolve(name), String(text[text.index(after: colon)...]))
        } else {
            return nil
        }
        // Names for ssh over the HTTPS port.
        host = ["ssh.github.com": "github.com", "altssh.gitlab.com": "gitlab.com"][host] ?? host
        path = path.trimmingCharacters(in: ["/"])
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard path.contains("/") else { return nil }
        if host.contains("github") { kind = .github } else if host.contains("gitlab") { kind = .gitlab } else { return nil }
        (self.host, self.path) = (host, path)
    }

    static func of(_ folder: String) -> Remote? {
        let result = Git.run(["remote", "get-url", "origin"], in: folder)
        guard result.status == 0 else { return nil }
        return Remote(result.output) { name in
            // Without a slash or a leading dash: this name comes from a repository.
            guard !name.hasPrefix("-"), let output = Tool.run("/usr/bin/ssh", ["-G", name], [:])?.output else { return name }
            return output.split(separator: "\n").first { $0.hasPrefix("hostname ") }.map { String($0.dropFirst(9)) } ?? name
        }
    }
}

/// Asks GitHub and GitLab through `gh` and `glab`: they already know the user's accounts, and Moorings has no secret to keep.
public actor Forge {
    /// What one repository answered.
    public struct Answer: Sendable, Equatable {
        public var requests: [ChangeRequest] = []
        /// Why there is nothing, or nothing newer.
        public var problem: String?
    }

    struct Failure: Error {
        var message: String
        /// Another account may see the repository.
        var isRefused = false
    }

    private var answers: [Remote: (date: Date, answer: Answer)] = [:]
    private static let accountsFile = Support.url("accounts.json")

    public init() {}

    /// Where the work on a project may be: its own repository, and the ones in its attached folders.
    public static func folders(of project: Project, annexes: [Annex]) -> [String] {
        let files = FileManager.default
        func isRepository(_ path: String) -> Bool { files.fileExists(atPath: path + "/.git") }
        return [project.root] + annexes.filter { !$0.isDeleted }.map(\.path).flatMap { folder in
            if isRepository(folder) { return [folder] }
            let inside = ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { folder + "/" + $0 }.filter(isRepository)
            // Else it may be a part of a repository.
            return inside.isEmpty ? [folder] : inside
        }
    }

    /// Requests of the repositories in `folders`, by folder. One that is on no known host is left out.
    /// - Parameter maxAge: how old an answer may be, in seconds.
    public func answers(for folders: [String], maxAge: TimeInterval) async -> [String: Answer] {
        let remotes = await Tool.waiting { folders.map { ($0, Remote.of($0)) } }
        let wanted = Set(remotes.compactMap(\.1)).filter { remote in
            answers[remote].map { Date().timeIntervalSince($0.date) > maxAge } ?? true
        }
        if !wanted.isEmpty {
            let environment = await ShellEnvironment.shared.values()
            let accounts = Support.read([String: String].self, from: Self.accountsFile) ?? [:]
            var used = accounts
            await withTaskGroup(of: (Remote, Result<([ChangeRequest], String?), Failure>).self) { group in
                for remote in wanted {
                    group.addTask {
                        await Tool.waiting { (remote, Self.ask(remote, environment, account: accounts[remote.name])) }
                    }
                }
                for await (remote, result) in group {
                    switch result {
                    case .success(let (requests, account)):
                        answers[remote] = (Date(), Answer(requests: requests))
                        if let account { used[remote.name] = account }
                    case .failure(let failure):
                        let old = answers[remote]?.answer.requests ?? []
                        answers[remote] = (Date(), Answer(requests: old, problem: tr("\(remote.path) : \(failure.message)")))
                    }
                }
            }
            if used != accounts { Support.write(used, to: Self.accountsFile) }
        }
        return Dictionary(remotes.compactMap { folder, remote in
            remote.flatMap { answers[$0] }.map { (folder, $0.answer) }
        }) { first, _ in first }
    }

    // MARK: Asking

    /// - Parameter account: GitHub account that saw this repository last time.
    /// - Returns: also the account that sees it.
    private static func ask(
        _ remote: Remote, _ environment: [String: String], account: String?
    ) -> Result<([ChangeRequest], String?), Failure> {
        do {
            switch remote.kind {
            case .gitlab:
                let query = """
                query($path: ID!) { project(fullPath: $path) { mergeRequests(first: 50, sort: UPDATED_DESC) { nodes {
                iid title webUrl state draft sourceBranch targetBranch sourceProjectId targetProjectId diffHeadSha updatedAt mergedAt
                conflicts approved approvedBy { nodes { id } } headPipeline { status } } } } }
                """
                let json = try graphQL("glab", remote, query, ["path=" + remote.path], environment)
                return .success((try gitlab(json, remote), nil))
            case .github:
                return .success(try firstAccepted(account, among: { try accounts(on: remote.host, environment) }) {
                    try github(remote, $0, environment)
                })
            }
        } catch {
            return .failure(error as? Failure ?? Failure(message: error.localizedDescription))
        }
    }

    /// Asks with the account that worked last time, and with the others only once it is refused: `gh` checks each account
    /// with the server to list them, which takes longer than the question.
    static func firstAccepted<Answer>(
        _ remembered: String?, among accounts: () throws -> [String], ask: (String?) throws -> Answer
    ) throws -> (Answer, String?) {
        var refusal: Failure?
        func attempt(_ login: String?) throws -> (Answer, String?)? {
            do { return (try ask(login), login) } catch let failure as Failure where failure.isRefused {
                refusal = failure
                return nil
            }
        }
        if let remembered, let answer = try attempt(remembered) { return answer }
        let logins = try accounts()
        // None is listed when a variable holds the only token.
        let others: [String?] = logins.isEmpty ? [nil] : logins.filter { $0 != remembered }
        for login in others {
            if let answer = try attempt(login) { return answer }
        }
        if logins.count <= 1, let refusal { throw refusal }
        throw Failure(message: tr("aucun compte gh n'y a accès"))
    }

    /// Logins `gh` is connected with, the active one first.
    private static func accounts(on host: String, _ environment: [String: String]) throws -> [String] {
        let result = try run("gh", ["auth", "status", "--hostname", host, "--json", "hosts"], environment)
        let hosts = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])?["hosts"] as? [String: Any]
        let accounts = hosts?[host] as? [[String: Any]] ?? []
        func isActive(_ account: [String: Any]) -> Bool { account["active"] as? Bool ?? false }
        return (accounts.filter(isActive) + accounts.filter { !isActive($0) }).compactMap { $0["login"] as? String }
    }

    private static func github(_ remote: Remote, _ login: String?, _ environment: [String: String]) throws -> [ChangeRequest] {
        var environment = environment
        if let login {
            // Given to this one process: `gh auth switch` would change the account of every terminal.
            let token = try run("gh", ["auth", "token", "--hostname", remote.host, "--user", login], environment)
            guard token.status == 0 else { throw Failure(message: tr("compte gh \(login) déconnecté"), isRefused: true) }
            environment[remote.host == "github.com" ? "GH_TOKEN" : "GH_ENTERPRISE_TOKEN"] = token.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let query = """
        query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
        pullRequests(first: 50, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes {
        number title url state isDraft isCrossRepository headRefName baseRefName headRefOid updatedAt mergedAt reviewDecision mergeable
        commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } } } }
        """
        let parts = remote.path.split(separator: "/", maxSplits: 1).map(String.init)
        return try github(try graphQL("gh", remote, query, ["owner=" + parts[0], "name=" + parts[1]], environment), remote)
    }

    private static func graphQL(
        _ tool: String, _ remote: Remote, _ query: String, _ fields: [String], _ environment: [String: String]
    ) throws -> [String: Any] {
        let arguments = ["api", "graphql", "--hostname", remote.host] + (["query=" + query] + fields).flatMap { ["-f", $0] }
        let result = try run(tool, arguments, environment)
        let json = try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any]
        guard let data = json?["data"] as? [String: Any] else {
            let isRefused = ["401", "403", "404"].contains { result.errors.contains($0) }
            throw Failure(message: isRefused ? tr("accès refusé à \(tool)") : tr("\(tool) n'a pas répondu"), isRefused: isRefused)
        }
        return data
    }

    private static func run(_ tool: String, _ arguments: [String], _ environment: [String: String]) throws -> Tool.Result {
        guard let path = Tool.find(tool, environment) else {
            throw Failure(message: tr("\(tool) n'est pas installé"))
        }
        let quiet = ["NO_COLOR": "1", "GH_PROMPT_DISABLED": "1", "NO_PROMPT": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GLAB_CHECK_UPDATE": "false"]
        guard let result = Tool.run(path, arguments, environment.merging(quiet) { $1 }) else {
            throw Failure(message: tr("\(tool) n'a pas répondu"))
        }
        return result
    }

    // MARK: Reading

    static func github(_ data: [String: Any], _ remote: Remote) throws -> [ChangeRequest] {
        guard let repository = data["repository"] as? [String: Any] else { throw Failure(message: tr("dépôt introuvable avec ce compte gh"), isRefused: true) }
        // A fork's branch may bear the name of one of ours.
        return nodes(repository["pullRequests"]).filter { $0["isCrossRepository"] as? Bool != true }.map { node in
            let commit = nodes(node["commits"]).first?["commit"] as? [String: Any]
            let checks = (commit?["statusCheckRollup"] as? [String: Any])?["state"] as? String
            let state: ChangeRequest.State = switch node["state"] as? String {
            case "MERGED": .merged
            case "CLOSED": .closed
            default: node["isDraft"] as? Bool == true ? .draft : .open
            }
            return ChangeRequest(
                label: "PR #\(node["number"] as? Int ?? 0)", repository: remote.path, title: text(node["title"]), url: page(node["url"]),
                state: state, branch: text(node["headRefName"]), base: text(node["baseRefName"]), head: text(node["headRefOid"]),
                checks: checks.flatMap { ["SUCCESS": .passed, "FAILURE": .failed, "ERROR": .failed][$0] ?? .running },
                isApproved: node["reviewDecision"] as? String == "APPROVED", hasConflicts: node["mergeable"] as? String == "CONFLICTING",
                updatedAt: date(node["updatedAt"]), mergedAt: date(node["mergedAt"]))
        }
    }

    static func gitlab(_ data: [String: Any], _ remote: Remote) throws -> [ChangeRequest] {
        guard let project = data["project"] as? [String: Any] else { throw Failure(message: tr("projet introuvable avec ce compte glab"), isRefused: true) }
        return nodes(project["mergeRequests"]).filter { $0["sourceProjectId"] as? Int == $0["targetProjectId"] as? Int }.map { node in
            let checks = (node["headPipeline"] as? [String: Any])?["status"] as? String
            let state: ChangeRequest.State = switch node["state"] as? String {
            case "merged": .merged
            case "closed": .closed
            default: node["draft"] as? Bool == true ? .draft : .open
            }
            return ChangeRequest(
                label: "MR !" + text(node["iid"]), repository: remote.path, title: text(node["title"]), url: page(node["webUrl"]),
                state: state, branch: text(node["sourceBranch"]), base: text(node["targetBranch"]), head: text(node["diffHeadSha"]),
                checks: checks.flatMap { status in
                    // Neither good nor bad news.
                    if ["CANCELED", "CANCELING", "SKIPPED", "MANUAL"].contains(status) { return nil }
                    return ["SUCCESS": .passed, "FAILED": .failed][status] ?? .running
                },
                // `approved` is also true when nobody had to approve.
                isApproved: node["approved"] as? Bool == true && !nodes(node["approvedBy"]).isEmpty,
                hasConflicts: node["conflicts"] as? Bool == true,
                updatedAt: date(node["updatedAt"]), mergedAt: date(node["mergedAt"]))
        }
    }

    private static func nodes(_ list: Any?) -> [[String: Any]] { (list as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] }
    private static func text(_ value: Any?) -> String { value as? String ?? "" }
    /// It is opened on a click: another scheme than the web's would start any app.
    private static func page(_ value: Any?) -> String {
        let address = text(value)
        return ["http", "https"].contains(URL(string: address)?.scheme?.lowercased()) ? address : ""
    }
    private static func date(_ value: Any?) -> Date? { Transcript.date(value).map { Date(timeIntervalSince1970: Double($0)) } }
}

actor ShellEnvironment {
    static let shared = ShellEnvironment()
    private var environment: (date: Date, values: Task<[String: String], Never>)?

    /// An app opened from the Finder has neither the user's `PATH` nor their `GITLAB_TOKEN`: only their shell does.
    /// Kept in memory, read again now and then.
    func values() async -> [String: String] {
        if let environment, Date().timeIntervalSince(environment.date) < 3600 { return await environment.values.value }
        let task = Task { await Tool.waiting { Self.read() } }
        environment = (Date(), task)
        return await task.value
    }

    private static func read() -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        // Started from a shell already. An interactive one would also fight for the terminal.
        if own["SHLVL"] != nil { return own }
        let shell = LoginShell()
        let base = shell.environment.merging(["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        // A profile may print things of its own first.
        let mark = "moorings-environment"
        guard let result = Tool.run(shell.path, shell.arguments("printf '\(mark)\\0'; /usr/bin/env -0"), base),
              let start = result.output.range(of: mark + "\0") else { return base }
        let pairs = result.output[start.upperBound...].split(separator: "\0").compactMap { (line: Substring) -> (String, String)? in
            guard let equal = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<equal]), String(line[line.index(after: equal)...]))
        }
        return base.merging(pairs) { $1 }
    }
}

enum Tool {
    struct Result {
        var status: Int32
        var output: String
        var errors: String
    }

    /// Waiting for a process holds a thread: `work` gets one that is not among the few that Swift tasks share.
    static func waiting<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }

    /// To cancel once the process has ended.
    static func stop(_ process: Process, after timeout: TimeInterval) -> DispatchWorkItem {
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        return timer
    }

    /// Nil when it cannot start, or takes too long: a network that hangs must not hold a thread for ever.
    static func run(_ path: String, _ arguments: [String], _ environment: [String: String], timeout: TimeInterval = 20) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment.isEmpty ? nil : environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let (output, errors) = (Pipe(), Pipe())
        (process.standardOutput, process.standardError, process.standardInput) = (output, errors, FileHandle.nullDevice)
        do { try process.run() } catch { return nil }
        let timer = stop(process, after: timeout)
        // Both at once: a full pipe that nobody reads would block the process.
        var errorData = Data()
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) { errorData = errors.fileHandleForReading.readDataToEndOfFile() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationReason == .exit else { return nil }
        return Result(
            status: process.terminationStatus, output: String(decoding: data, as: UTF8.self), errors: String(decoding: errorData, as: UTF8.self))
    }

    static func find(_ tool: String, _ environment: [String: String]) -> String? {
        (environment["PATH"] ?? "").split(separator: ":").map { $0 + "/" + tool }.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// Sends JSON requests one after the other, each once the previous one is answered, to a tool that would otherwise never end.
    /// - Returns: the answer to the last one, nil when it fails or takes too long.
    static func ask(
        _ path: String, _ arguments: [String], _ environment: [String: String], _ requests: [[String: Any]], timeout: TimeInterval = 15
    ) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let (input, output) = (Pipe(), Pipe())
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        // Writing to a tool that has just died must fail, not end Moorings.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return nil }
        let timer = stop(process, after: timeout)
        defer {
            timer.cancel()
            process.terminate()
            process.waitUntilExit()
        }
        var buffer = Data()
        var answer: [String: Any]?
        for request in requests {
            guard let line = try? JSONSerialization.data(withJSONObject: request),
                  (try? input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))) != nil else { return nil }
            answer = nil
            while answer == nil {
                while answer == nil, let end = buffer.firstIndex(of: 10) {
                    let json = try? JSONSerialization.jsonObject(with: buffer[..<end]) as? [String: Any]
                    buffer = Data(buffer[(end + 1)...])
                    if let json, json["id"] as? Int == request["id"] as? Int { answer = json }
                }
                guard answer == nil else { break }
                let data = output.fileHandleForReading.availableData
                if data.isEmpty { return nil }
                buffer += data
            }
        }
        return answer
    }
}
