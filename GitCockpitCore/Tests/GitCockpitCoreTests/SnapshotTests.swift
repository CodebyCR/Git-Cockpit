import Foundation
@testable import GitCockpitCore
import Testing

@Suite("Snapshot and bulk sync")
struct SnapshotTests {
    @Test("A snapshot contains paths, tags, assignments and card counts")
    func snapshotReadsEverything() async throws {
        let store = try CockpitStore.inMemory()
        try store.addSearchPath("/Users/me/Code")
        let project = try store.upsertRepository(name: "Tool", localPath: "/Users/me/Code/Tool", githubFullName: nil)
        let tag = try store.createTag(name: "Swift", red: 1, green: 0.5, blue: 0)
        try store.setTags([tag.id], forRepository: project.id)
        try store.addCard(repositoryID: project.id, title: "Ship it", status: .todo)
        try store.addCard(repositoryID: project.id, title: "Done already", status: .done)

        let snapshot = try await store.snapshot()

        #expect(snapshot.searchPaths.map(\.path) == ["/Users/me/Code"])
        // The favorites tag is built in.
        #expect(snapshot.tags.filter { !$0.isSystemTag }.map(\.name) == ["Swift"])
        #expect(snapshot.tags.contains { $0.isFavorite })
        #expect(snapshot.repositories.map(\.localPath) == ["/Users/me/Code/Tool"])
        #expect(snapshot.repositoryTagIDs[project.id] == [tag.id])
        #expect(snapshot.cardCounts[project.id] == [.todo: 1, .done: 1])
    }

    @Test("Syncing registers new clones and drops empty projects of vanished ones, but keeps content")
    func syncLocalRepositories() async throws {
        let store = try CockpitStore.inMemory()
        let gone = try store.upsertRepository(name: "Gone", localPath: "/code/gone", githubFullName: nil)
        let kept = try store.upsertRepository(name: "Kept", localPath: "/code/kept", githubFullName: nil)
        try store.addCard(repositoryID: kept.id, title: "Notes live here")

        try await store.syncLocalRepositories([
            LocalRepositoryRecord(name: "New", localPath: "/code/new", githubFullName: "team/new")
        ])

        let paths = Set(try store.repositories().compactMap(\.localPath))
        #expect(paths == ["/code/new", "/code/kept"])
        #expect(try store.repository(id: gone.id) == nil)
    }
}
