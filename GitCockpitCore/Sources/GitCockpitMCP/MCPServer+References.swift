//
//  MCPServer+References.swift
//  GitCockpitMCP
//
//  Tools for a project's external references.
//

import Foundation
import GitCockpitCore

private struct ReferenceSync: Encodable {
    let changed: [ProjectReference]
    let errors: [String]
}

extension MCPServer {
    private static var kindProperty: [String: Any] { [
        "type": "string",
        "enum": ReferenceKind.allCases.map(\.rawValue),
        "description": "Defaults to what the URL suggests."
    ] }

    static var referenceTools: [Tool] { [
        Tool(
            name: "list_references",
            title: "List references",
            description: """
                Lists a project's external references: forum posts, issues and pull requests in other repositories, \
                reference projects, documentation. Open ones first. get_project returns the open ones, too.
                """,
            properties: [
                "project": projectProperty,
                "open_only": ["type": "boolean", "description": "Defaults to false."]
            ],
            required: ["project"],
            readOnly: true
        ),
        Tool(
            name: "add_reference",
            title: "Add reference",
            description: """
                Adds a web page the project waits for or learns from, so the background isn't lost in a chat. Say in \
                'note' why it matters. Several projects can refer to the same page, each with its own entry.
                """,
            properties: [
                "project": projectProperty,
                "url": ["type": "string", "description": "http(s) address."],
                "title": ["type": "string", "description": "Defaults to a short form of the URL; for GitHub issues the sync fills it in."],
                "kind": kindProperty,
                "note": ["type": "string"],
                "card_id": ["type": "integer", "description": "Card of this project it is about."]
            ],
            required: ["project", "url"]
        ),
        Tool(
            name: "update_reference",
            title: "Update reference",
            description: "Changes a reference. Set 'open' to false once it is settled (answered, merged, read).",
            properties: [
                "reference_id": ["type": "integer"],
                "title": ["type": "string"],
                "kind": kindProperty,
                "note": ["type": "string"],
                "open": ["type": "boolean"],
                "card_id": ["type": ["integer", "null"], "description": "null unlinks the card."]
            ],
            required: ["reference_id"]
        ),
        Tool(
            name: "delete_reference",
            title: "Delete reference",
            description: "Deletes a reference from its project.",
            properties: ["reference_id": ["type": "integer"]],
            required: ["reference_id"],
            destructive: true
        ),
        Tool(
            name: "sync_reference_issues",
            title: "Sync references with GitHub",
            description: """
                Reads the state of references that are GitHub issues or pull requests. One that was closed on GitHub \
                is settled, a reopened one is open again. Returns the references that changed.
                """,
            properties: ["project": projectProperty],
            required: []
        )
    ] }

    func runReferenceTool(_ name: String, _ arguments: Arguments) async throws -> String {
        switch name {
        case "list_references":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let openOnly = arguments.bool("open_only") ?? false
            return try encode(try store.references(repositoryID: project.id).filter { $0.isOpen || !openOnly })

        case "add_reference":
            let project = try store.findRepository(try arguments.requiredString("project"))
            return try encode(try store.addReference(
                repositoryID: project.id, url: try arguments.requiredString("url"), title: arguments.string("title"),
                kind: try referenceKind(arguments), note: arguments.string("note") ?? "", cardID: arguments.int("card_id")
            ))

        case "update_reference":
            let cardID: Int64?? = arguments.has("card_id") ? .some(arguments.int("card_id")) : .none
            return try encode(try store.updateReference(
                id: try arguments.requiredInt("reference_id"), title: arguments.string("title"),
                kind: try referenceKind(arguments), note: arguments.string("note"), isOpen: arguments.bool("open"),
                cardID: cardID
            ))

        case "delete_reference":
            let id = try arguments.requiredInt("reference_id")
            try store.deleteReference(id: id)
            return "Deleted reference #\(id)."

        case "sync_reference_issues":
            let projectID = try arguments.string("project").map { try store.findRepository($0).id }
            let result = try await issues.syncReferences(repositoryID: projectID)
            return try encode(ReferenceSync(changed: result.changed, errors: result.errors))

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }

    private func referenceKind(_ arguments: Arguments) throws -> ReferenceKind? {
        guard let raw = arguments.string("kind") else { return nil }
        guard let kind = ReferenceKind(rawValue: raw) else {
            let allowed = ReferenceKind.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid kind '\(raw)'. Allowed: \(allowed).")
        }
        return kind
    }
}
