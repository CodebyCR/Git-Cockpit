//
//  MCPServer+DerivedData.swift
//  GitCockpitMCP
//
//  Tools for build output that takes up space.
//

import Foundation
import GitCockpitCore

extension MCPServer {
    static var derivedDataTools: [Tool] { [
        Tool(
            name: "find_derived_data",
            title: "Find DerivedData",
            description: """
                Lists Xcode's DerivedData folders in the locations and in ~/Library/Developer/Xcode/DerivedData, \
                largest first: size, last change, the project they belong to, 'is_orphan' if that no longer \
                exists, and 'in_use_by' (programs with open files in it). Measuring large folders takes a while.
                """,
            properties: [
                "include_xcode_folder": ["type": "boolean", "description": "Defaults to true."],
                "include_build_folders": [
                    "type": "boolean",
                    "description": "Also list .build and DerivedData inside the repositories. Defaults to false."
                ]
            ],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "delete_derived_data",
            title: "Delete DerivedData",
            description: """
                Moves folders from find_derived_data to the Trash. Ask the user first. Other folders are refused, \
                and so are folders in use unless 'force' is true.
                """,
            properties: [
                "paths": ["type": "array", "items": ["type": "string"]],
                "trash": ["type": "boolean", "description": "Defaults to true. false deletes for good."],
                "force": ["type": "boolean", "description": "Delete folders that a program has open, too."]
            ],
            required: ["paths"],
            destructive: true
        )
    ] }

    func runDerivedDataTool(_ name: String, _ arguments: Arguments) async throws -> String {
        switch name {
        case "find_derived_data":
            return try encode(try await store.derivedDataFolders(
                xcodeFolder: arguments.bool("include_xcode_folder") ?? true ? CockpitStore.xcodeDerivedDataFolder : nil,
                includeBuildFolders: arguments.bool("include_build_folders") ?? false
            ))

        case "delete_derived_data":
            let paths = arguments.stringArray("paths")
            guard !paths.isEmpty else { throw CockpitError.invalidInput("'paths' must name the folders to delete.") }
            return try encode(try await store.deleteDerivedData(
                paths, trash: arguments.bool("trash") ?? true, force: arguments.bool("force") ?? false
            ))

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }
}
