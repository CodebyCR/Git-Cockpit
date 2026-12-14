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
        #expect(try store.tags().count == 1)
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
        let server = MCPServer(store: store, issues: IssueSyncService(store: store, tokenProvider: { nil }))
        func call(_ name: String, _ arguments: String) async throws -> String {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
            let response = try #require(await server.handle(line: line))
            let object = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
            let result = try #require(object["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == false, "\(result)")
            return try #require(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        }

        let written = try await call("write_agent_entry", #"{"project":"me/app","title":"Stand","content":"weiter mit X","agent":"Claude Code"}"#)
        #expect(written.contains(#""kind" : "handoff""#))

        let board = try await call("get_project", #"{"project":"App"}"#)
        #expect(board.contains("weiter mit X"))   // latest handoff in full
        #expect(board.contains(#""agents""#))

        _ = try await call("set_favorite", #"{"project":"App"}"#)
        let favorites = try await call("list_projects", #"{"favorites_only":true}"#)
        #expect(favorites.contains(#""favorite" : true"#))

        let prompt = try #require(await server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"prompts/get","params":{"name":"handoff","arguments":{"project":"App"}}}"#))
        #expect(prompt.contains("write_agent_entry"))
        let prompts = try #require(await server.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"prompts/list"}"#))
        #expect(prompts.contains("start_work") && prompts.contains("clean_up_duplicates"))
    }
}
