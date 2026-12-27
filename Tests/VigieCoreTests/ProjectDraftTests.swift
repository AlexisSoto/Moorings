import XCTest
@testable import VigieCore

final class ProjectDraftTests: XCTestCase {
    private let project: Project = {
        var project = Project(
            name: "App", path: "~/p/app", command: "npm run dev", port: 5173, url: "https://app.test:{port}",
            links: [".env"], install: "npm ci")
        project.ports = [3000, 3001]
        return project
    }()

    func testUntouchedDraftChangesNothing() {
        XCTAssertEqual(ProjectDraft(project).applied(to: project), project)
        let bare = Project(name: "a", path: "/a", command: "x")
        XCTAssertEqual(ProjectDraft(bare).applied(to: bare), bare)
    }

    func testEmptyFieldsAreRemoved() throws {
        var draft = ProjectDraft(project)
        draft.install = " "
        draft.url = ""
        draft.ports = ""
        draft.links = []
        draft.isExclusive = false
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
        check({ $0.port = "" }, \.portError)
        check({ $0.port = "70000" }, \.portError)
        check({ $0.ports = "3000, abc" }, \.portsError)
        check({ $0.url = "localhost:3000" }, \.urlError)
    }

    func testPortsAcceptSpacesAndCommas() {
        var draft = ProjectDraft(project)
        draft.ports = "3000 4000,5000"
        XCTAssertEqual(draft.applied(to: project)?.ports, [3000, 4000, 5000])
    }
}
