//
//  UserMessage.swift
//  Git Cockpit
//
//  Texts of GitCockpitCore in the app's language. The package itself stays English: its texts are
//  also the output of the CLI and the MCP server.
//

import Foundation
import GitCockpitCore
import SwiftUI

extension Error {
    /// What the app shows for this error, translated where the error has a fixed text.
    var userMessage: String {
        switch self {
        case let error as CockpitError: error.translated
        case let error as GitHubAPIError: error.translated
        default: localizedDescription
        }
    }
}

private extension CockpitError {
    var translated: String {
        switch self {
        case .notFound(let what): String(localized: "Not found: \(what)")
        case .invalidInput(let message): message
        case .duplicate(let what): String(localized: "Already exists: \(what)")
        case .missingGitHubRepository(let project):
            String(localized: "Project “\(project)” is not linked to a GitHub repository.")
        case .missingToken: String(localized: "No GitHub token available. Sign in with GitHub first.")
        case .issueSyncFailed(let message):
            String(localized: "The card was saved, but syncing the GitHub issue failed: \(message)")
        case .protectedTag(let name):
            String(localized: "The tag “\(name)” is built in and cannot be deleted. It can be renamed.")
        }
    }
}

private extension GitHubAPIError {
    var translated: String {
        switch self {
        case .unauthorized: String(localized: "The GitHub token is invalid or has been revoked.")
        case .rateLimited(let resetsAt?):
            String(localized: "GitHub rate limit reached. Try again \(resetsAt.formatted(.relative(presentation: .named))).")
        case .rateLimited(nil): String(localized: "GitHub rate limit reached.")
        case .http(let status, let message?): String(localized: "GitHub API error \(status): \(message)")
        case .http(let status, nil): String(localized: "GitHub API error \(status)")
        case .deviceFlow(let message): message
        case .invalidResponse: String(localized: "Unexpected response from GitHub.")
        }
    }
}

extension AutoTag {
    /// What the tag means, for tooltips.
    var help: LocalizedStringKey {
        switch self {
        case .latest: "Commit on a local branch in the last \(Self.latestDays) days"
        case .todaysFavorite: "Among the \(Self.todayLimit) repositories with most of your commits today"
        case .weeksFavorite: "Among the \(Self.weekLimit) repositories with most of your commits in the last 7 days"
        case .stale: "No commit for more than \(Self.staleDays) days"
        }
    }
}

extension AgentEntryKind {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .handoff: "Handoff"
        case .plan: "Plan"
        case .status: "Status"
        case .report: "Report"
        case .note: "Note"
        }
    }
}

extension ColumnColor {
    var title: LocalizedStringKey {
        switch self {
        case .gray: "Gray"
        case .blue: "Blue"
        case .teal: "Teal"
        case .mint: "Mint"
        case .green: "Green"
        case .yellow: "Yellow"
        case .orange: "Orange"
        case .red: "Red"
        case .pink: "Pink"
        case .purple: "Purple"
        case .indigo: "Indigo"
        case .brown: "Brown"
        }
    }
}
