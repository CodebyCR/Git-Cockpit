import Foundation
@testable import GitCockpitCore
@testable import GitCockpitMCP
import Testing

@Suite("Favorites tag")
struct FavoritesTests {
    @Test("Every database has exactly one favorites tag, which cannot be deleted")
    func favoritesTagIsBuiltIn() throws {
        let store = try CockpitStore.inMemory()
        let favorite = try store.favoriteTag()
        #expect(favorite.isFavorite)
        #expect(try store.tags().filter(\.isFavorite).count == 1)

        #expect(throws: CockpitError.protectedTag(favorite.name)) { try store.deleteTag(id: favorite.id) }

        // Renaming is fine and keeps the marker.
        let renamed = try store.updateTag(id: favorite.id, name: "Stars", red: 1, green: 1, blue: 0)
        #expect(renamed.isFavorite)
        try store.ensureDefaultTags()
        #expect(try store.tags().filter(\.isFavorite).count == 1)
    }

    @Test("An existing tag called Favoriten is adopted instead of adding a second one")
    func adoptsExistingTag() throws {
        let store = try CockpitStore.inMemory()
        let favorite = try store.favoriteTag()
        try store.database.run("UPDATE tag SET system_key = NULL WHERE id = ?;", [favorite.id])
        try store.database.run("DELETE FROM tag WHERE id = ?;", [favorite.id])
        let own = try store.createTag(name: "favoriten", red: 0, green: 0, blue: 1)

        try store.ensureDefaultTags()

        #expect(try store.favoriteTag().id == own.id)
        #expect(try store.tags().filter { !$0.isAutomatic }.count == 1)
    }

    @Test func setFavoriteTogglesTheTag() throws {
        let store = try CockpitStore.inMemory()
        let project = try store.upsertRepository(name: "App", localPath: "/code/app", githubFullName: nil)
        try store.setFavorite(true, forRepository: project.id)
        try store.setFavorite(true, forRepository: project.id)
        #expect(try store.repositoryTagIDs()[project.id] == [try store.favoriteTag().id])
        try store.setFavorite(false, forRepository: project.id)
        #expect(try store.repositoryTagIDs()[project.id] == nil)
    }
}

