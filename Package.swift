// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Keys",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "KeysCore"),
        .executableTarget(name: "Keys", dependencies: ["KeysCore"]),
        .testTarget(name: "KeysCoreTests", dependencies: ["KeysCore"]),
    ]
)
