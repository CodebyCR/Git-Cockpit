//
//  IssueSyncService.swift
//  GitCockpitCore
//
//  Turns kanban cards into GitHub issues and keeps their open/closed state in sync:
//  - moving a card into "Done" closes its issue, moving it out reopens it
//  - an issue closed (or reopened) on GitHub moves the card on the next sync
//

import Foundation

public struct IssueSyncService: Sendable {
    public let store: CockpitStore
    private let client: GitHubAPIClient
    private let tokenProvider: @Sendable () -> String?

    public init(
        store: CockpitStore,
        client: GitHubAPIClient = GitHubAPIClient(),
        tokenProvider: @escaping @Sendable () -> String? = { GitHubTokenProvider.current() }
    ) {
        self.store = store
        self.client = client
        self.tokenProvider = tokenProvider
    }

    /// Creates a GitHub issue from a card and links them.
    @discardableResult
    public func createIssue(fromCard cardID: Int64, labels: [String] = []) async throws -> Card {
        let card = try store.card(id: cardID)
        if card.hasIssue { return card }

        let fullName = try gitHubRepository(for: card)
        let token = try requireToken()

        let issue = try await client.createIssue(
            token: token, repository: fullName,
            title: card.title, body: card.body, labels: labels
        )
        var linked = try store.linkIssue(cardID: cardID, number: issue.number, url: issue.htmlURL, state: issue.state)

        // A card that already sits in "Done" gets a closed issue.
        if linked.status == .done {
            let closed = try await client.setIssueState(token: token, repository: fullName, number: issue.number, state: .closed)
            try store.setIssueState(cardID: cardID, state: closed.state)
            linked = try store.card(id: cardID)
        }
        return linked
    }

    /// Moves a card and closes/reopens its issue when it enters or leaves "Done".
    /// The move is always saved; a GitHub failure is reported as `CockpitError.issueSyncFailed`.
    @discardableResult
    public func moveCard(_ cardID: Int64, to status: CardStatus, index: Int? = nil) async throws -> Card {
        let before = try store.card(id: cardID)
        let after = try store.moveCard(id: cardID, to: status, index: index)

        guard let number = after.issueNumber, (before.status == .done) != (after.status == .done) else {
            return after
        }

        let desired: IssueState = after.status == .done ? .closed : .open
        guard after.issueState != desired else { return after }

        do {
            let fullName = try gitHubRepository(for: after)
            let issue = try await client.setIssueState(
                token: try requireToken(), repository: fullName, number: number, state: desired
            )
            try store.setIssueState(cardID: cardID, state: issue.state)
            return try store.card(id: cardID)
        } catch {
            throw CockpitError.issueSyncFailed(error.localizedDescription)
        }
    }

    /// Loads the open issues of the project's GitHub repository into the "GitHub Issues" column.
    /// Issues that already have a card are left alone.
    /// - Returns: The new cards.
    @discardableResult
    public func importOpenIssues(repositoryID: Int64) async throws -> [Card] {
        guard let repository = try store.repository(id: repositoryID) else {
            throw CockpitError.notFound("project #\(repositoryID)")
        }
        guard let fullName = repository.githubFullName else {
            throw CockpitError.missingGitHubRepository(repository.name)
        }
        let issues = try await client.openIssues(token: try requireToken(), repository: fullName)
        return try store.importIssues(issues, repositoryID: repositoryID)
    }

    /// Pulls the state of all linked issues (optionally of one project) and moves cards accordingly.
    /// - Returns: The cards that changed.
    @discardableResult
    public func syncIssueStates(repositoryID: Int64? = nil) async throws -> [Card] {
        let token = try requireToken()
        var changed: [Card] = []

        for card in try store.cardsWithIssues(repositoryID: repositoryID) {
            guard let number = card.issueNumber,
                  let fullName = try store.repository(id: card.repositoryID)?.githubFullName
            else { continue }

            let issue = try await client.issue(token: token, repository: fullName, number: number)
            guard issue.state != card.issueState || (issue.state == .closed) != (card.status == .done) else {
                continue
            }

            try store.setIssueState(cardID: card.id, state: issue.state)
            switch (issue.state, card.status) {
            case (.closed, let status) where status != .done:
                changed.append(try store.moveCard(id: card.id, to: .done))
            case (.open, .done):
                changed.append(try store.moveCard(id: card.id, to: .todo))
            default:
                changed.append(try store.card(id: card.id))
            }
        }
        return changed
    }

    /// Reads the state of references that are GitHub issues or pull requests (optionally of one project).
    /// One that can't be read (deleted, private) doesn't stop the others.
    @discardableResult
    public func syncReferences(repositoryID: Int64? = nil) async throws -> (changed: [ProjectReference], errors: [String]) {
        let references = try store.references(repositoryID: repositoryID)
            .compactMap { reference in reference.gitHubIssue.map { (reference.id, $0) } }
        guard !references.isEmpty else { return ([], []) }
        let token = try requireToken()

        var changed: [ProjectReference] = []
        var errors: [String] = []
        for (id, target) in references {
            do {
                let issue = try await client.issue(token: token, repository: target.repository, number: target.number)
                if try store.applyRemoteState(issue.state, title: issue.title, toReference: id) {
                    changed.append(try store.reference(id: id))
                }
            } catch {
                errors.append("\(target.repository)#\(target.number): \(error.localizedDescription)")
            }
        }
        return (changed, errors)
    }

    // MARK: Private

    private func requireToken() throws -> String {
        guard let token = tokenProvider(), !token.isEmpty else { throw CockpitError.missingToken }
        return token
    }

    private func gitHubRepository(for card: Card) throws -> String {
        guard let repository = try store.repository(id: card.repositoryID) else {
            throw CockpitError.notFound("project #\(card.repositoryID)")
        }
        guard let fullName = repository.githubFullName else {
            throw CockpitError.missingGitHubRepository(repository.name)
        }
        return fullName
    }
}
