import Foundation

/// A window of VS Code. The Claude Code extension notes the folders of each one in a file named after the port it listens on.
public struct EditorWindow: Hashable, Sendable {
    public var folders: [String]

    /// The one an agent runs in.
    public static func of(
        _ agent: LiveSession, in snapshot: ProcessSnapshot, locks: String = NSHomeDirectory() + "/.claude/ide"
    ) -> EditorWindow? {
        let windows = ((try? FileManager.default.contentsOfDirectory(atPath: locks)) ?? []).compactMap { name -> (port: Int, folders: [String])? in
            guard name.hasSuffix(".lock"), let port = Int(name.dropLast(5)),
                  let folders = json(locks + "/" + name)?["workspaceFolders"] as? [String], !folders.isEmpty else { return nil }
            return (port, folders)
        }
        // An agent in a tab is a child of the process of its window.
        let parents = Set(snapshot.ancestors(of: agent.pid))
        let own = Set(parents.flatMap { snapshot.procs[$0]?.ports ?? [] })
        if let window = windows.first(where: { own.contains($0.port) }) { return EditorWindow(folders: window.folders) }
        // The terminals of all windows share one: the folder decides. Files of closed windows, or of another editor, are left out.
        let open = Set(snapshot.procs.values.filter { parents.contains($0.ppid) }.flatMap(\.ports))
        let cwd = Paths.real(agent.cwd)
        return windows.filter { open.contains($0.port) }
            .flatMap { window in window.folders.map { (folder: Paths.real($0), window: window) } }
            .filter { Paths.contains($0.folder, cwd) }
            .max { $0.folder.count < $1.folder.count }
            .map { EditorWindow(folders: $0.window.folders) }
    }

    /// What to open to bring it back: its folder, or its `.code-workspace` file. Opening a folder of a workspace would
    /// make a new window. Nil when that file is not found.
    public func path(
        storage: String = NSHomeDirectory() + "/Library/Application Support/Code/User/workspaceStorage"
    ) -> String? {
        let wanted = Set(folders.map(Paths.real))
        func lastUse(_ entry: String) -> Date {
            let attributes = try? FileManager.default.attributesOfItem(atPath: "\(storage)/\(entry)/state.vscdb")
            return attributes?[.modificationDate] as? Date ?? .distantPast
        }
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: storage)) ?? []).map { ($0, lastUse($0)) }
        // The same folders may have been opened in several ways.
        for (entry, _) in entries.sorted(by: { $0.1 > $1.1 }) {
            guard let known = Self.json("\(storage)/\(entry)/workspace.json"),
                  let address = (known["folder"] ?? known["workspace"]) as? String,
                  let url = URL(string: address), url.isFileURL else { continue }
            let folders = known["folder"] != nil ? [url.path] : Self.folders(ofWorkspace: url.path)
            if Set(folders.map(Paths.real)) == wanted { return url.path }
        }
        return folders.count == 1 ? folders[0] : nil
    }

    private static func folders(ofWorkspace file: String) -> [String] {
        let parent = URL(fileURLWithPath: file).deletingLastPathComponent()
        return (json(file)?["folders"] as? [[String: Any]] ?? []).compactMap { folder in
            if let path = folder["path"] as? String { return URL(fileURLWithPath: path, relativeTo: parent).standardizedFileURL.path }
            return (folder["uri"] as? String).flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0.path : nil }
        }
    }

    /// People write comments in workspace files.
    private static func json(_ path: String) -> [String: Any]? {
        FileManager.default.contents(atPath: path)
            .flatMap { try? JSONSerialization.jsonObject(with: $0, options: .json5Allowed) } as? [String: Any]
    }
}
