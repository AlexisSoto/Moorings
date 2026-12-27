// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Moorings",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MooringsCore"),
        .executableTarget(name: "Moorings", dependencies: ["MooringsCore"]),
        .testTarget(name: "MooringsCoreTests", dependencies: ["MooringsCore"])
    ]
)
