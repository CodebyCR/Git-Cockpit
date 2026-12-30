//
//  MCPServer+SharedNotes.swift
//  GitCockpitMCP
//
//  Tools for the notes that apply to every project.
//

import Foundation
import GitCockpitCore

/// A shared note without its content.
struct SharedNoteSummary: Encodable {
    let id: Int64
    let title: String
    let updatedAt: Date
    let length: Int

    init(_ note: SharedNote) {
        id = note.id
        title = note.title
        updatedAt = note.updatedAt
        length = note.content.count
    }
}

extension MCPServer {
    static var sharedNoteTools: [Tool] { [
        Tool(
            name: "list_shared_notes",
            title: "List shared notes",
            description: """
                Lists the notes that apply to all projects, e.g. test devices and simulators, shared services, CI \
                limits, conventions. Without include_content only titles.
                """,
            properties: ["include_content": ["type": "boolean", "description": "Defaults to false."]],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "read_shared_note",
            title: "Read shared note",
            description: "Returns one shared note with its full content.",
            properties: ["note_id": ["type": "integer"]],
            required: ["note_id"],
            readOnly: true
        ),
        Tool(
            name: "write_shared_note",
            title: "Write shared note",
            description: """
                Creates a note for all projects, or changes one with 'note_id' ('content' replaces the whole text, so \
                read it first). Use it for facts that would otherwise be repeated in every project. Never store \
                passwords, tokens or other credentials; write down where they are kept instead.
                """,
            properties: [
                "note_id": ["type": "integer", "description": "Change this note instead of creating one."],
                "title": ["type": "string", "description": "Required for a new note."],
                "content": ["type": "string", "description": "Markdown."]
            ],
            required: []
        ),
        Tool(
            name: "delete_shared_note",
            title: "Delete shared note",
            description: "Deletes a shared note.",
            properties: ["note_id": ["type": "integer"]],
            required: ["note_id"],
            destructive: true
        )
    ] }

    func runSharedNoteTool(_ name: String, _ arguments: Arguments) throws -> String {
        switch name {
        case "list_shared_notes":
            let notes = try store.sharedNotes()
            return arguments.bool("include_content") ?? false
                ? try encode(notes) : try encode(notes.map(SharedNoteSummary.init))

        case "read_shared_note":
            return try encode(try store.sharedNote(id: try arguments.requiredInt("note_id")))

        case "write_shared_note":
            guard let id = arguments.int("note_id") else {
                return try encode(try store.addSharedNote(
                    title: try arguments.requiredString("title"), content: arguments.string("content") ?? ""
                ))
            }
            return try encode(try store.updateSharedNote(
                id: id, title: arguments.string("title"), content: arguments.string("content")
            ))

        case "delete_shared_note":
            let id = try arguments.requiredInt("note_id")
            try store.deleteSharedNote(id: id)
            return "Deleted shared note #\(id)."

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }
}
