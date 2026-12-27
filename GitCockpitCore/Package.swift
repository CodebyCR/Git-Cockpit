// swift-tools-version: 6.2
import PackageDescription

/// Warnings fail the build, like in the app target. Swift 6 language mode already checks
/// concurrency strictly (complete). The package stays nonisolated by default: it is a library
/// shared by the app, the CLI and the MCP server, and does its work off the main actor.
let strictSettings: [SwiftSetting] = [.treatAllWarnings(as: .error), .strictMemorySafety()]

let package = Package(
    name: "GitCockpitCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "GitCockpitCore", targets: ["GitCockpitCore"]),
        .executable(name: "gitcockpit", targets: ["gitcockpit"]),
        .executable(name: "gitcockpit-mcp", targets: ["gitcockpit-mcp"])
    ],
    dependencies: [
        // Language breakdown, lines of code, growth history, hotspots (`project-info`).
        .package(url: "https://github.com/CodebyCR/Project-Info.git", from: "1.1.0"),
        // FSEvents-based folder watching: database changes from the CLI/MCP and repositories cloned
        // into a location show up without polling.
        .package(url: "https://github.com/CodebyCR/Swift-Hotfolder.git", from: "2.0.0"),
        // GitHub's Markdown parser (cmark-gfm) for READMEs: tables, task lists, autolinks, raw HTML.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", branch: "gfm"),
        // The official Model Context Protocol SDK: JSON-RPC, version negotiation and stdio transport.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0")
    ],
    targets: [
        // SQLite database, the store API and the GitHub client. Shared by app and CLI.
        .target(
            name: "GitCockpitCore",
            dependencies: [
                .product(name: "Project-Info", package: "Project-Info"),
                .product(name: "Swift-Hotfolder", package: "Swift-Hotfolder"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            resources: [.copy("Readme/Resources")],
            swiftSettings: strictSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Model Context Protocol server on top of the store API, built on the official MCP SDK.
        .target(
            name: "GitCockpitMCP",
            dependencies: ["GitCockpitCore", .product(name: "MCP", package: "swift-sdk")],
            swiftSettings: strictSettings
        ),
        .executableTarget(name: "gitcockpit-mcp", dependencies: ["GitCockpitMCP"], swiftSettings: strictSettings),
        // Command line interface: list, add, clone, duplicates, search, stats, mcp.
        .executableTarget(
            name: "gitcockpit",
            dependencies: ["GitCockpitCore", "GitCockpitMCP"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "GitCockpitCoreTests",
            dependencies: ["GitCockpitCore", "GitCockpitMCP", .product(name: "MCP", package: "swift-sdk")],
            swiftSettings: strictSettings
        )
    ],
    swiftLanguageModes: [.v6]
)
