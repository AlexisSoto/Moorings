import XCTest
@testable import MooringsCore

final class ProjectDraftTests: XCTestCase {
    private let project: Project = {
        var project = Project(
            name: "App", path: "~/p/app", command: "npm run dev", port: 5173, url: "https://app.test:{port}",
            links: [".env"], install: "npm ci")
        project.ports = [3000, 3001]
        project.commands = [
            .init(name: "worker", command: "npm run worker", together: true), .init(name: "db", command: "docker compose up db", port: 5432)
        ]
        return project
    }()

    func testUntouchedDraftChangesNothing() {
        XCTAssertEqual(ProjectDraft(project).applied(to: project), project)
        let bare = Project(name: "a", path: "/a", command: "x")
        XCTAssertEqual(ProjectDraft(bare).applied(to: bare), bare)
        var parallel = project
        (parallel.parallel, parallel.url) = (true, "http://{worktree}.localhost:{port}")
        XCTAssertEqual(ProjectDraft(parallel).applied(to: parallel), parallel)
    }

    func testEmptyFieldsAreRemoved() throws {
        var draft = ProjectDraft(project)
        draft.install = " "
        draft.url = ""
        draft.ports = ""
        draft.links = []
        draft.portUse = .free
        draft.commands = [ProjectDraft.Command()]
        let result = try XCTUnwrap(draft.applied(to: project))
        XCTAssertEqual(result, Project(name: "App", path: "~/p/app", command: "npm run dev"))
    }

    func testInvalidFieldsAreNotSaved() {
        func check(_ change: (inout ProjectDraft) -> Void, _ error: KeyPath<ProjectDraft, String?>) {
            var draft = ProjectDraft(project)
            change(&draft)
            XCTAssertNotNil(draft[keyPath: error])
            XCTAssertNil(draft.applied(to: project))
        }
        check({ $0.name = " " }, \.nameError)
        check({ $0.subfolder = "/web" }, \.subfolderError)
        check({ $0.subfolder = "../web" }, \.subfolderError)
        check({ $0.command = "" }, \.commandError)
        check({ ($0.portUse, $0.command) = (.free, "vite --port {port}") }, \.commandError)
        check({ $0.port = "" }, \.portError)
        check({ $0.port = "70000" }, \.portError)
        check({ $0.ports = "3000, abc" }, \.portsError)
        check({ $0.url = "localhost:3000" }, \.urlError)
    }

    func testCommandsNeedANameOfTheirOwn() {
        func isRefused(_ change: (inout ProjectDraft.Command) -> Void) -> Bool {
            var draft = ProjectDraft(project)
            change(&draft.commands[0])
            XCTAssertEqual(draft.isValid, draft.error(of: draft.commands[0]) == nil)
            return !draft.isValid
        }
        XCTAssertFalse(isRefused { $0.name = "mails" })
        XCTAssertFalse(isRefused { $0.port = "4000" })
        for name in ["", "a/b", "a:b", "../x", "db"] { XCTAssertTrue(isRefused { $0.name = name }, name) }
        XCTAssertTrue(isRefused { $0.command = " " })
        XCTAssertTrue(isRefused { $0.port = "0" })
    }

    func testPortsAcceptSpacesAndCommas() {
        var draft = ProjectDraft(project)
        draft.ports = "3000 4000,5000"
        XCTAssertEqual(draft.applied(to: project)?.ports, [3000, 4000, 5000])
    }
}
