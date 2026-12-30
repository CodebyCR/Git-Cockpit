import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Project references")
struct ReferenceTests {
    let store: CockpitStore
    let project: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        project = try store.upsertRepository(name: "App", localPath: "/code/app", githubFullName: "me/app")
    }

    @Test("The URL suggests kind and title", arguments: [
        ("https://forums.swift.org/t/some-topic/123", ReferenceKind.forum, "forums.swift.org/t/some-topic/123"),
        ("https://developer.apple.com/forums/thread/42", .forum, "developer.apple.com/forums/thread/42"),
        ("https://github.com/apple/swift/issues/7", .issue, "apple/swift#7"),
        ("https://github.com/apple/swift/pull/8/files", .issue, "apple/swift#8"),
        ("https://github.com/apple/swift", .project, "apple/swift"),
        ("https://developer.apple.com/documentation/swiftui", .docs, "developer.apple.com/documentation/swiftui"),
        ("https://example.com", .page, "example.com")
    ])
    func suggestions(url: String, kind: ReferenceKind, title: String) throws {
        let reference = try store.addReference(repositoryID: project.id, url: " \(url) ")
        #expect(reference.kind == kind)
        #expect(reference.title == title)
        #expect(reference.isOpen)
    }

    @Test func rejectsBadInput() throws {
        let other = try store.upsertRepository(name: "Other", localPath: nil, githubFullName: "me/other")
        let foreign = try store.addCard(repositoryID: other.id, title: "Theirs")
        try store.addReference(repositoryID: project.id, url: "https://example.com")
        #expect(throws: CockpitError.self) { try store.addReference(repositoryID: project.id, url: "https://example.com") }
        #expect(throws: CockpitError.self) { try store.addReference(repositoryID: project.id, url: "file:///etc/hosts") }
        #expect(throws: CockpitError.self) { try store.addReference(repositoryID: project.id, url: "nonsense") }
        #expect(throws: CockpitError.self) {
            try store.addReference(repositoryID: project.id, url: "https://a.example", cardID: foreign.id)
        }
        // Another project may refer to the same page.
        #expect(try store.addReference(repositoryID: other.id, url: "https://example.com").repositoryID == other.id)
    }

    @Test func updatesAndUnlinksWithTheCard() throws {
        let card = try store.addCard(repositoryID: project.id, title: "Card")
        let reference = try store.addReference(repositoryID: project.id, url: "https://example.com", note: "why", cardID: card.id)
        let settled = try store.updateReference(id: reference.id, title: "", isOpen: false)
        #expect(settled.title == reference.title && settled.note == "why" && settled.cardID == card.id && !settled.isOpen)
        try store.deleteCard(id: card.id)
        #expect(try store.reference(id: reference.id).cardID == nil)
        try store.deleteReference(id: reference.id)
        #expect(try store.references().isEmpty)
    }

    @Test func syncFollowsGitHubButKeepsAManualStatus() async throws {
        let remote = StubGitHub { request in
            request.url.path.contains("gone") ? .init(status: 404, body: #"{"message":"Not Found"}"#)
                : .init(body: StubGitHub.issue(7, request.url.path.contains("closed") ? .closed : .open))
        }
        let service = IssueSyncService(store: store, client: remote.client, tokenProvider: { "t" })
        let open = try store.addReference(repositoryID: project.id, url: "https://github.com/you/open/issues/7")
        let closed = try store.addReference(repositoryID: project.id, url: "https://github.com/you/closed/pull/7", title: "Mine")
        try store.addReference(repositoryID: project.id, url: "https://github.com/you/gone/issues/7")
        try store.addReference(repositoryID: project.id, url: "https://example.com")

        let result = try await service.syncReferences(repositoryID: project.id)
        #expect(Set(result.changed.map(\.id)) == [open.id, closed.id])
        #expect(result.errors.count == 1)
        #expect(remote.requests.count == 3)
        #expect(try store.reference(id: open.id).title == "Issue 7")
        let settled = try store.reference(id: closed.id)
        #expect(!settled.isOpen && settled.title == "Mine" && settled.remoteState == .closed)

        // Settled by hand although the issue is still open: the next sync leaves it alone.
        try store.updateReference(id: open.id, isOpen: false)
        #expect(try await service.syncReferences(repositoryID: project.id).changed.isEmpty)
        #expect(try !store.reference(id: open.id).isOpen)
    }

    @Test func graphJoinsProjectsThatShareAPage() throws {
        let other = try store.upsertRepository(name: "Other", localPath: nil, githubFullName: "me/other")
        let card = try store.addCard(repositoryID: project.id, title: "Card")
        let url = "https://forums.swift.org/t/x/1"
        let first = try store.addReference(repositoryID: project.id, url: url, cardID: card.id)
        try store.addReference(repositoryID: other.id, url: url)
        let settled = try store.addReference(repositoryID: other.id, url: "https://example.com")
        try store.updateReference(id: settled.id, isOpen: false)

        let graph = try store.projectGraph(options: ProjectGraphOptions(readDependencies: false))
        let nodes = graph.nodes.filter { $0.kind == .reference }
        #expect(nodes.map(\.id) == [ProjectGraph.referenceNodeID(first.id)])
        #expect(nodes.first?.url?.absoluteString == url)
        #expect(Set(graph.edges.filter { $0.kind == .references }.map(\.source)) == [
            ProjectGraph.repositoryNodeID(project.id), ProjectGraph.repositoryNodeID(other.id), ProjectGraph.cardNodeID(card.id)
        ])
    }

    @Test func aProjectWithOnlyReferencesIsKept() throws {
        try store.addReference(repositoryID: project.id, url: "https://example.com")
        #expect(try store.pruneUnusedLocalRepositories(keeping: []) == 0)
    }

    @Test func tools() async throws {
        let connection = try await MCPTestConnection(store: store)
        let added = try await connection.callTool("add_reference", #"{"project":"App","url":"https://example.com/a","note":"because"}"#)
        #expect(!added.isError, "\(added.text)")
        let id = try #require(try store.references().first?.id)
        #expect(try await connection.callTool("get_project", #"{"project":"App"}"#).text.contains("because"))
        _ = try await connection.callTool("update_reference", #"{"reference_id":\#(id),"open":false}"#)
        #expect(try await !connection.callTool("get_project", #"{"project":"App"}"#).text.contains("because"))
        #expect(try await connection.callTool("list_references", #"{"project":"App"}"#).text.contains("because"))
        #expect(try await connection.callTool("add_reference", #"{"project":"App","url":"https://b.example","kind":"x"}"#).isError)
        _ = try await connection.callTool("delete_reference", #"{"reference_id":\#(id)}"#)
        #expect(try store.references().isEmpty)
        await connection.close()
    }
}
