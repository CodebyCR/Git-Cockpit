//
//  GitHubOpenIssue.swift
//  GitCockpitCore
//

import Foundation

/// An issue as the list endpoint returns it, with its description.
public struct GitHubOpenIssue: Decodable, Hashable, Sendable {
    public let number: Int
    public let title: String
    public let body: String?
    public let state: IssueState
    public let htmlURL: URL
    /// The issues endpoint lists pull requests too; they carry a `pull_request` object.
    public let isPullRequest: Bool

    public init(
        number: Int, title: String, body: String?, state: IssueState = .open, htmlURL: URL, isPullRequest: Bool = false
    ) {
        self.number = number
        self.title = title
        self.body = body
        self.state = state
        self.htmlURL = htmlURL
        self.isPullRequest = isPullRequest
    }

    enum CodingKeys: String, CodingKey {
        case number, title, body, state
        case htmlURL = "html_url"
        case pullRequest = "pull_request"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        state = try container.decode(IssueState.self, forKey: .state)
        htmlURL = try container.decode(URL.self, forKey: .htmlURL)
        isPullRequest = container.contains(.pullRequest)
    }
}
