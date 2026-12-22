// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "BubbleZip",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "BubbleZip", targets: ["BubbleZip"]),
        .executable(name: "BubbleZipHelper", targets: ["BubbleZipHelper"]),
        .executable(name: "bubblezip-mcp", targets: ["BubbleZipMCP"]),
        .library(name: "BubbleZipCore", targets: ["BubbleZipCore"]),
    ],
    targets: [
        .target(
            name: "BubbleZipCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "BubbleZip",
            dependencies: ["BubbleZipCore"],
            exclude: ["Localization"], // copied into the app bundle by scripts/app/build-app.sh
            resources: [.copy("Resources/Icons"), .copy("Resources/Support")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "BubbleZipHelper",
            dependencies: ["BubbleZipCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "BubbleZipMCP",
            dependencies: ["BubbleZipCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BubbleZipCoreTests",
            dependencies: ["BubbleZipCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BubbleZipTests",
            dependencies: ["BubbleZip", "BubbleZipCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
