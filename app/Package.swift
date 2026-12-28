// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThinkU",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "ThinkUKit"),
        .executableTarget(name: "ThinkU", dependencies: ["ThinkUKit"]),
        .testTarget(name: "ThinkUTests", dependencies: ["ThinkU", "ThinkUKit"]),
        .testTarget(name: "ThinkUKitTests", dependencies: ["ThinkUKit"]),
    ]
)
