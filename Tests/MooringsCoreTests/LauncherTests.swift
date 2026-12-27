import XCTest
@testable import MooringsCore

/// Runs real servers from a throwaway repository with two worktrees.
final class LauncherTests: XCTestCase {
    private var folder = ""
    private var worktrees: [Worktree] = []
    /// Random, so that tests can run in parallel; below the ephemeral range.
    private let port = Int.random(in: 20_000..<45_000)

    private var paths: [String] { worktrees.map(\.path) }
    private var project: Project {
        Project(name: "toy", path: folder + "/app", command: "npm run dev", port: port, links: [".env"])
    }

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("moorings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary.appendingPathComponent("app"), withIntermediateDirectories: true)
        folder = Paths.real(temporary.path)
        let app = folder + "/app"
        try #"{"scripts":{"dev":"node server.js"}}"#.write(toFile: app + "/package.json", atomically: true, encoding: .utf8)
        try "require('http').createServer((q,r)=>r.end(process.cwd())).listen(\(port),'127.0.0.1')"
            .write(toFile: app + "/server.js", atomically: true, encoding: .utf8)
        try "/.env\n".write(toFile: app + "/.gitignore", atomically: true, encoding: .utf8)
        try "A=1".write(toFile: app + "/.env", atomically: true, encoding: .utf8)
        TestGit.run(["init", "-q", "-b", "develop"], in: app)
        TestGit.commit("init", in: app)
        TestGit.run(["worktree", "add", "-q", folder + "/feat", "-b", "feat"], in: app)
        worktrees = Git.worktrees(of: app)
        XCTAssertEqual(worktrees.map(\.name), ["main", "feat"])
    }

    override func tearDown() async throws {
        for server in running() { try await Launcher.stop(server) }
        for path in paths {
            for target in [nil, "web", "docs"] {
                for file in [Launcher.logURL(for: path, target: target), Launcher.previousLogURL(for: path, target: target),
                             Launcher.exitURL(for: path, target: target)] { try? FileManager.default.removeItem(at: file) }
            }
        }
        try? FileManager.default.removeItem(atPath: folder)
    }

    private func running() -> [DevServer] {
        Detector.servers(in: .current(), worktrees: paths, scanRoots: [])
    }

    private func waitForServer() async throws -> DevServer {
        for _ in 0..<150 {
            if let server = running().first(where: { !$0.ports.isEmpty }) { return server }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LaunchError(message: "pas de serveur : " + paths.map { Launcher.lastLogLines(for: $0) }.joined())
    }

    func testWorktreesWithAPortEachRunSideBySide() async throws {
        for path in paths {
            try "require('http').createServer((q,r)=>r.end(process.cwd())).listen(process.env.PORT,'127.0.0.1')"
                .write(toFile: path + "/server.js", atomically: true, encoding: .utf8)
        }
        var project = project
        project.parallel = true
        for worktree in worktrees { _ = try await Launcher.serve(project, worktree: worktree, checkouts: paths) }
        for path in paths {
            let port = try XCTUnwrap(project.running(in: path).port)
            var body: Data?
            for _ in 0..<150 where body == nil {
                body = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)")!).0
                if body == nil { try await Task.sleep(for: .milliseconds(100)) }
            }
            XCTAssertEqual(body.map { String(decoding: $0, as: UTF8.self) }, path)
        }
        XCTAssertEqual(running().filter { !$0.ports.isEmpty }.count, 2)
    }

