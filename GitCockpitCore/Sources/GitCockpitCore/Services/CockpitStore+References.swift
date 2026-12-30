//
//  CockpitStore+References.swift
//  GitCockpitCore
//
//  External pages a project depends on or learns from: forum posts, issues of other repositories,
//  reference projects, documentation. Every project keeps its own entry, with its own note and status;
//  the graph shows entries with the same URL as one node.
//

import Foundation

public enum ReferenceKind: String, CaseIterable, Codable, Sendable, Identifiable {
    /// A question or discussion in a forum.
    case forum
    /// An issue, pull request or discussion in another repository.
    case issue
    /// A project to learn from or compare with.
    case project
    case docs
    /// Any other page.
    case page

    public var id: Self { self }

    /// The kind a URL suggests.
    public static func suggested(for url: URL) -> ReferenceKind {
        let host = url.host()?.lowercased() ?? ""
        let path = url.pathComponents.filter { $0 != "/" }
        if host == "github.com" || host == "www.github.com" {
            if path.count >= 4, ["issues", "pull", "discussions"].contains(path[2]) { return .issue }
            return path.count == 2 ? .project : .page
        }
        if host.contains("forum") || host.hasSuffix("stackoverflow.com") || path.first == "forums" { return .forum }
        if host.hasPrefix("docs.") || path.first == "documentation" || path.first == "docs" { return .docs }
        return .page
    }
}

public struct ProjectReference: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let repositoryID: Int64
    /// The card it is about, if any. Cleared when the card is deleted.
    public var cardID: Int64?
    public var url: URL
    public var title: String
    public var kind: ReferenceKind
    public var note: String
    /// False once it is settled: answered, merged, read.
    public var isOpen: Bool
    /// State of the GitHub issue or pull request at the last sync.
    public var remoteState: IssueState?
    public var createdAt: Date
    public var updatedAt: Date

    /// Repository and number if this is a GitHub issue or pull request.
    public var gitHubIssue: (repository: String, number: Int)? { Self.gitHubIssue(url) }

    static func gitHubIssue(_ url: URL) -> (repository: String, number: Int)? {
        let path = url.pathComponents.filter { $0 != "/" }
        guard ["github.com", "www.github.com"].contains(url.host()?.lowercased() ?? ""),
              path.count >= 4, ["issues", "pull"].contains(path[2]), let number = Int(path[3])
        else { return nil }
        return (path[0] + "/" + path[1], number)
    }

    /// A readable stand-in until there is a real title: `owner/repo#12`, `owner/repo` or host and path.
    static func defaultTitle(for url: URL) -> String {
        if let issue = gitHubIssue(url) { return "\(issue.repository)#\(issue.number)" }
        let path = url.path().split(separator: "/").joined(separator: "/")
        if url.host()?.lowercased() == "github.com", !path.isEmpty { return path }
        return [url.host() ?? "", path].filter { !$0.isEmpty }.joined(separator: "/")
    }
}

extension CockpitStore {
    /// References of a project (or of all), open ones first, then the most recently changed.
    public func references(repositoryID: Int64? = nil) throws -> [ProjectReference] {
        let filter = repositoryID == nil ? "" : "WHERE repository_id = ?"
        return try database.query(
            "SELECT * FROM project_reference \(filter) ORDER BY is_open DESC, updated_at DESC, id DESC;",
            repositoryID.map { [$0] } ?? []
        ).map(Self.reference)
    }

    public func reference(id: Int64) throws -> ProjectReference {
        guard let row = try database.query("SELECT * FROM project_reference WHERE id = ?;", [id]).first else {
            throw CockpitError.notFound("reference #\(id)")
        }
        return Self.reference(row)
    }

