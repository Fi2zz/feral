// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "KimiKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "KimiKit", targets: ["KimiKit"])
    ],
    targets: [
        .target(name: "KimiKit"),
        .testTarget(name: "KimiKitTests", dependencies: ["KimiKit"])
    ]
)
