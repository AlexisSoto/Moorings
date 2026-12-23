// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ServerBar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ServerBarCore"),
        .executableTarget(name: "ServerBar", dependencies: ["ServerBarCore"]),
        .testTarget(name: "ServerBarCoreTests", dependencies: ["ServerBarCore"])
    ]
)
