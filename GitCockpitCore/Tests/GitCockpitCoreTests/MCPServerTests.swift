import Foundation
import Testing
@testable import GitCockpitCore
@testable import GitCockpitMCP

@Suite("MCPServer")
struct MCPServerTests {
    let store: CockpitStore

    init() throws {
        store = try CockpitStore.inMemory()
    }
    var server: MCPServer {
        MCPServer(store: store, issues: IssueSyncService(store: store, tokenProvider: { nil }))
    }

    private func call(_ json: String) async throws -> [String: Any] {
        let response = try #require(await server.handle(line: json))
        return try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    }

    private func callTool(_ name: String, _ arguments: String) async throws -> (text: String, isError: Bool) {
        let response = try await call(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#)
        let result = try #require(response["result"] as? [String: Any])
        let content = try #require((result["content"] as? [[String: Any]])?.first)
        return (content["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    @Test func initializeNegotiatesProtocolVersion() async throws {
        let response = try await call(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#)
        let result = try #require(response["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-03-26")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "gitcockpit")
        #expect(response["id"] as? Int == 1)
    }

    @Test func notificationsGetNoResponse() async {
        #expect(await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func unknownMethodAndParseErrors() async throws {
        let unknown = try await call(#"{"jsonrpc":"2.0","id":2,"method":"nope"}"#)
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)

        let garbage = try await call("not json")
        #expect((garbage["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    @Test func listsAllTools() async throws {
        let response = try await call(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
        let tools = try #require((response["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == MCPServer.tools.map(\.name))
        #expect(tools.allSatisfy { $0["inputSchema"] is [String: Any] })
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
}
