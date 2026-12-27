import Foundation
import MCP
import Testing
@testable import GitCockpitCore
@testable import GitCockpitMCP

@Suite("MCPServer")
struct MCPServerTests {
    let store: CockpitStore

    init() throws {
        store = try CockpitStore.inMemory()
    }

    /// Calls a tool on a fresh connection.
    private func callTool(_ name: String, _ arguments: String) async throws -> (text: String, isError: Bool) {
        let connection = try await MCPTestConnection(store: store)
        let result = try await connection.callTool(name, arguments)
        await connection.close()
        return result
    }

    @Test func handshakeReportsServerInfoAndInstructions() async throws {
        let connection = try await MCPTestConnection(store: store)
        #expect(connection.info.serverInfo?.name == "gitcockpit")
        #expect(connection.info.instructions?.contains("Agents column") == true)
        #expect(connection.info.capabilities.tools != nil)
        #expect(connection.info.capabilities.prompts != nil)
        await connection.close()
    }

    @Test func listsAllToolsAndPrompts() async throws {
        let connection = try await MCPTestConnection(store: store)
        let tools = try await connection.client.listTools().tools
        #expect(tools.map(\.name) == MCPServer.tools.map(\.name))
        #expect(tools.allSatisfy { $0.inputSchema.objectValue?["type"] == "object" })
        let addCard = try #require(tools.first { $0.name == "add_card" })
        #expect(addCard.inputSchema.objectValue?["required"] == ["project", "title"])
        #expect(tools.first { $0.name == "delete_card" }?.annotations.destructiveHint == true)

        let prompts = try await connection.client.listPrompts().prompts
        #expect(prompts.map(\.name) == MCPServer.prompts.map(\.name))
        let text = try await connection.promptText("start_work", ["project": "cockpit", "count": "2"])
        #expect(text.contains("first 2 card(s)"))
        await connection.close()
    }

