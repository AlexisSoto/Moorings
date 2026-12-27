import XCTest
@testable import VigieCore

final class RecipeTests: XCTestCase {
    private var folder = ""

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("recipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        folder = Paths.real(temporary.path)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    /// Command, install and port guessed for a repository made of `files`.
    private func guess(_ files: [String: String]) throws -> [String?] {
        let root = folder + "/" + UUID().uuidString
        for (path, text) in files {
            let url = URL(fileURLWithPath: root + "/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        guard let project = Discovery.project(at: root) else { return [] }
        return [project.command, project.install, project.port.map(String.init)]
    }

    func testFrameworksComeBeforeTheirAssets() throws {
        let assets = ["package.json": #"{"scripts":{"dev":"vite"}}"#, "yarn.lock": ""]
        func with(_ files: [String: String]) -> [String: String] { files.merging(assets) { $1 } }

        XCTAssertEqual(try guess(with(["Gemfile": "", "bin/rails": "", "bin/dev": ""])),
                       ["bin/dev", "bundle install && yarn install --frozen-lockfile", "3000"])
        XCTAssertEqual(try guess(["Gemfile": "", "bin/rails": ""]), ["bin/rails server", "bundle install", "3000"])
        XCTAssertEqual(try guess(with(["artisan": "", "composer.json": #"{"scripts":{"dev":["x"]}}"#])),
                       ["composer run dev", "composer install && yarn install --frozen-lockfile", nil])
        XCTAssertEqual(try guess(["artisan": "", "composer.json": "{}"]), ["php artisan serve", "composer install", nil])
        XCTAssertEqual(try guess(["mix.exs": "{:phoenix, \"~> 1.7\"}"]), ["mix phx.server", "mix deps.get", "4000"])
        XCTAssertEqual(try guess(["mix.exs": "{:jason, \"~> 1.4\"}"]), [])
    }

    func testDjangoRunsWithTheProjectsPython() throws {
        XCTAssertEqual(try guess(["manage.py": ""]), ["python3 manage.py runserver", nil, "8000"])
        XCTAssertEqual(try guess(["manage.py": "", "uv.lock": "", "requirements.txt": ""]),
                       ["uv run python manage.py runserver", "uv sync", "8000"])
        XCTAssertEqual(try guess(["manage.py": "", "requirements.txt": ""]),
                       [".venv/bin/python manage.py runserver",
                        "python3 -m venv .venv && .venv/bin/pip install -r requirements.txt", "8000"])
        XCTAssertEqual(try guess(["manage.py": "", "requirements.txt": "", "venv/bin/python": ""]).first, "venv/bin/python manage.py runserver")
    }

    func testTaskRunners() throws {
        XCTAssertEqual(try guess(["Makefile": "DEV := 1\nstart: dev\n\tx\ndev : build\n\ty\n"]).first, "make dev")
        XCTAssertEqual(try guess(["Makefile": "dev := 1\nserver:\n\tx\n"]), [])
        XCTAssertEqual(try guess(["justfile": "dev port='3000':\n  x\n"]).first, "just dev")
        XCTAssertEqual(try guess(["justfile": "dev := 'x'\nserve:\n  x\n"]).first, "just serve")
        XCTAssertEqual(try guess(["Taskfile.yml": "version: '3'\ntasks:\n  build:\n    cmds: []\n  start:\n    cmds: []\n"]).first, "task start")
        XCTAssertEqual(try guess(["deno.jsonc": "{ // x\n \"tasks\": {\"dev\": \"deno run main.ts\"} }"]).first, "deno task dev")
        XCTAssertEqual(try guess(["Procfile.dev": "web: x", "Makefile": "dev:\n\tx"]).first, "foreman start -f Procfile.dev")
        XCTAssertEqual(try guess(["Procfile": "web: x", "Makefile": "dev:\n\tx"]).first, "make dev")
        XCTAssertEqual(try guess(["Procfile": "web: x"]).first, "foreman start")
        XCTAssertEqual(try guess(["package.json": #"{"scripts":{"start":"x"}}"#, "Makefile": "dev:\n\tx"]).first, "npm run start")
        XCTAssertEqual(try guess(["package.json": "{}", "Makefile": "dev:\n\tx"]).first, "make dev")
    }
}
