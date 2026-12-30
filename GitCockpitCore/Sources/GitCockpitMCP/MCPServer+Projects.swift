//
//  MCPServer+Projects.swift
//  GitCockpitMCP
//
//  Tools for removing projects, the ignore list and locations.
//

import Foundation
import GitCockpitCore

extension MCPServer {
    private static var locationProperty: [String: Any] {
        ["type": "string", "description": "Location id or path (list_locations)."]
    }

    static var projectTools: [Tool] { [
        Tool(
            name: "remove_project",
            title: "Remove project",
            description: """
                Removes a project from Git Cockpit. 'files' says what happens to the clone: 'keep' leaves the folder \
                and puts it on the ignore list, so scans skip it; 'trash' moves it to the Trash. If the folder no \
                longer exists, only the project goes. Refused, with the reasons, if the project has cards, notes, \
                agent entries or references, or if 'trash' would lose uncommitted or unpushed work. Ask the user \
                before you call it, and again before you use 'force'. A project of a GitHub repository the user has \
                access to comes back empty when the app loads the repositories from GitHub.
                """,
            properties: [
                "project": projectProperty,
                "files": ["type": "string", "enum": ProjectFiles.allCases.map(\.rawValue)],
                "force": ["type": "boolean", "description": "Remove it despite the reasons. Defaults to false."]
            ],
            required: ["project", "files"],
            destructive: true
        ),
        Tool(
            name: "list_ignored_paths",
            title: "List ignored repositories",
            description: "Lists the clones that scans skip because their project was removed and the folder kept.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "unignore_path",
            title: "Stop ignoring a repository",
            description: "Takes a path off the ignore list. The next scan of its location adds the project again.",
            properties: ["path": ["type": "string"]],
            required: ["path"]
        ),
        Tool(
            name: "list_locations",
            title: "List locations",
            description: "Lists the folders that are scanned for repositories: id, path, number of projects, whether it exists.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "add_location",
            title: "Add location",
            description: "Adds a folder that is scanned for repositories and registers the ones in it.",
            properties: ["path": ["type": "string"]],
            required: ["path"]
        ),
        Tool(
            name: "remove_location",
            title: "Remove location",
            description: """
                Stops scanning a folder. No files are touched. Projects in it that have cards, notes, tags or other \
                content stay; empty ones disappear at the app's next scan.
                """,
            properties: ["location": locationProperty],
            required: ["location"]
        ),
        Tool(
            name: "move_location",
            title: "Move location",
            description: """
                Moves the whole folder of a location on disk into another folder and points the location and all \
                projects in it to the new place; boards, notes and tags stay. Ask the user first: other programs \
                may still use the old path.
                """,
            properties: [
                "location": locationProperty,
                "folder": ["type": "string", "description": "Existing folder to move it into."],
                "name": ["type": "string", "description": "New folder name. Defaults to the current one."]
            ],
            required: ["location", "folder"]
        )
    ] }

    func runProjectTool(_ name: String, _ arguments: Arguments) throws -> String {
        switch name {
        case "remove_project":
            let project = try store.findRepository(try arguments.requiredString("project"))
            guard let files = ProjectFiles(rawValue: try arguments.requiredString("files")) else {
                throw CockpitError.invalidInput("'files' must be 'keep' or 'trash'.")
            }
            return try encode(try store.removeProject(id: project.id, files: files, force: arguments.bool("force") ?? false))

        case "list_ignored_paths":
            return try encode(try store.ignoredPaths())

        case "unignore_path":
            let path = try arguments.requiredString("path")
            try store.unignorePath(path)
            return "No longer ignoring \(path)."

        case "list_locations":
            return try encode(try store.locations())

        case "add_location":
            return try encode(try store.addLocation(at: try arguments.requiredString("path")))

        case "remove_location":
            let location = try store.findLocation(try location(arguments))
            try store.removeSearchPath(id: location.id)
            return "Removed location \(location.path). Its files are untouched."

        case "move_location":
            return try encode(try store.moveLocation(
                id: try store.findLocation(try location(arguments)).id,
                into: try arguments.requiredString("folder"), name: arguments.string("name")
            ))

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }

    /// Accepts the id as a number, too.
    private func location(_ arguments: Arguments) throws -> String {
        try arguments.string("location") ?? arguments.int("location").map { String($0) }
            ?? arguments.requiredString("location")
    }
}