    func testSwitchingServesTheOtherWorktreeAndLeavesGitAlone() async throws {
        _ = try await Launcher.serve(project, worktree: worktrees[0], checkouts: paths)
        let first = try await waitForServer()
        XCTAssertEqual(first.worktree, paths[0])
        XCTAssertEqual(first.origin, .moorings)
        XCTAssertEqual(first.ports, [port])

        _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
        let second = try await waitForServer()
        XCTAssertEqual(second.worktree, paths[1])
        XCTAssertFalse(ProcessSnapshot.current().isAlive(first.root))
        let (body, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)")!)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), paths[1])

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: paths[1] + "/.env"), paths[0] + "/.env")
        XCTAssertEqual(Git.worktrees(of: paths[0]).map(\.branch), ["develop", "feat"])
        XCTAssertEqual(Git.run(["status", "--porcelain"], in: paths[1]).output, "")

        try await Launcher.stop(second)
        XCTAssertTrue(running().isEmpty)
    }

    func testFailedPreparationKeepsTheCurrentServer() async throws {
        _ = try await Launcher.serve(project, worktree: worktrees[0], checkouts: paths)
        let current = try await waitForServer()
        var broken = project
        broken.install = "exit 3"
        do {
            _ = try await Launcher.serve(broken, worktree: worktrees[1], checkouts: paths)
            XCTFail("doit échouer")
        } catch { XCTAssertTrue(error.localizedDescription.contains("code 3"), error.localizedDescription) }
        XCTAssertTrue(ProcessSnapshot.current().isAlive(current.root))
    }

    func testAppsOfOneWorktreeRunSideBySideAndMoveOneByOne() async throws {
        let web = Target(name: "web", command: "npm run dev", ports: [port])
        let docs = Target(name: "docs", command: "PORT=\(port + 1) node -e \"require('http').createServer().listen(process.env.PORT)\"", ports: [port + 1])
        _ = try await Launcher.serve(project, target: web, worktree: worktrees[0], checkouts: paths)
        _ = try await Launcher.serve(project, target: docs, worktree: worktrees[0], checkouts: paths)
        try await waitUntil { Set(self.running().filter { !$0.ports.isEmpty }.map(\.target)) == ["web", "docs"] }

        _ = try await Launcher.serve(project, target: web, worktree: worktrees[1], checkouts: paths)
        try await waitUntil { self.running().contains { $0.target == "web" && !$0.ports.isEmpty } }
        let found = running()
        XCTAssertEqual(found.first { $0.target == "web" }?.worktree, paths[1])
        XCTAssertEqual(found.first { $0.target == "docs" }?.worktree, paths[0])
    }

    func testWorkerRunsWithoutAPort() async throws {
        var project = project
        project.commands = [.init(name: "docs", command: "node -e 'setInterval(() => {}, 1000)'", together: true)]
        _ = try await Launcher.serve(project, worktree: worktrees[0], checkouts: paths)
        let main = try await waitForServer()
        let companions = Launcher.companions(of: project, in: worktrees[0], checkouts: paths)
        XCTAssertEqual(companions.map(\.name), ["docs"])
        _ = try await Launcher.serve(project, target: companions[0], worktree: worktrees[0], checkouts: paths, replaces: false)
        try await waitUntil { running().contains { $0.target == "docs" && $0.isUp && $0.ports.isEmpty } }
        XCTAssertTrue(running().contains { $0.id == main.id })
        XCTAssertEqual(Launcher.companions(of: project, in: worktrees[0], checkouts: paths), [])
        XCTAssertEqual(Launcher.withCompanions([main], of: project, among: running()).count, 2)
    }

    func testFailedInstallIsRetried() async throws {
        var project = project
        project.install = "mkdir -p node_modules && test -f ready"
        do {
            _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
            XCTFail("doit échouer")
        } catch {}
        try "".write(toFile: paths[1] + "/ready", atomically: true, encoding: .utf8)
        _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths[1] + "/node_modules"), [])
        _ = try await waitForServer()
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LaunchError(message: "délai dépassé : \(running())")
    }

    func testUnignoredLinkIsRefused() async throws {
        try "".write(toFile: paths[1] + "/.gitignore", atomically: true, encoding: .utf8)
        do {
            _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
            XCTFail("doit échouer")
        } catch { XCTAssertTrue(error.localizedDescription.contains("ignoré")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths[1] + "/.env"))
    }

    func testCrashLeavesItsExitCodeAndItsLogSurvivesARelaunch() async throws {
        var broken = project
        broken.command = "echo cassé; exit 7"
        let pid = try await Launcher.serve(broken, worktree: worktrees[0], checkouts: paths)
        let code = await Launcher.waitForExit(pid)
        XCTAssertEqual(code, 7)
        XCTAssertEqual(Launcher.lastExitCode(for: paths[0]), 7)
        XCTAssertTrue(Launcher.isFailure(7))

        _ = try await Launcher.serve(project, worktree: worktrees[0], checkouts: paths)
        let server = try await waitForServer()
        XCTAssertNil(Launcher.lastExitCode(for: paths[0]))
        XCTAssertTrue(Launcher.lastLines(of: Launcher.previousLogURL(for: paths[0])).contains("cassé"))
        XCTAssertEqual(server.publicPorts, [])
        XCTAssertGreaterThan(Usage.read(ProcessSnapshot.current().tree(of: server.root.pid)).memory, 5_000_000)

        try await Launcher.stop(server)
        XCTAssertFalse(Launcher.isFailure(Launcher.lastExitCode(for: paths[0]) ?? 0))
    }

    func testInstallThatLeavesNoFolderRunsOncePerWorktree() async throws {
        var project = project
        project.install = "echo x >> installs; bundle --version || true"
        let count = { try String(contentsOfFile: self.paths[1] + "/installs", encoding: .utf8).filter { $0 == "x" }.count }
        try "1".write(toFile: paths[1] + "/Gemfile.lock", atomically: true, encoding: .utf8)
        XCTAssertTrue(Dependencies.areMissing(project, in: paths[1]))
        for _ in 0..<2 { _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths) }
        XCTAssertEqual(try count(), 1)
        XCTAssertFalse(Dependencies.areStale(project, in: paths[1]))
        try "2".write(toFile: paths[1] + "/Gemfile.lock", atomically: true, encoding: .utf8)
        XCTAssertTrue(Dependencies.areStale(project, in: paths[1]))
        XCTAssertFalse(Dependencies.areMissing(project, in: paths[1]))

        // Removed, then made again at the same place: nothing is installed there any more.
        try await Launcher.stop(waitForServer())
        TestGit.run(["worktree", "remove", "--force", paths[1]], in: paths[0])
        try await Task.sleep(for: .milliseconds(20))
        TestGit.run(["worktree", "add", "-q", paths[1], "feat"], in: paths[0])
        XCTAssertTrue(Dependencies.areMissing(project, in: paths[1]))
    }

    func testInstallCommandTellsWhatToLookAt() throws {
        var project = project
        func isMissing(_ install: String, with folders: String...) throws -> Bool {
            project.install = install
            let root = folder + "/" + UUID().uuidString
            for folder in folders { try FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true) }
            return Dependencies.areMissing(project, in: root)
        }
        XCTAssertFalse(try isMissing("composer install", with: "vendor"))
        XCTAssertTrue(try isMissing("composer install && npm ci", with: "vendor"))
        XCTAssertFalse(try isMissing("composer install && npm ci", with: "vendor", "node_modules"))
        XCTAssertFalse(try isMissing("python3 -m venv venv && venv/bin/pip install -r requirements.txt", with: "venv"))
        XCTAssertTrue(try isMissing("make setup", with: "node_modules"))
        project.subfolder = "web"
        XCTAssertFalse(try isMissing("pnpm install", with: "web/node_modules"))
        XCTAssertTrue(try isMissing("pnpm install", with: "node_modules"))
    }

    func testRunsInTheSubfolder() async throws {
        var project = project
        project.subfolder = "it's back"
        (project.install, project.command) = ("mkdir node_modules", "npm run dev")
        for file in ["package.json", "server.js"] {
            try TestFolder.write(paths[1] + "/it's back/" + file, String(contentsOfFile: paths[1] + "/" + file, encoding: .utf8))
        }
        _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
        let server = try await waitForServer()
        XCTAssertEqual([server.worktree, server.root.cwd], [paths[1], paths[1] + "/it's back"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths[1] + "/it's back/node_modules"))
        do {
            _ = try await Launcher.serve(project, worktree: worktrees[0], checkouts: paths)
            XCTFail("lancé dans un dossier absent")
        } catch { XCTAssertTrue(error.localizedDescription.contains("it's back")) }
        XCTAssertEqual(running().count, 1, "l'autre worktree reste en place")
    }

    func testStaleDependenciesAreReinstalledOnDemand() async throws {
        var project = project
        project.install = "touch installed"
        let lockfile = paths[1] + "/package-lock.json"
        try "{}".write(toFile: lockfile, atomically: true, encoding: .utf8)
        XCTAssertFalse(Dependencies.areStale(project, in: paths[1]), "node_modules absent : installé de toute façon")
        try FileManager.default.createDirectory(atPath: paths[1] + "/node_modules", withIntermediateDirectories: true)
        XCTAssertFalse(Dependencies.areStale(project, in: paths[1]))
        func touch(_ delay: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(delay)], ofItemAtPath: lockfile)
        }
        try touch(60)
        XCTAssertTrue(Dependencies.areStale(project, in: paths[1]))

        _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths[1] + "/installed"))
        _ = try await Launcher.serve(project, worktree: worktrees[1], checkouts: paths, reinstall: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths[1] + "/installed"))
        try touch(120)
        XCTAssertFalse(Dependencies.areStale(project, in: paths[1]), "même contenu")
        try "{ }".write(toFile: lockfile, atomically: true, encoding: .utf8)
        try touch(120)
        XCTAssertTrue(Dependencies.areStale(project, in: paths[1]))
        _ = try await waitForServer()
    }

    func testUsageCountsProcessorSeconds() {
        let own = Proc(pid: getpid(), ppid: 1, path: "", cwd: "")
        func reference() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        let (before, start) = (Usage.read([own]).cpuTime, reference())
        while reference() - start < 0.3 {}
        XCTAssertEqual(Usage.read([own]).cpuTime - before, reference() - start, accuracy: 0.1)
    }

    func testSnapshotIsCheap() {
        // The best of three: a busy Mac slows any one of them.
        let times = (1...3).map { _ in
            let start = Date()
            _ = ProcessSnapshot.current()
            return Date().timeIntervalSince(start)
        }
        print("snapshot: \(times.map { Int($0 * 1000) }) ms")
        XCTAssertLessThan(times.min()!, 0.5)
    }
}
