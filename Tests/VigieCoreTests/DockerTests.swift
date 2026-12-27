import XCTest
@testable import VigieCore

final class DockerTests: XCTestCase {
    func testOnlyComposeContainersAndPublishedPortsCount() {
        let list = [
            "a1\t127.0.0.1:5433->5432/tcp, [::]:5433->5432/tcp\tpostgres\t/p/app/infra",
            "b2\t0.0.0.0:8000-8002->8000-8002/tcp, 9000/tcp, 0.0.0.0:53->53/udp\tapi\t/p/app",
            "c3\t\tworker\t/p/app",
            "d4\t127.0.0.1:6343->6333/tcp\t\t",
            "nonsense"
        ].joined(separator: "\n")
        let containers = Docker.parse(list + "\n")
        XCTAssertEqual(containers.map(\.name), ["api", "postgres", "worker"])
        XCTAssertEqual(containers.map(\.ports), [[8000, 8001, 8002], [5433], []])
        XCTAssertEqual(containers.map(\.folder), ["/p/app", "/p/app/infra", "/p/app"])
        XCTAssertEqual(Docker.parse(""), [])
    }

    func testAContainerItsCommandShowsIsNotShownTwice() {
        let container = Container(id: "a", name: "db", folder: "/p/app", ports: [5432])
        let command = DevServer(root: Proc(pid: 9, ppid: 1, path: "/bin/docker", cwd: "/p/app"), ports: [5432], origin: .vigie)
        XCTAssertTrue(container.isBehind([command]))
        XCTAssertFalse(container.isBehind([]))
        XCTAssertFalse(Container(id: "b", name: "w", folder: "/p/app", ports: []).isBehind([command]))
    }
}
