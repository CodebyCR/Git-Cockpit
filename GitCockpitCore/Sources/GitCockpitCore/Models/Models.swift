//
//  Models.swift
//  GitCockpitCore
//

import Foundation

public struct SearchPath: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let path: String
}

public struct Tag: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let name: String
    public let red: Double
    public let green: Double
    public let blue: Double
    /// Set for tags the app relies on (`Tag.favoriteKey`). They can be renamed, but not deleted.
    public let systemKey: String?

    public init(id: Int64, name: String, red: Double, green: Double, blue: Double, systemKey: String? = nil) {
        self.id = id
        self.name = name
        self.red = red
        self.green = green
        self.blue = blue
        self.systemKey = systemKey
    }

    /// `systemKey` of the favorites tag, which every database has.
    public static let favoriteKey = "favorite"

    public var isFavorite: Bool { systemKey == Self.favoriteKey }
    public var isSystemTag: Bool { systemKey != nil }
    /// Assigned by Git Cockpit from the commit activity (see `AutoTag`), not by hand.
    public var isAutomatic: Bool { systemKey.flatMap(AutoTag.init(rawValue:)) != nil }
    public var autoTag: AutoTag? { systemKey.flatMap(AutoTag.init(rawValue:)) }
}

/// A project: a local clone and/or a GitHub repository, with notes and a kanban board.
public struct RepositoryWrapper: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public var name: String
    public var localPath: String?
    public var githubFullName: String?
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date

    public var githubURL: URL? {
        githubFullName.flatMap { URL(string: "https://github.com/\($0)") }
    }
}

/// A board column's key, as cards store it in `card.status`. Columns are data (`BoardColumn`, table
/// `board_column`): the user adds, renames, reorders and deletes them. The constants are the built-in
/// columns; `issues`, `todo` and `done` carry behavior and cannot be deleted.
public struct CardStatus: RawRepresentable, Hashable, Codable, Sendable, Identifiable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// Open issues loaded from GitHub that nobody has sorted into the board yet.
    public static let issues = CardStatus(rawValue: "issues")
    public static let backlog = CardStatus(rawValue: "backlog")
    /// Where a card goes when no column is named.
    public static let todo = CardStatus(rawValue: "todo")
    public static let inProgress = CardStatus(rawValue: "in_progress")
    /// Release work outside the code: store listings, screenshots, review forms, store settings.
    public static let publishing = CardStatus(rawValue: "publishing")
    /// Moving a card linked to a GitHub issue in or out of here closes or reopens the issue.
    public static let done = CardStatus(rawValue: "done")

    /// Columns the app relies on: the issue import, the default for new cards, issue closing.
    public static let protected: Set<CardStatus> = [.issues, .todo, .done]

    public var id: String { rawValue }
    public var description: String { rawValue }

    /// A plain string in JSON, as the enum it replaced was.
    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// The colors a column can be tinted with, by name (the app maps them to SwiftUI colors).
public enum ColumnColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case gray, blue, teal, mint, green, yellow, orange, red, pink, purple, indigo, brown

    public var id: Self { self }
}

/// One column of every project's kanban board (columns are shared by all boards).
public struct BoardColumn: Identifiable, Hashable, Codable, Sendable {
    /// Stable key, stored in `card.status`; derived from the title when the column is added.
    public let key: CardStatus
    public var title: String
    public var color: ColumnColor
    public var position: Double

    public var id: CardStatus { key }
    /// Built-in columns with behavior cannot be deleted (they can be renamed and moved).
    public var isProtected: Bool { CardStatus.protected.contains(key) }
}

public enum IssueState: String, Codable, Sendable {
    case open, closed
}

public struct Card: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let repositoryID: Int64
    public var title: String
    public var body: String
    public var status: CardStatus
    public var position: Double
    public var issueNumber: Int?
    public var issueURL: URL?
    public var issueState: IssueState?
    public var createdAt: Date
    public var updatedAt: Date

    public var hasIssue: Bool { issueNumber != nil }
}

// MARK: - Card links

/// How a card relates to the card or project it links to.
public enum CardLinkKind: String, CaseIterable, Codable, Sendable, Identifiable {
    /// The two belong together (background, same topic).
    case relates
    /// The target has to wait for this card.
    case blocks
    /// This card is a piece of the target.
    case partOf = "part_of"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .relates: "relates to"
        case .blocks: "blocks"
        case .partOf: "part of"
        }
    }
}

/// An explicit link from a card to another card or to a project, possibly of another project.
public struct CardLink: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let cardID: Int64
    /// Set when the link points at a card; then `targetRepositoryID` is nil.
    public let targetCardID: Int64?
    /// Set when the link points at a project; then `targetCardID` is nil.
    public let targetRepositoryID: Int64?
    public let kind: CardLinkKind
    public let createdAt: Date
}

// MARK: - Agents column

/// What an agent left on the board.
public enum AgentEntryKind: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Where the work stands and what to do next, for the next session or a human.
    case handoff
    /// A plan before or during the work.
    case plan
    /// Intermediate state of running work.
    case status
    /// Result of finished work (review, analysis, test run, …).
    case report
    /// Anything else.
    case note

    public var id: Self { self }

    public var title: String {
        switch self {
        case .handoff: "Handoff"
        case .plan: "Plan"
        case .status: "Status"
        case .report: "Report"
        case .note: "Note"
        }
    }
}

public enum AgentEntryFormat: String, CaseIterable, Codable, Sendable {
    case markdown, json, text
}

/// A file an agent (e.g. Claude Code via MCP) stored in a project's agents column.
public struct AgentEntry: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public let repositoryID: Int64
    /// The card the agent worked on, if any. Cleared when the card is deleted.
    public var cardID: Int64?
    public var kind: AgentEntryKind
    public var title: String
    public var content: String
    public var format: AgentEntryFormat
    /// Who wrote it, e.g. "Claude Code".
    public var agent: String?
    /// Session id or link to the session, so a human can jump back into it.
    public var session: String?
    public var createdAt: Date
    public var updatedAt: Date

    /// `session` if it is a URL (e.g. a claude.ai link).
    public var sessionURL: URL? {
        guard let session, let url = URL(string: session), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }
}

public enum CockpitError: LocalizedError, Equatable {
    case notFound(String)
    case invalidInput(String)
    case duplicate(String)
    case missingGitHubRepository(String)
    case missingToken
    case issueSyncFailed(String)
    case protectedTag(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let what): "Not found: \(what)"
        case .invalidInput(let message): message
        case .duplicate(let what): "Already exists: \(what)"
        case .missingGitHubRepository(let project):
            "Project '\(project)' is not linked to a GitHub repository."
        case .missingToken:
            "No GitHub token available. Sign in within Git Cockpit or set GITHUB_TOKEN."
        case .issueSyncFailed(let message):
            "The card was saved, but syncing the GitHub issue failed: \(message)"
        case .protectedTag(let name):
            "The tag '\(name)' is built in and cannot be deleted. It can be renamed."
        }
    }
}
