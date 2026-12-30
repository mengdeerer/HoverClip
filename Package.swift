// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HoverClip",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HoverClipCore", targets: ["HoverClipCore"]),
        .executable(name: "HoverClip", targets: ["HoverClip"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "1.15.0"),
        .package(url: "https://github.com/sindresorhus/Settings", from: "3.1.0"),
        .package(url: "https://github.com/jpsim/Yams", from: "5.1.0")
    ],
    targets: [
        .target(
            name: "HoverClipCore",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Settings", package: "Settings"),
                .product(name: "Yams", package: "Yams")
            ],
            path: "Sources/HoverClip",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "HoverClip",
            dependencies: ["HoverClipCore"],
            path: "Sources/HoverClipApp"
        ),
        .executableTarget(
            name: "HoverClipVerify",
            dependencies: ["HoverClipCore", .product(name: "Yams", package: "Yams")],
            path: "Sources/HoverClipVerify"
        ),
        .testTarget(
            name: "HoverClipTests",
            dependencies: ["HoverClipCore", .product(name: "Yams", package: "Yams")],
            path: "Tests/HoverClipTests"
        )
    ]
)
