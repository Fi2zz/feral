// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeepSeekTools",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "DeepSeekTools", targets: ["DeepSeekTools"])],
    targets: [
        .target(name: "DeepSeekTools", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "DeepSeekToolsTests",
            dependencies: ["DeepSeekTools"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
