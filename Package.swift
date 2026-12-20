// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DevHarbor",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DevHarbor", targets: ["DevHarbor"])],
    targets: [
        .target(name: "HarborCore"),
        .executableTarget(name: "DevHarbor", dependencies: ["HarborCore"]),
        .testTarget(name: "DevHarborTests", dependencies: ["DevHarbor", "HarborCore"]),
        .testTarget(name: "HarborCoreTests", dependencies: ["HarborCore"])
    ]
)