@Suite("Agents column")
struct AgentEntryTests {
    let store: CockpitStore
    let project: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        project = try store.upsertRepository(name: "App", localPath: "/code/app", githubFullName: "me/app")
    }

    @Test func entriesAreStoredNewestFirstAndLinkedToCards() throws {
        let card = try store.addCard(repositoryID: project.id, title: "Feature")
        let plan = try store.addAgentEntry(repositoryID: project.id, kind: .plan, title: "Plan", content: "1. a", cardID: card.id)
        let handoff = try store.addAgentEntry(
            repositoryID: project.id, kind: .handoff, title: "Stand", content: "## Done", agent: "Claude Code", session: "https://claude.ai/code/abc"
        )

        #expect(try store.agentEntries(repositoryID: project.id).map(\.id) == [handoff.id, plan.id])
        #expect(try store.agentEntries(repositoryID: project.id, cardID: card.id).map(\.id) == [plan.id])
        #expect(try store.latestHandoff(repositoryID: project.id)?.id == handoff.id)
        #expect(handoff.sessionURL?.host == "claude.ai")
        #expect(try store.agentEntryCounts()[project.id] == 2)

        // Deleting the card keeps the entry, unlinked.
        try store.deleteCard(id: card.id)
        #expect(try store.agentEntry(id: plan.id).cardID == nil)
    }

    @Test func updatesValidateJSONAndCardOwnership() throws {
        let entry = try store.addAgentEntry(repositoryID: project.id, kind: .status, title: "Status", content: "")
        let updated = try store.updateAgentEntry(id: entry.id, content: #"{"step": 2}"#, format: .json)
        #expect(updated.format == .json)
        #expect(throws: CockpitError.self) { try store.updateAgentEntry(id: entry.id, content: "{nope") }

        let other = try store.upsertRepository(name: "Other", localPath: "/code/other", githubFullName: nil)
        let foreign = try store.addCard(repositoryID: other.id, title: "Elsewhere")
        #expect(throws: CockpitError.self) { try store.updateAgentEntry(id: entry.id, cardID: foreign.id) }
    }

    @Test func mcpToolsWriteAndReadEntries() async throws {
        let connection = try await MCPTestConnection(store: store)
        func call(_ name: String, _ arguments: String) async throws -> String {
            let result = try await connection.callTool(name, arguments)
            #expect(!result.isError, "\(result.text)")
            return result.text
        }

        let written = try await call("write_agent_entry", #"{"project":"me/app","title":"Stand","content":"weiter mit X","agent":"Claude Code"}"#)
        #expect(written.contains(#""kind" : "handoff""#))

        let board = try await call("get_project", #"{"project":"App"}"#)
        #expect(board.contains("weiter mit X"))   // latest handoff in full
        #expect(board.contains(#""agents""#))

        _ = try await call("set_favorite", #"{"project":"App"}"#)
        let favorites = try await call("list_projects", #"{"favorites_only":true}"#)
        #expect(favorites.contains(#""favorite" : true"#))

        let prompt = try await connection.promptText("handoff", ["project": "App"])
        #expect(prompt.contains("write_agent_entry"))
        let prompts = try await connection.client.listPrompts().prompts.map(\.name)
        #expect(prompts.contains("start_work") && prompts.contains("clean_up_duplicates"))
        await connection.close()
    }
}

@Suite("Automatic tags")
struct AutoTagTests {
    let store: CockpitStore

    init() throws { store = try CockpitStore.inMemory() }

    @Test func everyDatabaseHasTheAutomaticTags() throws {
        let keys = Set(try store.tags().compactMap(\.autoTag))
        #expect(keys == Set(AutoTag.allCases))
        #expect(throws: CockpitError.self) {
            try store.deleteTag(id: try store.tags().first { $0.autoTag == .stale }!.id)
        }
    }

    @Test func assignmentsFollowTheCommitActivity() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let day: TimeInterval = 86_400
        let activities: [Int64: RepositoryActivity] = [
            1: RepositoryActivity(lastCommit: now - 3_600, ownCommitsToday: 4, ownCommitsThisWeek: 9),
            2: RepositoryActivity(lastCommit: now - 2 * day, ownCommitsToday: 0, ownCommitsThisWeek: 12),
            3: RepositoryActivity(lastCommit: now - 30 * day, ownCommitsToday: 0, ownCommitsThisWeek: 0),
            4: RepositoryActivity(lastCommit: now - 400 * day, ownCommitsToday: 0, ownCommitsThisWeek: 0)
        ]
        let result = RepositoryActivity.assignments(activities, now: now)
        #expect(result[.latest] == [1, 2])
        #expect(result[.todaysFavorite] == [1])
        #expect(result[.weeksFavorite] == [1, 2])
        #expect(result[.stale] == [4])
    }

    @Test func manualTaggingKeepsAutomaticTags() throws {
        let project = try store.upsertRepository(name: "App", localPath: "/a", githubFullName: nil)
        let swift = try store.createTag(name: "Swift", red: 1, green: 0, blue: 0)
        #expect(try store.setAutoTags([.latest: [project.id]]))
        #expect(try store.setAutoTags([.latest: [project.id]]) == false)

        let latest = try store.tags().first { $0.autoTag == .latest }!
        // A tag picker that sends the manual tags only (or tries to set an automatic one) changes manual tags only.
        try store.setTags([swift.id], forRepository: project.id)
        #expect(Set(try store.repositoryTagIDs()[project.id] ?? []) == [swift.id, latest.id])
        try store.setTags([], forRepository: project.id)
        #expect(try store.repositoryTagIDs()[project.id] == [latest.id])
    }
}
