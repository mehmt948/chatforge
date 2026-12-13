// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChatForge",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ChatForge",
            path: "Sources/ChatForge",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "ChatForgeTests",
            dependencies: ["ChatForge"],
            path: "Tests/ChatForgeTests"
        ),
    ]
)
