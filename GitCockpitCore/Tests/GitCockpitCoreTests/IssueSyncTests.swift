import Foundation
import Testing
@testable import GitCockpitCore

/// How cards and their GitHub issues follow each other. A mistake here closes somebody's issue.
@Suite("Issue sync")
struct IssueSyncTests {
    let store: CockpitStore
    let project: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        project = try store.upsertRepository(name: "app", localPath: nil, githubFullName: "me/app")
    }

    private func service(_ gitHub: StubGitHub, token: String? = "t") -> IssueSyncService {
        IssueSyncService(store: store, client: gitHub.client, tokenProvider: { token })
    }

    /// A card linked to issue #7.
    private func linkedCard(_ status: CardStatus, issue state: IssueState) throws -> Card {
        let card = try store.addCard(repositoryID: project.id, title: "Card", status: status)
        let url = try #require(URL(string: "https://github.com/me/app/issues/7"))
        return try store.linkIssue(cardID: card.id, number: 7, url: url, state: state)
    }

    /// GitHub that does what a PATCH asks for and otherwise reports `state`.
    private func gitHub(reporting state: IssueState = .open) -> StubGitHub {
        StubGitHub { request in
            let wanted = (request.json["state"] as? String).flatMap(IssueState.init) ?? state
            return .init(body: StubGitHub.issue(7, wanted))
        }
    }

    @Test("Creating an issue links the card; a second time does nothing")
    func createsOnce() async throws {
        let gitHub = gitHub()
        let card = try store.addCard(repositoryID: project.id, title: "Card", status: .todo)
        let linked = try await service(gitHub).createIssue(fromCard: card.id)
        #expect(linked.issueNumber == 7)
        #expect(linked.issueState == .open)

        _ = try await service(gitHub).createIssue(fromCard: card.id)
        #expect(gitHub.requests.map(\.summary) == ["POST /repos/me/app/issues"])
    }

    @Test("A card that is already done gets a closed issue")
    func createsClosedIssueForDoneCards() async throws {
        let gitHub = gitHub()
        let card = try store.addCard(repositoryID: project.id, title: "Card", status: .done)
        let linked = try await service(gitHub).createIssue(fromCard: card.id)
        #expect(linked.issueState == .closed)
        #expect(gitHub.requests.map(\.summary) == ["POST /repos/me/app/issues", "PATCH /repos/me/app/issues/7"])
    }

    @Test("Entering Done closes the issue, leaving it reopens it, other moves don't touch GitHub")
    func movingCards() async throws {
        let gitHub = gitHub()
        let service = service(gitHub)
        let card = try linkedCard(.todo, issue: .open)

        try await service.moveCard(card.id, to: .inProgress)
        #expect(gitHub.requests.isEmpty)

        #expect(try await service.moveCard(card.id, to: .done).issueState == .closed)
        #expect(try await service.moveCard(card.id, to: .backlog).issueState == .open)
        #expect(gitHub.requests.compactMap { $0.json["state"] as? String } == ["closed", "open"])
    }

    @Test("A failing GitHub is reported, but the move is kept")
    func moveSurvivesFailure() async throws {
        let card = try linkedCard(.todo, issue: .open)
        let broken = StubGitHub { _ in .init(status: 500) }
        await #expect(throws: CockpitError.self) {
            try await service(broken).moveCard(card.id, to: .done)
        }
        let saved = try store.card(id: card.id)
        #expect(saved.status == .done)
        #expect(saved.issueState == .open)
    }

    @Test("An issue closed or reopened on GitHub moves its card")
    func pullsStates() async throws {
        let card = try linkedCard(.inProgress, issue: .open)

        #expect(try await service(gitHub(reporting: .open)).syncIssueStates().isEmpty)
        #expect(try store.card(id: card.id).status == .inProgress)

        #expect(try await service(gitHub(reporting: .closed)).syncIssueStates().map(\.status) == [.done])
        #expect(try await service(gitHub(reporting: .open)).syncIssueStates().map(\.status) == [.todo])
    }

    @Test("Without a token or a GitHub repository nothing is sent")
    func missingRequirements() async throws {
        let gitHub = gitHub()
        let card = try store.addCard(repositoryID: project.id, title: "Card", status: .todo)
        await #expect(throws: CockpitError.missingToken) {
            try await service(gitHub, token: nil).createIssue(fromCard: card.id)
        }

        let local = try store.upsertRepository(name: "local", localPath: "/tmp/local", githubFullName: nil)
        let localCard = try store.addCard(repositoryID: local.id, title: "Card", status: .todo)
        await #expect(throws: CockpitError.missingGitHubRepository("local")) {
            try await service(gitHub).createIssue(fromCard: localCard.id)
        }
        await #expect(throws: CockpitError.missingGitHubRepository("local")) {
            try await service(gitHub).importOpenIssues(repositoryID: local.id)
        }
        #expect(gitHub.requests.isEmpty)
    }

    @Test("Importing asks GitHub for the open issues and puts them on the board")
    func imports() async throws {
        let gitHub = StubGitHub { _ in .init(body: "[\(StubGitHub.issue(7, .open))]") }
        let cards = try await service(gitHub).importOpenIssues(repositoryID: project.id)
        #expect(cards.map(\.issueNumber) == [7])
        #expect(cards.map(\.status) == [.issues])
    }
}
