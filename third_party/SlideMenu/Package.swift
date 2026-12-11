// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "SlideMenu",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "SlideMenu",
            targets: ["SlideMenu"]
        )
    ],
    targets: [
        .target(
            name: "SlideMenu"
        )
    ]
)
