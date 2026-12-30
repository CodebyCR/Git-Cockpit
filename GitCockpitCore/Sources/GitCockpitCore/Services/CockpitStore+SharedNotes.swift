//
//  CockpitStore+SharedNotes.swift
//  GitCockpitCore
//
//  Notes that apply to every project: test devices, shared services, CI limits, conventions.
//

import Foundation

/// A Markdown note that belongs to no project.
public struct SharedNote: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public var title: String
    public var content: String
    public var createdAt: Date
    public var updatedAt: Date
}

extension CockpitStore {
    /// All shared notes by title.
    public func sharedNotes() throws -> [SharedNote] {
        try database.query("SELECT * FROM shared_note ORDER BY title COLLATE NOCASE, id;").map(Self.sharedNote)
    }

    public func sharedNote(id: Int64) throws -> SharedNote {
        guard let note = try database.query("SELECT * FROM shared_note WHERE id = ?;", [id]).first.map(Self.sharedNote) else {
            throw CockpitError.notFound("shared note #\(id)")
        }
        return note
    }

    @discardableResult
    public func addSharedNote(title: String, content: String = "") throws -> SharedNote {
        let title = try Self.validatedNoteTitle(title)
        let now = Date.now
        let id = try database.insert(
            "INSERT INTO shared_note (title, content, created_at, updated_at) VALUES (?, ?, ?, ?);",
            [title, content, now, now]
        )
        return try sharedNote(id: id)
    }

    /// Changes only what is given.
    @discardableResult
    public func updateSharedNote(id: Int64, title: String? = nil, content: String? = nil) throws -> SharedNote {
        try database.transaction {
            let note = try sharedNote(id: id)
            try database.run(
                "UPDATE shared_note SET title = ?, content = ?, updated_at = ? WHERE id = ?;",
                [try title.map(Self.validatedNoteTitle) ?? note.title, content ?? note.content, Date.now, id]
            )
            return try sharedNote(id: id)
        }
    }

    public func deleteSharedNote(id: Int64) throws {
        guard try database.run("DELETE FROM shared_note WHERE id = ?;", [id]) > 0 else {
            throw CockpitError.notFound("shared note #\(id)")
        }
    }

    private static func validatedNoteTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CockpitError.invalidInput("The note's title must not be empty.") }
        return trimmed
    }

    static func sharedNote(_ row: SQLiteRow) -> SharedNote {
        SharedNote(
            id: row.int64("id")!,
            title: row.string("title")!,
            content: row.string("content") ?? "",
            createdAt: row.date("created_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }
}
