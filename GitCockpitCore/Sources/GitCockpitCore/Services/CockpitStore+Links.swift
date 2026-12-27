//
//  CockpitStore+Links.swift
//  GitCockpitCore
//
//  Explicit links from a card to another card or to a project, across projects too. They are the
//  "linked" edges of the project graph (`ProjectGraph`).
//

import Foundation

extension CockpitStore {
    /// Every link, oldest first.
    public func cardLinks() throws -> [CardLink] {
        try database.query("SELECT * FROM card_link ORDER BY id;").map(Self.cardLink)
    }

    /// Links that start at or point to `cardID`, oldest first.
    public func cardLinks(cardID: Int64) throws -> [CardLink] {
        try database.query(
            "SELECT * FROM card_link WHERE card_id = ? OR target_card_id = ? ORDER BY id;", [cardID, cardID]
        ).map(Self.cardLink)
    }

    public func cardLink(id: Int64) throws -> CardLink {
        guard let link = try database.query("SELECT * FROM card_link WHERE id = ?;", [id]).first.map(Self.cardLink) else {
            throw CockpitError.notFound("link #\(id)")
        }
        return link
    }

    /// Links `cardID` to a card (`targetCardID`) or a project (`targetRepositoryID`); exactly one of the
    /// two must be given. Linking the same pair with the same kind again returns the existing link.
    @discardableResult
    public func addCardLink(
        from cardID: Int64,
        toCard targetCardID: Int64? = nil,
        toRepository targetRepositoryID: Int64? = nil,
        kind: CardLinkKind = .relates
    ) throws -> CardLink {
        guard (targetCardID == nil) != (targetRepositoryID == nil) else {
            throw CockpitError.invalidInput("Link to either a card or a project.")
        }
        return try database.transaction {
            let card = try card(id: cardID)
            if let targetCardID {
                guard targetCardID != cardID else { throw CockpitError.invalidInput("A card cannot link to itself.") }
                _ = try self.card(id: targetCardID)
            }
            if let targetRepositoryID {
                guard try repository(id: targetRepositoryID) != nil else {
                    throw CockpitError.notFound("project #\(targetRepositoryID)")
                }
                guard targetRepositoryID != card.repositoryID else {
                    throw CockpitError.invalidInput("Card #\(cardID) already belongs to this project.")
                }
            }
            try database.run(
                """
                INSERT OR IGNORE INTO card_link (card_id, target_card_id, target_repository_id, kind, created_at)
                VALUES (?, ?, ?, ?, ?);
                """,
                [cardID, targetCardID, targetRepositoryID, kind.rawValue, Date.now]
            )
            let row = try database.query(
                """
                SELECT * FROM card_link WHERE card_id = ? AND IFNULL(target_card_id, 0) = ?
                AND IFNULL(target_repository_id, 0) = ? AND kind = ?;
                """,
                [cardID, targetCardID ?? 0, targetRepositoryID ?? 0, kind.rawValue]
            ).first
            return row.map(Self.cardLink)!
        }
    }

    public func deleteCardLink(id: Int64) throws {
        let changed = try database.run("DELETE FROM card_link WHERE id = ?;", [id])
        guard changed > 0 else { throw CockpitError.notFound("link #\(id)") }
    }

    static func cardLink(_ row: SQLiteRow) -> CardLink {
        CardLink(
            id: row.int64("id")!,
            cardID: row.int64("card_id")!,
            targetCardID: row.int64("target_card_id"),
            targetRepositoryID: row.int64("target_repository_id"),
            kind: row.string("kind").flatMap(CardLinkKind.init(rawValue:)) ?? .relates,
            createdAt: row.date("created_at") ?? .distantPast
        )
    }
}
