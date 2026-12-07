// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SideCue",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SideCue", targets: ["SideCue"])],
    targets: [
        .executableTarget(name: "SideCue"),
        .testTarget(name: "SideCueTests", dependencies: ["SideCue"])
    ]
)
