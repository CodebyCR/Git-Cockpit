//
//  main.swift
//  gitcockpit-mcp
//
//  Usage: gitcockpit-mcp [--db <path>]
//  Speaks MCP over stdio. Register e.g. with: claude mcp add gitcockpit -- /path/to/gitcockpit-mcp
//

import Foundation
import GitCockpitCore
import GitCockpitMCP

func log(_ message: String) {
    FileHandle.standardError.write(Data("[gitcockpit-mcp] \(message)\n".utf8))
}

var arguments = CommandLine.arguments.dropFirst()
var databaseURL = CockpitStore.defaultDatabaseURL

while let argument = arguments.popFirst() {
    switch argument {
    case "--db":
        guard let path = arguments.popFirst() else {
            log("--db needs a path")
            exit(64)
        }
        databaseURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    case "--help", "-h":
        print("""
        gitcockpit-mcp \(MCPServer.serverVersion) — MCP server for Git Cockpit (stdio)

          --db <path>   SQLite database (default: \(CockpitStore.defaultDatabaseURL.path))

        Environment:
          GITCOCKPIT_DB   alternative database path
          GITHUB_TOKEN    GitHub token (otherwise the token stored by the app is used)
        """)
        exit(0)
    default:
        log("Unknown argument \(argument)")
        exit(64)
    }
}

do {
    let store = try CockpitStore(url: databaseURL)
    log("Using database \(databaseURL.path)")
    let server = MCPServer(store: store, issues: IssueSyncService(store: store))
    await server.run()
} catch {
    log("Failed to start: \(error.localizedDescription)")
    exit(1)
}