    @Test func unknownToolAndMissingPromptArgumentAreProtocolErrors() async throws {
        let connection = try await MCPTestConnection(store: store)
        await #expect(throws: MCPError.self) { try await connection.client.callTool(name: "nope") }
        await #expect(throws: MCPError.self) { try await connection.client.getPrompt(name: "handoff") }
        await #expect(throws: MCPError.self) {
            try await connection.client.getPrompt(name: "handoff", arguments: ["project": ""])
        }
        await connection.close()
    }

    @Test func cardWorkflowThroughTools() async throws {
        try store.upsertRepository(name: "cockpit", localPath: "/code/cockpit", githubFullName: "me/cockpit")

        let added = try await callTool("add_card", #"{"project":"me/cockpit","title":"Write tests","status":"backlog"}"#)
        #expect(!added.isError)
        let cardID = try #require(try store.cards(repositoryID: 1).first?.id)

        let moved = try await callTool("update_card", #"{"card_id":\#(cardID),"status":"in_progress"}"#)
        #expect(!moved.isError)
        #expect(try store.card(id: cardID).status == .inProgress)

        let notes = try await callTool("set_project_notes", #"{"project":"cockpit","notes":"Remember the MCP docs"}"#)
        #expect(notes.text == "Remember the MCP docs")

        let board = try await callTool("get_project", #"{"project":"/code/cockpit"}"#)
        #expect(board.text.contains("Write tests"))
        #expect(board.text.contains(#""in_progress""#))

        let list = try await callTool("list_projects", #"{"query":"cock"}"#)
        #expect(list.text.contains("me/cockpit"))
    }

    @Test func toolErrorsAreReportedAsResults() async throws {
        let missing = try await callTool("get_project", #"{"project":"does-not-exist"}"#)
        #expect(missing.isError)

        try store.upsertRepository(name: "local-only", localPath: "/local", githubFullName: nil)
        let card = try store.addCard(repositoryID: 1, title: "No remote")
        let issue = try await callTool("create_issue_from_card", #"{"card_id":\#(card.id)}"#)
        #expect(issue.isError)
        #expect(issue.text.contains("not linked to a GitHub repository"))
    }

    @Test func movesARepositoryThroughTheTool() async throws {
        let root = URL(fileURLWithPath: CockpitStore.canonicalPath(
            FileManager.default.temporaryDirectory.appending(path: "gitcockpit-mcp-\(UUID().uuidString)").path
        ))
        let repository = root.appending(path: "from/app")
        try FileManager.default.createDirectory(at: repository.appending(path: ".git"), withIntermediateDirectories: true)
        try "[core]\n".write(to: repository.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appending(path: "to"), withIntermediateDirectories: true)
        _ = try await callTool("add_repository", #"{"path":"\#(repository.path)"}"#)

        let result = try await callTool("move_repository", #"{"project":"app","folder":"\#(root.path)/to"}"#)

        #expect(!result.isError)
        #expect(result.text.contains("to/app"))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "to/app/.git/config").path))
    }

    @Test func renamesARepositoryThroughTheTool() async throws {
        let root = URL(fileURLWithPath: CockpitStore.canonicalPath(
            FileManager.default.temporaryDirectory.appending(path: "gitcockpit-mcp-\(UUID().uuidString)").path
        ))
        let repository = root.appending(path: "Code/OldName")
        try FileManager.default.createDirectory(at: repository.appending(path: ".git"), withIntermediateDirectories: true)
        try "[core]\n".write(to: repository.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        _ = try await callTool("add_repository", #"{"path":"\#(repository.path)"}"#)

        let result = try await callTool(
            "move_repository",
            #"{"project":"OldName","folder":"\#(root.path)/Code","name":"NewName"}"#
        )

        #expect(!result.isError)
        #expect(result.text.contains("Code/NewName"))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Code/NewName/.git/config").path))
    }

    @Test func graphAndLinksThroughTools() async throws {
        let app = try store.upsertRepository(name: "Coffee-Lover", localPath: nil, githubFullName: "me/coffee-lover")
        let kit = try store.upsertRepository(name: "Coffee-Kit", localPath: nil, githubFullName: "me/coffee-kit")
        try store.upsertRepository(name: "Unrelated", localPath: nil, githubFullName: "me/unrelated")
        let card = try store.addCard(repositoryID: app.id, title: "Brew timer")
        let kitCard = try store.addCard(repositoryID: kit.id, title: "Timer API")

        let linked = try await callTool("link_cards", #"{"card_id": \#(card.id), "target_card_id": \#(kitCard.id), "kind": "blocks"}"#)
        #expect(!linked.isError, "\(linked.text)")
        let link = try JSONDecoder.snakeCase.decode(CardLink.self, from: Data(linked.text.utf8))
        #expect(link.kind == .blocks)

        let bad = try await callTool("link_cards", #"{"card_id": \#(card.id), "target_project": "me/coffee-kit", "kind": "nope"}"#)
        #expect(bad.isError)
        #expect(bad.text.contains("relates, blocks, part_of"))

        let result = try await callTool("get_graph", #"{"project": "me/coffee-kit", "depth": 1}"#)
        #expect(!result.isError, "\(result.text)")
        let graph = try JSONDecoder.snakeCase.decode(ProjectGraph.self, from: Data(result.text.utf8))
        #expect(Set(graph.nodes.map(\.id)) == ["repository:\(kit.id)", "card:\(kitCard.id)"])
        let wide = try JSONDecoder.snakeCase.decode(
            ProjectGraph.self, from: Data(try await callTool("get_graph", #"{"project": "me/coffee-kit"}"#).text.utf8)
        )
        #expect(wide.edges.contains { $0.kind == .linked && $0.linkID == link.id })
        #expect(!wide.nodes.contains { $0.title == "Unrelated" })

        let removed = try await callTool("unlink_cards", #"{"link_id": \#(link.id)}"#)
        #expect(removed.text == "Deleted link #\(link.id).")
        #expect(try store.cardLinks().isEmpty)
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension JSONDecoder {
    /// Decodes what the MCP server encodes (snake_case keys, ISO 8601 dates).
    static var snakeCase: JSONDecoder {
        let decoder = JSONDecoder()
        // card_id → cardID, issue_url → issueURL (convertFromSnakeCase would make cardId).
        decoder.keyDecodingStrategy = .custom { keys in
            let parts = keys.last!.stringValue.split(separator: "_").map(String.init)
            let name = parts.enumerated().map { index, part in
                if index == 0 { return part }
                return ["id", "url"].contains(part) ? part.uppercased() : part.prefix(1).uppercased() + part.dropFirst()
            }.joined()
            return AnyKey(name)
        }
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
