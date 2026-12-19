import Foundation
import MCP
import Testing
@testable import GitCockpitCore
@testable import GitCockpitMCP

/// A Git Cockpit MCP server on an in-memory transport, with an SDK client connected to it.
/// Each connection builds its own server: an SDK server accepts `initialize` only once.
struct MCPTestConnection {
    let client: Client
    let server: Server
    let info: Client.ConnectionInfo

    init(store: CockpitStore) async throws {
        server = await MCPServer(
            store: store, issues: IssueSyncService(store: store, tokenProvider: { nil })
        ).makeServer()
        let (clientTransport, serverTransport) = InMemoryTransport.makePair()
        try await server.start(transport: serverTransport)
        client = Client(name: "test-client", version: "1.0.0")
        info = try await client.connect(transport: clientTransport)
    }

    /// Calls a tool. `arguments` is a JSON object, as a client would send it.
    func callTool(_ name: String, _ arguments: String = "{}") async throws -> (text: String, isError: Bool) {
        let decoded = try JSONDecoder().decode([String: Value].self, from: Data(arguments.utf8))
        let result = try await client.callTool(name: name, arguments: decoded)
        return (result.content.compactMap(\.text).joined(), result.isError)
    }

    /// The text of the first message of a prompt.
    func promptText(_ name: String, _ arguments: [String: String] = [:]) async throws -> String {
        let result = try await client.getPrompt(name: name, arguments: arguments)
        return result.messages.compactMap { $0.content.text }.joined()
    }

    func close() async {
        await client.disconnect()
        await server.stop()
    }
}

extension ContentBlock {
    var text: String? {
        if case .text(let text, _, _) = self { return text }
        return nil
    }
}
