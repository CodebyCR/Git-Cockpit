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

public enum CardStatus: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Open issues loaded from GitHub that nobody has sorted into the board yet.
    case issues
    case backlog
    case todo
    case inProgress = "in_progress"
    /// Release work outside the code: store listings, screenshots, review forms, store settings.
    case publishing
    case done

    public var id: Self { self }

    public var title: String {
        switch self {
        case .issues: "GitHub Issues"
        case .backlog: "Backlog"
        case .todo: "To Do"
        case .inProgress: "In Progress"
        case .publishing: "Publishing"
        case .done: "Done"
        }
    }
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
