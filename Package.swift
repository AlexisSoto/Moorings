// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Vigie",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "VigieCore"),
        .executableTarget(name: "Vigie", dependencies: ["VigieCore"]),
        .testTarget(name: "VigieCoreTests", dependencies: ["VigieCore"])
    ]
)
