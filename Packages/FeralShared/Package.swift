// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "FeralShared",
    platforms: [
        .iOS("26.0"),
    ],
    products: [
        .library(name: "FeralSharedCore", targets: ["FeralSharedCore"]),
        .library(name: "FeralSharedVoice", targets: ["FeralSharedVoice"]),
        .library(name: "FeralSharedUI", targets: ["FeralSharedUI"]),
    ],
    dependencies: [
        .package(path: "../StreamTTSCore"),
        .package(path: "../ConversationKit"),
        .package(url: "ssh://git@github.com/Fi2zz/deepseek_tools.git", exact: "1.0.0"),
        .package(url: "ssh://git@github.com/gonzalezreal/swift-markdown-ui.git", exact: "2.4.1"),
        .package(url: "ssh://git@github.com/elai950/AlertToast.git", exact: "1.3.9"),
    ],
    targets: [
        .target(
            name: "FeralSharedCore",
            path: "Sources/FeralSharedCore"
        ),
        .target(
            name: "FeralSharedVoice",
            dependencies: [
                "FeralSharedCore",
                .product(name: "DeepSeekTools", package: "deepseek_tools"),
                .product(name: "StreamTTSCore", package: "StreamTTSCore"),
            ],
            path: "Sources/FeralSharedVoice"
        ),
        .target(
            name: "FeralSharedUI",
            dependencies: [
                "FeralSharedCore",
                "FeralSharedVoice",
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "ConversationKit", package: "ConversationKit"),
                .product(name: "AlertToast", package: "AlertToast"),
            ],
            path: "Sources/FeralSharedUI"
        ),
    ]
)
