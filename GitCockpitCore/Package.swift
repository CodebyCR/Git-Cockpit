// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GitCockpitCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GitCockpitCore", targets: ["GitCockpitCore"]),
        .executable(name: "gitcockpit", targets: ["gitcockpit"]),
        .executable(name: "gitcockpit-mcp", targets: ["gitcockpit-mcp"])
    ],
    dependencies: [
        // Language breakdown, lines of code, growth history (`project-info`).
        .package(url: "https://github.com/CodebyCR/Project-Info.git", branch: "main"),
        // FSEvents-based folder watching: database changes from the CLI/MCP and repositories cloned
        // into a location show up without polling. Switch to `from: "2.0.0"` once it is tagged.
        .package(url: "https://github.com/CodebyCR/Swift-Hotfolder.git", branch: "fsevents"),
        // GitHub's Markdown parser (cmark-gfm) for READMEs: tables, task lists, autolinks, raw HTML.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", branch: "gfm")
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
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Model Context Protocol server (JSON-RPC 2.0) on top of the store API.
        .target(name: "GitCockpitMCP", dependencies: ["GitCockpitCore"]),
        .executableTarget(name: "gitcockpit-mcp", dependencies: ["GitCockpitMCP"]),
        // Command line interface: list, add, clone, duplicates, search, stats, mcp.
        .executableTarget(name: "gitcockpit", dependencies: ["GitCockpitCore", "GitCockpitMCP"]),
        .testTarget(
            name: "GitCockpitCoreTests",
            dependencies: ["GitCockpitCore", "GitCockpitMCP"]
        )
    ],
    swiftLanguageModes: [.v6]
)
