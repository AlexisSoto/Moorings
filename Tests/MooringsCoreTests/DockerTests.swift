import XCTest
@testable import MooringsCore

final class DockerTests: XCTestCase {
    func testOnlyComposeContainersAndPublishedPortsCount() {
        let id = { (start: String) in start.padding(toLength: 64, withPad: "0", startingAt: 0) }
        let list = [
            "\(id("a1"))\t127.0.0.1:5433->5432/tcp, [::]:5433->5432/tcp\tpostgres\t/p/app/infra",
            "\(id("b2"))\t0.0.0.0:8000-8002->8000-8002/tcp, 9000/tcp, 0.0.0.0:53->53/udp\tapi\t/p/app",
            "\(id("c3"))\t\tworker\t/p/app",
            "\(id("d4"))\t127.0.0.1:6343->6333/tcp\t\t",
            "nonsense",
            "--time=0\t\tforged by a label\t/p/app",
            "cafe\t\tname of another container\t/p/app"
        ].joined(separator: "\n")
        let containers = Docker.parse(list + "\n")
        XCTAssertEqual(containers.map(\.name), ["api", "postgres", "worker"])
        XCTAssertEqual(containers.map(\.ports), [[8000, 8001, 8002], [5433], []])
        XCTAssertEqual(containers.map(\.folder), ["/p/app", "/p/app/infra", "/p/app"])
        XCTAssertEqual(Docker.parse(""), [])
    }

    func testAContainerItsCommandShowsIsNotShownTwice() {
        let container = Container(id: "a", name: "db", folder: "/p/app", ports: [5432])
        var command = DevServer(root: Proc(pid: 9, ppid: 1, path: "/bin/docker", cwd: "/p/app"), ports: [5432], origin: .moorings)
        command.worktree = "/p/app"
        func names(_ containers: [Container], _ servers: [DevServer]) -> [String: [String]] {
            Container.byFolder(containers, folders: ["/p/app", "/p/app/back"], besides: servers).mapValues { $0.map(\.name) }
        }
        XCTAssertEqual(names([container], [command]), [:])
        XCTAssertEqual(names([container], []), ["/p/app": ["db"]])
        XCTAssertEqual(names([Container(id: "b", name: "w", folder: "/p/app", ports: [])], [command]), ["/p/app": ["w"]])
        // The deepest folder wins; one of no project is nobody's.
        XCTAssertEqual(names([Container(id: "c", name: "api", folder: "/p/app/back/infra", ports: []),
                              Container(id: "d", name: "x", folder: "/p/other", ports: [])], []), ["/p/app/back": ["api"]])
    }
}
