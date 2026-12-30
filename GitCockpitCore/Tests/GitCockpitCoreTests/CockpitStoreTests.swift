import Foundation
import Testing
@testable import GitCockpitCore

@Suite("CockpitStore")
struct CockpitStoreTests {
    let store: CockpitStore

    init() throws {
        store = try CockpitStore.inMemory()
    }

    @Test func migratesToLatestSchema() throws {
        #expect(try store.database.userVersion == Schema.migrations.count)
    }

    @Test func searchPathsAreUnique() throws {
        try store.addSearchPath("/tmp/a")
        try store.addSearchPath("/tmp/a")
        try store.addSearchPath("/tmp/b")
        #expect(try store.searchPaths().map(\.path) == ["/tmp/a", "/tmp/b"])
    }

    @Test func tagsRejectDuplicatesAndEmptyNames() throws {
        try store.createTag(name: "Swift", red: 1, green: 0, blue: 0)
        #expect(throws: CockpitError.duplicate("tag 'swift'")) {
            try store.createTag(name: "swift", red: 0, green: 0, blue: 0)
        }
        #expect(throws: CockpitError.self) { try store.createTag(name: "  ", red: 0, green: 0, blue: 0) }
    }

    @Test func upsertMergesLocalAndGitHubProjects() throws {
        let remote = try store.upsertRepository(name: "cockpit", localPath: nil, githubFullName: "me/cockpit")
        try store.setNotes("remote notes", forRepository: remote.id)
        try store.addCard(repositoryID: remote.id, title: "From GitHub side")

        let local = try store.upsertRepository(name: "Cockpit", localPath: "/code/cockpit", githubFullName: nil)
        #expect(local.id != remote.id)
        try store.setNotes("local notes", forRepository: local.id)

        let merged = try store.upsertRepository(name: "Cockpit", localPath: "/code/cockpit", githubFullName: "me/cockpit")
        #expect(merged.id == local.id)
        #expect(merged.githubFullName == "me/cockpit")
        #expect(merged.notes == "local notes\n\nremote notes")
        #expect(try store.repositories().count == 1)
        #expect(try store.cards(repositoryID: merged.id).map(\.title) == ["From GitHub side"])
    }

    @Test func upsertLinksGitHubToExistingLocalProject() throws {
        let local = try store.upsertRepository(name: "app", localPath: "/code/app", githubFullName: nil)
        let linked = try store.upsertRepository(name: "app", localPath: "/code/app", githubFullName: "me/app")
        #expect(linked.id == local.id)
        #expect(try store.findRepository("ME/APP").id == local.id)
        #expect(try store.findRepository("/code/app").id == local.id)
        #expect(try store.findRepository("\(local.id)").id == local.id)
    }

    @Test func githubOnlyProjectIsClaimedByFirstClone() throws {
        let remote = try store.upsertRepository(name: "lib", localPath: nil, githubFullName: "me/lib")
        try store.addCard(repositoryID: remote.id, title: "Planned on GitHub")

        let clone = try store.upsertRepository(name: "lib", localPath: "/code/lib", githubFullName: "me/lib")
        #expect(clone.id == remote.id)
        #expect(clone.localPath == "/code/lib")
        #expect(try store.cards(repositoryID: clone.id).count == 1)
    }

    @Test func everyCloneGetsItsOwnProject() throws {
        let first = try store.upsertRepository(name: "app", localPath: "/code/app", githubFullName: "me/app")
        let second = try store.upsertRepository(name: "app-worktree", localPath: "/code/app-wt", githubFullName: "me/app")
        #expect(first.id != second.id)
        #expect(second.githubFullName == "me/app")

        // GitHub-only lookups resolve to an existing clone instead of creating a third project.
        let viaGitHub = try store.upsertRepository(name: "app", localPath: nil, githubFullName: "me/app")
        #expect(viaGitHub.id == first.id)
        #expect(try store.repositories().count == 2)
    }

    @Test func cardsAreOrderedAndMovable() throws {
        let project = try store.upsertRepository(name: "p", localPath: "/p", githubFullName: nil)
        let cardA = try store.addCard(repositoryID: project.id, title: "A")
        let cardB = try store.addCard(repositoryID: project.id, title: "B")
        let cardC = try store.addCard(repositoryID: project.id, title: "C")

        try store.moveCard(id: cardC.id, to: .todo, index: 0)
        #expect(try store.cards(repositoryID: project.id).map(\.title) == ["C", "A", "B"])

        let moved = try store.moveCard(id: cardA.id, to: .done)
        #expect(moved.status == .done)
        #expect(try store.cards(repositoryID: project.id).filter { $0.status == .todo }.map(\.id) == [cardC.id, cardB.id])

        try store.deleteCard(id: cardB.id)
        #expect(throws: CockpitError.notFound("card #\(cardB.id)")) { try store.card(id: cardB.id) }
    }

    @Test func pruningKeepsProjectsWithContent() throws {
        let kept = try store.upsertRepository(name: "kept", localPath: "/kept", githubFullName: nil)
        let gone = try store.upsertRepository(name: "gone", localPath: "/gone", githubFullName: nil)
        let withCard = try store.upsertRepository(name: "card", localPath: "/card", githubFullName: nil)
        let withNotes = try store.upsertRepository(name: "notes", localPath: "/notes", githubFullName: nil)
        let remoteOnly = try store.upsertRepository(name: "r", localPath: nil, githubFullName: "o/r")
        try store.addCard(repositoryID: withCard.id, title: "A")
        try store.setNotes("hi", forRepository: withNotes.id)

        #expect(try store.pruneUnusedLocalRepositories(keeping: ["/kept"]) == 1)
        let ids = Set(try store.repositories().map(\.id))
        #expect(ids == [kept.id, withCard.id, withNotes.id, remoteOnly.id])
        #expect(!ids.contains(gone.id))
    }

    @Test func pruningIgnoresAutomaticTags() throws {
        let gone = try store.upsertRepository(name: "gone", localPath: "/gone", githubFullName: nil)
        let favorite = try store.upsertRepository(name: "favorite", localPath: "/favorite", githubFullName: nil)
        let tagged = try store.upsertRepository(name: "tagged", localPath: "/tagged", githubFullName: nil)
        try store.setAutoTags([.latest: [gone.id, favorite.id, tagged.id]])
        try store.setFavorite(true, forRepository: favorite.id)
        try store.addTags(["Mine"], toRepository: tagged.id)

        #expect(try store.pruneUnusedLocalRepositories(keeping: []) == 1)
        #expect(Set(try store.repositories().map(\.id)) == [favorite.id, tagged.id])
    }

    @Test func deletingProjectCascades() throws {
        let project = try store.upsertRepository(name: "p", localPath: "/p", githubFullName: nil)
        let card = try store.addCard(repositoryID: project.id, title: "A")
        try store.deleteRepository(id: project.id)
        #expect(throws: CockpitError.self) { try store.card(id: card.id) }
    }

    @Test func fileDatabaseIsSharedBetweenConnections() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "cockpit-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let app = try CockpitStore(url: url)
        let cli = try CockpitStore(url: url)
        let before = app.dataVersion()

        let project = try cli.upsertRepository(name: "shared", localPath: "/shared", githubFullName: nil)
        try cli.addCard(repositoryID: project.id, title: "Written by MCP")

        #expect(app.dataVersion() != before)
        #expect(try app.cards(repositoryID: project.id).map(\.title) == ["Written by MCP"])
    }
}
