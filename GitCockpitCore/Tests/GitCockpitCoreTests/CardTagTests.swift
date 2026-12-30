import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Tags from #words in cards")
struct CardTagTests {
    let store: CockpitStore
    let project: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        project = try store.upsertRepository(name: "App", localPath: "/code/app", githubFullName: "me/app")
    }

    private func names(ofCard id: Int64) throws -> [String] {
        let names = Dictionary(uniqueKeysWithValues: try store.tags().map { ($0.id, $0.name) })
        return (try store.cardTagIDs()[id] ?? []).compactMap { names[$0] }.sorted()
    }

    private func projectTags() throws -> [String] {
        let names = Dictionary(uniqueKeysWithValues: try store.tags().map { ($0.id, $0.name) })
        return (try store.repositoryTagIDs()[project.id] ?? []).compactMap { names[$0] }.sorted()
    }

    @Test("A hash right before a word is a tag", arguments: [
        ("#performance", ["performance"]),
        ("Fix #ui, (#game-boy) and #ui again, #UI too", ["ui", "game-boy"]),
        ("#Größe #日本 #snake_case #ios26 #2d", ["Größe", "日本", "snake_case", "ios26", "2d"]),
        ("Ends with a hyphen: #draft- and a dot: #done.", ["draft", "done"]),
        ("Words that look like hex: #add #cafe", ["add", "cafe"])
    ])
    func finds(text: String, expected: [String]) {
        #expect(HashTags.names(in: text) == expected)
    }

    @Test("Everything else with a hash is not", arguments: [
        "#12 and #12-fix, owner/repo#7",
        "# Title\n## Sub\n###### Deep",
        "Colors #FF8800, #ff8800cc, #fff, #ABC, #a1b",
        "`#inline` and ``#two `ticks` ``",
        "```swift\n#Preview { }\n#if DEBUG\n```",
        "~~~\n#tilde\n~~~",
        "```\n#never closed",
        "https://example.com/page#anchor [link](#section) [doc](guide.md#part)",
        "C#sharp &#x27; \\#escaped ##double"
    ])
    func ignores(text: String) {
        #expect(HashTags.names(in: text).isEmpty)
    }

    @Test func textAroundCodeIsStillRead() {
        #expect(HashTags.names(in: "#one\n```\n#code\n```\n#two `#x` #three") == ["one", "two", "three"])
    }

    @Test func cardTagsFollowTheTextAndShowOnTheProject() throws {
        let gameBoy = try store.createTag(name: "Game Boy", red: 0, green: 0, blue: 0)
        let own = try store.createTag(name: "Own", red: 0, green: 0, blue: 0)
        try store.setTags([own.id], forRepository: project.id)

        let card = try store.addCard(repositoryID: project.id, title: "Emulator #game-boy", body: "slow #Performance")
        #expect(try names(ofCard: card.id) == ["Game Boy", "Performance"])
        #expect(try store.tags().filter { $0.name.lowercased().contains("game") } == [gameBoy])
        #expect(try projectTags() == ["Game Boy", "Own", "Performance"])
        #expect(try store.assignedTagIDs()[project.id] == [own.id])

        // Another card, done, names one of them: it stays on the project.
        let done = try store.addCard(repositoryID: project.id, title: "Old #performance", status: .done)
        try store.updateCard(id: card.id, title: "Emulator", body: "slow")
        #expect(try names(ofCard: card.id).isEmpty)
        #expect(try projectTags() == ["Own", "Performance"])
        try store.deleteCard(id: done.id)
        #expect(try projectTags() == ["Own"])
        // The tag itself stays, in its own color.
        let performance = try #require(try store.tag(named: "performance"))
        #expect(TagColor.palette.contains(TagColor(red: performance.red, green: performance.green, blue: performance.blue)))
    }

    @Test func builtInTagsAreNotSetByCards() throws {
        let favorite = try store.favoriteTag()
        let latest = try #require(try store.tags().first { $0.autoTag == .latest })
        let card = try store.addCard(repositoryID: project.id, title: "#\(favorite.name) #\(latest.name)")
        #expect(try names(ofCard: card.id).isEmpty)
        #expect(try projectTags().isEmpty)
    }

    @Test func importedIssuesAreNotReadUntilTheirTextChanges() throws {
        let issue = GitHubOpenIssue(number: 3, title: "Crash #foo", body: "#bar", htmlURL: URL(string: "https://github.com/me/app/issues/3")!)
        let card = try #require(try store.importIssues([issue], repositoryID: project.id).first)
        #expect(try names(ofCard: card.id).isEmpty)
        try store.updateCard(id: card.id, title: card.title, body: card.body)
        #expect(try names(ofCard: card.id).isEmpty)
        try store.updateCard(id: card.id, body: "Mine: #crash")
        #expect(try names(ofCard: card.id) == ["crash", "foo"])
    }

    @Test func searchAndGraphKnowCardTags() throws {
        let card = try store.addCard(repositoryID: project.id, title: "Tune #performance")
        try store.addCard(repositoryID: project.id, title: "performance without a tag")
        let results = try store.search("#perf")
        #expect(results.cards.map(\.id) == [card.id])
        #expect(results.projects.map(\.id) == [project.id])

        let tag = try #require(try store.tag(named: "#performance"))
        let graph = try store.projectGraph(options: ProjectGraphOptions(readDependencies: false))
        let sources = graph.edges.filter { $0.kind == .tagged && $0.target == ProjectGraph.tagNodeID(tag.id) }.map(\.source)
        #expect(Set(sources) == [ProjectGraph.cardNodeID(card.id), ProjectGraph.repositoryNodeID(project.id)])
    }

    @Test func addsAndRemovesProjectTagsByName() throws {
        try store.setTags([try store.createTag(name: "Keep").id], forRepository: project.id)
        let created = try store.addTags(["keep", "New One"], toRepository: project.id)
        #expect(created.map(\.name) == ["New One"])
        #expect(try projectTags() == ["Keep", "New One"])
        try store.removeTags(["new-one"], fromRepository: project.id)
        #expect(try projectTags() == ["Keep"])
        #expect(throws: CockpitError.self) { try store.removeTags(["nope"], fromRepository: project.id) }
        let latest = try #require(try store.tags().first { $0.autoTag == .latest })
        #expect(throws: CockpitError.self) { try store.addTags([latest.name], toRepository: project.id) }
    }

    @Test func hexColors() throws {
        let orange = try #require(TagColor(hex: "#ff8000"))
        #expect(orange.hex == "#FF8000")
        #expect(TagColor(hex: "FF80") == nil)
        #expect(TagColor(hex: "#GG8000") == nil)
    }

    @Test func toolsManageTags() async throws {
        let connection = try await MCPTestConnection(store: store)
        let made = try await connection.callTool("create_tag", ##"{"name":"Swift","color":"#F05138"}"##)
        #expect(!made.isError, "\(made.text)")
        #expect(try await connection.callTool("create_tag", #"{"name":"swift"}"#).isError)
        #expect(try await connection.callTool("create_tag", #"{"name":"X","color":"red"}"#).isError)

        _ = try await connection.callTool("add_card", ##"{"project":"App","title":"Port #kotlin"}"##)
        let tagged = try await connection.callTool("tag_project", #"{"project":"App","tags":["Swift"]}"#)
        #expect(!tagged.isError, "\(tagged.text)")
        #expect(try projectTags() == ["Swift", "kotlin"])
        let untagged = try await connection.callTool("untag_project", #"{"project":"App","tags":["Swift","kotlin"]}"#)
        #expect(untagged.text.contains("kotlin") && untagged.text.contains("from_cards"))
        #expect(try projectTags() == ["kotlin"])
        let list = try await connection.callTool("list_tags", "{}")
        #expect(list.text.contains("#F05138"))
        await connection.close()
    }
}
