//
//  CockpitStore+Columns.swift
//  GitCockpitCore
//
//  The board's columns are data: added, renamed, recolored, reordered and deleted here, by the app
//  and by the MCP server alike. They are shared by every project's board.
//

import Foundation

extension CockpitStore {
    /// Every column, left to right.
    public func columns() throws -> [BoardColumn] {
        try database.query("SELECT * FROM board_column ORDER BY position, key;").map(Self.column)
    }

    public func column(_ key: CardStatus) throws -> BoardColumn {
        guard let column = try database.query("SELECT * FROM board_column WHERE key = ?;", [key.rawValue])
            .first.map(Self.column)
        else {
            let known = try columns().map(\.key.rawValue).joined(separator: ", ")
            throw CockpitError.notFound("column '\(key.rawValue)' (columns: \(known))")
        }
        return column
    }

    /// Adds a column at `index` (the end if nil). Its key is derived from the title and kept when
    /// the column is renamed later.
    @discardableResult
    public func addColumn(title: String, color: ColumnColor = .gray, at index: Int? = nil) throws -> BoardColumn {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CockpitError.invalidInput("Column title must not be empty.") }

        return try database.transaction {
            let existing = Set(try columns().map(\.key.rawValue))
            let base = Self.columnKey(for: title)
            var key = base
            var suffix = 2
            while existing.contains(key) {
                key = "\(base)_\(suffix)"
                suffix += 1
            }
            let end = (try database.query("SELECT MAX(position) AS p FROM board_column;").first?.double("p") ?? -1) + 1
            try database.run(
                "INSERT INTO board_column (key, title, color, position) VALUES (?, ?, ?, ?);",
                [key, title, color.rawValue, end]
            )
            if let index { try moveColumn(CardStatus(rawValue: key), to: index) }
            return try column(CardStatus(rawValue: key))
        }
    }

    /// Renames and/or recolors a column; its key stays.
    @discardableResult
    public func updateColumn(_ key: CardStatus, title: String? = nil, color: ColumnColor? = nil) throws -> BoardColumn {
        var current = try column(key)
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CockpitError.invalidInput("Column title must not be empty.") }
            current.title = trimmed
        }
        if let color { current.color = color }
        try database.run(
            "UPDATE board_column SET title = ?, color = ? WHERE key = ?;",
            [current.title, current.color.rawValue, key.rawValue]
        )
        return try column(key)
    }

    /// Moves a column to `index` (0 = leftmost), renumbering the others.
    public func moveColumn(_ key: CardStatus, to index: Int) throws {
        try database.transaction {
            _ = try column(key)
            var order = try columns().map(\.key).filter { $0 != key }
            order.insert(key, at: min(max(index, 0), order.count))
            for (position, column) in order.enumerated() {
                try database.run(
                    "UPDATE board_column SET position = ? WHERE key = ?;", [Double(position), column.rawValue]
                )
            }
        }
    }

    /// Deletes an empty column. Built-in columns with behavior (`CardStatus.protected`) and columns
    /// that still hold cards in any project are refused.
    public func deleteColumn(_ key: CardStatus) throws {
        let column = try column(key)
        guard !column.isProtected else {
            throw CockpitError.invalidInput("'\(column.title)' is a built-in column and cannot be deleted.")
        }
        let count = try database.query("SELECT COUNT(*) AS n FROM card WHERE status = ?;", [key.rawValue])
            .first?.int64("n") ?? 0
        guard count == 0 else {
            throw CockpitError.invalidInput(
                "'\(column.title)' still holds \(count) card(s). Move them to another column first."
            )
        }
        try database.run("DELETE FROM board_column WHERE key = ?;", [key.rawValue])
    }

    /// `Release Notes` → `release_notes`: lowercase ASCII letters and digits, the rest becomes `_`.
    static func columnKey(for title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en"))
        let parts = folded.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let key = parts.joined(separator: "_")
        return key.isEmpty ? "column" : key
    }

    static func column(_ row: SQLiteRow) -> BoardColumn {
        BoardColumn(
            key: CardStatus(rawValue: row.string("key")!),
            title: row.string("title")!,
            color: row.string("color").flatMap(ColumnColor.init(rawValue:)) ?? .gray,
            position: row.double("position") ?? 0
        )
    }
}
