// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ek-cli",
    platforms: [
        .macOS("15.0")
    ],
    products: [
        // A module name cannot hold a hyphen, so the targets are named `ekcli`.
        .executable(name: "ek-cli", targets: ["ekcli"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "ekcliCore",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Sources/ekcliCore"
        ),
        .executableTarget(
            name: "ekcli",
            dependencies: [
                "ekcliCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "MCP", package: "swift-sdk"),
            ],
            path: "Sources/ekcli",
            // Info.plist goes into the binary: when an MCP client such as Claude Desktop starts ek-cli as its
            // own subject for privacy permissions, macOS shows the Calendar and Reminders prompts only if
            // ek-cli carries the usage descriptions.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Info.plist",
                ])
            ]
        ),
        .testTarget(
            name: "ekcliTests",
            dependencies: [
                "ekcli",
                "ekcliCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
    ]
)
