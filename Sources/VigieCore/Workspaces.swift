import Foundation

/// Packages of a monorepo, where its package manager looks for them.
enum Workspaces {
    /// Relative to `root`, sorted. Without a list, the usual `apps/*`.
    static func folders(in root: String) -> [String] {
        let patterns = patterns(in: root)
        let split = { (pattern: String) in pattern.split(separator: "/").map(String.init).filter { $0 != "." } }
        let excluded = patterns.filter { $0.hasPrefix("!") }.map { split(String($0.dropFirst())) }
        let included = patterns.filter { !$0.hasPrefix("!") }.map(split)
        // One that leaves the repository belongs to another project.
        let found = (included.isEmpty ? [["apps", "*"]] : included).filter { !$0.contains("..") }
            .flatMap { expand($0[...], from: [], in: root) }
        return Set(found.filter { path in !path.isEmpty && !excluded.contains { matches(path[...], $0[...]) } })
            .map { $0.joined(separator: "/") }.sorted()
    }

    static func patterns(in root: String) -> [String] {
        if let text = try? String(contentsOfFile: root + "/pnpm-workspace.yaml", encoding: .utf8) { return packages(yaml: text) }
        let declared = Support.json(root + "/package.json")?["workspaces"]
        return declared as? [String] ?? (declared as? [String: Any])?["packages"] as? [String] ?? []
    }

    /// The `packages` list only, on one line or several: not worth a YAML parser.
    static func packages(yaml: String) -> [String] {
        let lines = yaml.components(separatedBy: .newlines).map { $0.replacing(#/(^|\s)#.*/#, with: "") }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("packages:") }) else { return [] }
        let rest = [String(lines[start].dropFirst("packages:".count))] + lines[(start + 1)...]
        func clean(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: " \t'\"")) }
        if clean(rest[0]).hasPrefix("[") {
            return rest.joined(separator: " ").prefix { $0 != "]" }.drop { $0 != "[" }.dropFirst()
                .split(separator: ",").map { clean($0) }.filter { !$0.isEmpty }
        }
        return rest.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .prefix { $0.hasPrefix("-") }.map { clean($0.dropFirst()) }.filter { !$0.isEmpty }
    }

    private static func expand(_ pattern: ArraySlice<String>, from path: [String], in root: String) -> [[String]] {
        guard let first = pattern.first else { return [path] }
        // Far enough for any layout, and never a whole disk.
        guard path.count < 6 else { return [] }
        let folder = ([root] + path).joined(separator: "/")
        if first == "**" {
            return expand(pattern.dropFirst(), from: path, in: root)
                + children(of: folder).flatMap { expand(pattern, from: path + [$0], in: root) }
        }
        let names = first.contains(where: "*?[".contains) ? children(of: folder).filter { fnmatch(first, $0, 0) == 0 } : [first]
        return names.flatMap { expand(pattern.dropFirst(), from: path + [$0], in: root) }
    }

    private static func matches(_ path: ArraySlice<String>, _ pattern: ArraySlice<String>) -> Bool {
        guard let first = pattern.first else { return path.isEmpty }
        if first == "**" { return matches(path, pattern.dropFirst()) || !path.isEmpty && matches(path.dropFirst(), pattern) }
        return path.first.map { fnmatch(first, $0, 0) == 0 } == true && matches(path.dropFirst(), pattern.dropFirst())
    }

    /// Real folders only: a link could lead back above.
    private static func children(of folder: String) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent).filter { $0 != "node_modules" }
    }

    /// Whether the script only rebuilds files as they change: that is a library, nothing to open or to launch on its own.
    static func onlyBuilds(_ name: String, among scripts: [String: String], depth: Int = 0) -> Bool {
        // `tsup --watch --onSuccess "node dist"` runs what it builds.
        guard depth < 4, let script = scripts[name], !script.contains("onSuccess") else { return false }
        let parts = script.split(whereSeparator: "&|;".contains).map { words(of: String($0)) }.filter { !$0.isEmpty }
        return !parts.isEmpty && parts.allSatisfy { words in
            if let called = called(by: words, among: scripts) {
                return !called.isEmpty && called.allSatisfy { onlyBuilds($0, among: scripts, depth: depth + 1) }
            }
            switch words[0] {
            case "tsc", "tsup", "tsdown", "rollup", "unbuild", "swc", "babel", "microbundle", "ng-packagr", "tailwindcss", "sass",
                 "postcss", "graphql-codegen", "rm", "rimraf", "mkdir", "cp", "echo": return true
            case "esbuild", "webpack": return !words.contains { $0.contains("serve") }
            case "vite", "bun": return words.dropFirst().first == "build"
            default: return false
            }
        }
    }

    /// Without what comes before the tool itself: `NODE_ENV=x npx tsc`.
    private static func words(of command: String) -> [String] {
        let words = command.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        return Array(words.drop { ["cross-env", "npx", "pnpx", "bunx"].contains($0) || $0.contains(#/^\w+=/#) })
    }

    /// Scripts run by `pnpm run build` or `pnpm run "/^dev:.*/"`; nil when it is no such command.
    private static func called(by words: [String], among scripts: [String: String]) -> [String]? {
        guard ["npm", "pnpm", "yarn", "bun"].contains(words[0]), words.count > 1 else { return nil }
        guard let name = words.dropFirst().first(where: { $0 != "run" && !$0.hasPrefix("-") }) else { return nil }
        guard name.hasPrefix("/"), name.hasSuffix("/"), name.count > 2 else { return scripts[name] == nil ? nil : [name] }
        guard let pattern = try? Regex(String(name.dropFirst().dropLast())) else { return nil }
        return scripts.keys.filter { $0.contains(pattern) }
    }
}