    /// Adds a reference to a project. The kind and a title follow from the URL unless given.
    @discardableResult
    public func addReference(
        repositoryID: Int64, url: String, title: String? = nil, kind: ReferenceKind? = nil, note: String = "",
        cardID: Int64? = nil
    ) throws -> ProjectReference {
        let url = try Self.validatedReferenceURL(url)
        return try database.transaction {
            guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
            try requireCard(cardID, in: repositoryID)
            guard try database.query(
                "SELECT 1 FROM project_reference WHERE repository_id = ? AND url = ?;", [repositoryID, url.absoluteString]
            ).isEmpty else { throw CockpitError.duplicate("reference \(url.absoluteString)") }
            let now = Date.now
            let id = try database.insert(
                """
                INSERT INTO project_reference (repository_id, card_id, url, title, kind, note, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                [
                    repositoryID, cardID, url.absoluteString, Self.nonEmpty(title) ?? ProjectReference.defaultTitle(for: url),
                    (kind ?? .suggested(for: url)).rawValue, note, now, now
                ]
            )
            return try reference(id: id)
        }
    }

    /// Changes only what is given. `cardID: .some(nil)` unlinks the card.
    @discardableResult
    public func updateReference(
        id: Int64, title: String? = nil, kind: ReferenceKind? = nil, note: String? = nil, isOpen: Bool? = nil,
        cardID: Int64?? = nil
    ) throws -> ProjectReference {
        try database.transaction {
            let current = try reference(id: id)
            let card = cardID ?? current.cardID
            if cardID != nil { try requireCard(card, in: current.repositoryID) }
            try database.run(
                """
                UPDATE project_reference SET title = ?, kind = ?, note = ?, is_open = ?, card_id = ?, updated_at = ?
                WHERE id = ?;
                """,
                [
                    Self.nonEmpty(title) ?? current.title, (kind ?? current.kind).rawValue, note ?? current.note,
                    isOpen ?? current.isOpen, card, Date.now, id
                ]
            )
            return try reference(id: id)
        }
    }

    public func deleteReference(id: Int64) throws {
        guard try database.run("DELETE FROM project_reference WHERE id = ?;", [id]) > 0 else {
            throw CockpitError.notFound("reference #\(id)")
        }
    }

    /// Takes over what GitHub says about an issue or pull request. Closing (or reopening) it there settles
    /// (or reopens) the reference; a status set by hand stays as long as GitHub's doesn't change.
    /// - Returns: Whether anything changed.
    func applyRemoteState(_ state: IssueState, title: String, toReference id: Int64) throws -> Bool {
        try database.transaction {
            let current = try reference(id: id)
            let isUntitled = current.title == ProjectReference.defaultTitle(for: current.url)
            let newTitle = isUntitled ? Self.nonEmpty(title) ?? current.title : current.title
            guard state != current.remoteState || newTitle != current.title else { return false }
            let isOpen = state == current.remoteState ? current.isOpen : state == .open
            try database.run(
                "UPDATE project_reference SET remote_state = ?, title = ?, is_open = ?, updated_at = ? WHERE id = ?;",
                [state.rawValue, newTitle, isOpen, Date.now, id]
            )
            return true
        }
    }

    // MARK: Private

    private func requireCard(_ id: Int64?, in repositoryID: Int64) throws {
        guard let id else { return }
        guard try card(id: id).repositoryID == repositoryID else {
            throw CockpitError.invalidInput("Card #\(id) belongs to another project.")
        }
    }

    private static func validatedReferenceURL(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host()?.isEmpty == false
        else { throw CockpitError.invalidInput("'\(trimmed)' is not a web address (https://…).") }
        return url
    }

    private static func nonEmpty(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func reference(_ row: SQLiteRow) -> ProjectReference {
        ProjectReference(
            id: row.int64("id")!,
            repositoryID: row.int64("repository_id")!,
            cardID: row.int64("card_id"),
            // Checked before it was stored.
            url: row.string("url").flatMap(URL.init(string:)) ?? URL(filePath: "/"),
            title: row.string("title") ?? "",
            kind: row.string("kind").flatMap(ReferenceKind.init(rawValue:)) ?? .page,
            note: row.string("note") ?? "",
            isOpen: row.int64("is_open") != 0,
            remoteState: row.string("remote_state").flatMap(IssueState.init(rawValue:)),
            createdAt: row.date("created_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }
}
