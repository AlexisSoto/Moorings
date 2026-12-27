import Foundation

/// How a repository is run, guessed from the files its tools leave at its root.
struct Recipe {
    var command: String
    var install: String?
    /// Set when the server insists on it, so that two worktrees cannot run at once.
    var port: Int?
    var ports: [Int]?

    /// Frameworks that serve the app themselves. Looked at before `package.json`, which there only builds the assets.
    static func framework(in root: String) -> Recipe? {
        let has = has(in: root)
        let assets = has("package.json") ? PackageManager(root: root).install(root: root) : nil
        let both = { (own: String?) in
            let steps = [own, assets].compactMap { $0 }
            return steps.isEmpty ? nil : steps.joined(separator: " && ")
        }

        if has("Gemfile"), has("bin/rails") {
            return Recipe(command: has("bin/dev") ? "bin/dev" : "bin/rails server", install: both("bundle install"), port: 3000)
        }
        if has("artisan"), has("composer.json") {
            let scripts = Support.json(root + "/composer.json")?["scripts"] as? [String: Any]
            return Recipe(command: scripts?["dev"] != nil ? "composer run dev" : "php artisan serve", install: both("composer install"))
        }
        if has("manage.py") {
            let (python, install) = python(in: root)
            return Recipe(command: python + " manage.py runserver", install: both(install), port: 8000)
        }
        if let mix = text(root + "/mix.exs"), mix.contains(":phoenix") {
            return Recipe(command: "mix phx.server", install: both("mix deps.get"), port: 4000)
        }
        return nil
    }

    /// Task runners, whose names for a dev server are only a habit.
    static func tasks(in root: String) -> Recipe? {
        func task(in files: [String], _ pattern: (String) -> String) -> String? {
            guard let text = files.lazy.compactMap({ text(root + "/" + $0) }).first else { return nil }
            return names.first { text.range(of: "(?m)" + pattern($0), options: .regularExpression) != nil }
        }
        let has = has(in: root)
        if has("Procfile.dev") { return Recipe(command: "foreman start -f Procfile.dev") }
        if let tasks = ["deno.json", "deno.jsonc"].lazy.compactMap({ Support.json(root + "/" + $0)?["tasks"] as? [String: Any] }).first,
           let name = names.first(where: { tasks[$0] != nil }) { return Recipe(command: "deno task " + name) }
        if let name = task(in: ["justfile", ".justfile"], { "^@?\($0)(?=[ :])[^:\\n]*:(?!=)" }) { return Recipe(command: "just " + name) }
        if let tasks = ["Taskfile.yml", "Taskfile.yaml"].lazy.compactMap({ text(root + "/" + $0) }).first.map(taskfile),
           let name = names.first(where: tasks.contains) { return Recipe(command: "task " + name) }
        if let name = task(in: ["GNUmakefile", "Makefile"], { "^\($0)\\s*:(?!=)" }) { return Recipe(command: "make " + name) }
        if has("Procfile") { return Recipe(command: "foreman start") }
        return nil
    }

    /// Names of the tasks: the keys right below `tasks:`.
    private static func taskfile(_ text: String) -> Set<String> {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let tasks = lines.drop { !$0.hasPrefix("tasks:") }.dropFirst().prefix { $0.hasPrefix(" ") }
        let indent = tasks.first?.prefix { $0 == " " } ?? ""
        return Set(tasks.filter { $0.hasPrefix(indent) }.compactMap { $0.dropFirst(indent.count).split(separator: ":").first.map(String.init) })
    }

    static let names = ["dev", "start", "serve"]

    /// The interpreter that has the project's packages, and what installs them.
    private static func python(in root: String) -> (command: String, install: String?) {
        let has = has(in: root)
        if has("uv.lock") { return ("uv run python", "uv sync") }
        if has("poetry.lock") { return ("poetry run python", "poetry install") }
        if has("Pipfile") { return ("pipenv run python", "pipenv install --dev") }
        guard has("requirements.txt") else { return ("python3", nil) }
        let folder = !has(".venv") && has("venv/bin/python") ? "venv" : ".venv"
        return ("\(folder)/bin/python", "python3 -m venv \(folder) && \(folder)/bin/pip install -r requirements.txt")
    }

    private static func has(in root: String) -> (String) -> Bool {
        { FileManager.default.fileExists(atPath: root + "/" + $0) }
    }

    private static func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
}
