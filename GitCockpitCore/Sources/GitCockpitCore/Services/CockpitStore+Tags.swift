//
//  CockpitStore+Tags.swift
//  GitCockpitCore
//
//  Tags of projects and cards. A project has the tags assigned to it (`repository_tag`) and those of
//  its cards (`card_tag`, from the `#words` in their text); the view `project_tag` joins both.
//

import Foundation

/// Red, green and blue from 0 to 1.
public struct TagColor: Hashable, Codable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#RRGGBB`, the hash is optional.
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = Int(digits, radix: 16) else { return nil }
        self.init(
            red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255
        )
    }

    public var hex: String {
        "#" + [red, green, blue].map { component in
            let digits = String(Int((component * 255).rounded()), radix: 16, uppercase: true)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }

    /// Distinct, saturated colors for new tags (Apple system hues).
    public static let palette: [TagColor] = [
        TagColor(red: 1.00, green: 0.23, blue: 0.19),  // red
        TagColor(red: 1.00, green: 0.58, blue: 0.00),  // orange
        TagColor(red: 1.00, green: 0.80, blue: 0.00),  // yellow
        TagColor(red: 0.20, green: 0.78, blue: 0.35),  // green
        TagColor(red: 0.00, green: 0.78, blue: 0.75),  // mint
        TagColor(red: 0.19, green: 0.69, blue: 0.78),  // teal
        TagColor(red: 0.00, green: 0.48, blue: 1.00),  // blue
        TagColor(red: 0.35, green: 0.34, blue: 0.84),  // indigo
        TagColor(red: 0.69, green: 0.32, blue: 0.87),  // purple
        TagColor(red: 1.00, green: 0.18, blue: 0.33),  // pink
        TagColor(red: 0.64, green: 0.52, blue: 0.37),  // brown
        TagColor(red: 0.56, green: 0.56, blue: 0.58)   // gray
    ]

    /// The first palette color no tag uses yet (or a random one once all are taken).
    public static func next(avoiding tags: [Tag]) -> TagColor {
        let used = Set(tags.map { TagColor(red: $0.red, green: $0.green, blue: $0.blue) })
        return palette.first { !used.contains($0) } ?? palette.randomElement()!
    }
}

extension CockpitStore {
    /// Tag ids per project: its own and those of its cards.
    public func repositoryTagIDs() throws -> [Int64: [Int64]] {
        try tagIDs("SELECT repository_id AS owner, tag_id FROM project_tag;")
    }

    /// Tag ids per project, only those assigned to the project itself.
    public func assignedTagIDs() throws -> [Int64: [Int64]] {
        try tagIDs("SELECT repository_id AS owner, tag_id FROM repository_tag;")
    }

    /// Tag ids per card, optionally of one project only.
    public func cardTagIDs(repositoryID: Int64? = nil) throws -> [Int64: [Int64]] {
        guard let repositoryID else { return try tagIDs("SELECT card_id AS owner, tag_id FROM card_tag;") }
        return try tagIDs("""
            SELECT card_id AS owner, tag_id FROM card_tag JOIN card ON card.id = card_id WHERE repository_id = ?;
            """, [repositoryID])
    }

    private func tagIDs(_ sql: String, _ arguments: [any SQLiteConvertible] = []) throws -> [Int64: [Int64]] {
        try database.query(sql, arguments).reduce(into: [:]) { result, row in
            result[row.int64("owner")!, default: []].append(row.int64("tag_id")!)
        }
    }

    /// Creates a tag in a color no other tag has yet.
    @discardableResult
    public func createTag(name: String) throws -> Tag {
        let color = TagColor.next(avoiding: try tags())
        return try createTag(name: name, red: color.red, green: color.green, blue: color.blue)
    }

    /// The tag called `name`, as `#word` or in full (see `HashTags.key`).
    public func tag(named name: String) throws -> Tag? {
        let key = HashTags.key(name.hasPrefix("#") ? String(name.dropFirst()) : name)
        return try tags().first { HashTags.key($0.name) == key }
    }

    /// Assigns tags to a project by name and keeps the others. Missing tags are created.
    /// - Returns: The tags that were created.
    @discardableResult
    public func addTags(_ names: [String], toRepository repositoryID: Int64) throws -> [Tag] {
        try database.transaction {
            guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
            var created: [Tag] = []
            for name in names {
                let tag: Tag
                if let existing = try self.tag(named: name) {
                    tag = existing
                } else {
                    tag = try createTag(name: name.hasPrefix("#") ? String(name.dropFirst()) : name)
                    created.append(tag)
                }
                try requireAssignable(tag)
                try database.run(
                    "INSERT OR IGNORE INTO repository_tag (repository_id, tag_id) VALUES (?, ?);", [repositoryID, tag.id]
                )
            }
            return created
        }
    }

    /// Takes tags off a project by name and keeps the others. A tag one of its cards names stays visible.
    public func removeTags(_ names: [String], fromRepository repositoryID: Int64) throws {
        try database.transaction {
            guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
            for name in names {
                guard let tag = try self.tag(named: name) else { throw CockpitError.notFound("tag '\(name)'") }
                try requireAssignable(tag)
                try database.run(
                    "DELETE FROM repository_tag WHERE repository_id = ? AND tag_id = ?;", [repositoryID, tag.id]
                )
            }
        }
    }

    private func requireAssignable(_ tag: Tag) throws {
        guard !tag.isAutomatic else {
            throw CockpitError.invalidInput("'\(tag.name)' is an automatic tag; Git Cockpit assigns it itself.")
        }
    }

    /// Makes the card's tags match the `#words` in its text, creating missing tags. Built-in tags
    /// (favorites, activity) describe projects and are not set this way. Call inside a transaction.
    func updateTags(of card: Card) throws {
        var known = Dictionary(try tags().map { (HashTags.key($0.name), $0) }, uniquingKeysWith: { first, _ in first })
        var wanted: Set<Int64> = []
        for name in HashTags.names(in: card.title + "\n" + card.body) {
            let tag = try known[HashTags.key(name)] ?? createTag(name: name)
            known[HashTags.key(name)] = tag
            if !tag.isSystemTag { wanted.insert(tag.id) }
        }
        let current = Set(try database.query("SELECT tag_id FROM card_tag WHERE card_id = ?;", [card.id])
            .compactMap { $0.int64("tag_id") })
        for id in current.subtracting(wanted) {
            try database.run("DELETE FROM card_tag WHERE card_id = ? AND tag_id = ?;", [card.id, id])
        }
        for id in wanted.subtracting(current) {
            try database.run("INSERT INTO card_tag (card_id, tag_id) VALUES (?, ?);", [card.id, id])
        }
    }
}
