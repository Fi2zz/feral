// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StreamTTSCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "StreamTTSCore", targets: ["StreamTTSCore"])],
    targets: [
        .target(name: "StreamTTSCore"),
        .testTarget(name: "StreamTTSCoreTests", dependencies: ["StreamTTSCore"]),
    ]
)
