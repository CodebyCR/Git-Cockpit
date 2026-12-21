import Foundation
import Testing
@testable import GitCockpitCore
@testable import GitCockpitMCP

@Suite("Board columns")
struct BoardColumnTests {
    let store: CockpitStore

    init() throws {
        store = try CockpitStore.inMemory()
    }

    @Test("A new database has the built-in columns, Publishing included, in board order")
    func builtInColumns() throws {
        #expect(try store.columns().map(\.key) == [.issues, .backlog, .todo, .inProgress, .publishing, .done])
        #expect(try store.column(.publishing).color == .pink)
    }

    @Test("Added columns get a key from their title, unique, and take cards without a migration")
    func addsColumns() throws {
        let review = try store.addColumn(title: "Code Review", color: .teal, at: 4)
        #expect(review.key.rawValue == "code_review")
        #expect(try store.columns().map(\.key.rawValue)[4] == "code_review")
        #expect(try store.addColumn(title: "code review").key.rawValue == "code_review_2")
        #expect(try store.addColumn(title: "Übersetzung").key.rawValue == "ubersetzung")
        #expect(try store.addColumn(title: "✨").key.rawValue == "column")

        let project = try store.upsertRepository(name: "cockpit", localPath: "/code/cockpit", githubFullName: nil)
        let card = try store.addCard(repositoryID: project.id, title: "Look at it", status: review.key)
        #expect(card.status == review.key)
        #expect(try store.cardCounts()[project.id]?[review.key] == 1)
    }

    @Test("Renaming and recoloring keep the key; moving renumbers the others")
    func updatesAndMovesColumns() throws {
        let renamed = try store.updateColumn(.publishing, title: "Release", color: .red)
        #expect(renamed.key == .publishing && renamed.title == "Release" && renamed.color == .red)
        try store.moveColumn(.publishing, to: 0)
        #expect(try store.columns().map(\.key).prefix(2) == [.publishing, .issues])
        #expect(throws: CockpitError.self) { try store.updateColumn(.publishing, title: "  ") }
    }

    @Test("Only empty columns without behavior can be deleted; unknown columns are named in the error")
    func deletesColumns() throws {
        #expect(throws: CockpitError.self) { try store.deleteColumn(.done) }
        #expect(throws: CockpitError.self) { try store.deleteColumn(.todo) }

        let project = try store.upsertRepository(name: "cockpit", localPath: "/code/cockpit", githubFullName: nil)
        let card = try store.addCard(repositoryID: project.id, title: "Ship it", status: .publishing)
        #expect(throws: CockpitError.self) { try store.deleteColumn(.publishing) }
        try store.moveCard(id: card.id, to: .done)
        try store.deleteColumn(.publishing)
        #expect(!(try store.columns().map(\.key).contains(.publishing)))

        do {
            try store.moveCard(id: card.id, to: .publishing)
            Issue.record("Moving into a deleted column should fail.")
        } catch let error as CockpitError {
            #expect(error.localizedDescription.contains("in_progress"))
        }
    }

    @Test("Columns are managed through MCP, and get_project lists them in board order")
    func columnsThroughMCP() async throws {
        let connection = try await MCPTestConnection(store: store)
        try store.upsertRepository(name: "cockpit", localPath: "/code/cockpit", githubFullName: nil)

        let added = try await connection.callTool("add_column", #"{"title":"QA","color":"yellow","index":1}"#)
        #expect(!added.isError)
        let addedColumn = try JSONSerialization.jsonObject(with: Data(added.text.utf8)) as? [String: Any]
        #expect(addedColumn?["key"] as? String == "qa")
        let moved = try await connection.callTool("update_column", #"{"column":"qa","title":"Testing","index":5}"#)
        #expect(!moved.isError && moved.text.contains("Testing"))
        #expect(try store.columns()[5].key.rawValue == "qa")

        let card = try await connection.callTool("add_card", #"{"project":"cockpit","title":"Try it","status":"qa"}"#)
        #expect(!card.isError)
        let unknown = try await connection.callTool("add_card", #"{"project":"cockpit","title":"x","status":"nope"}"#)
        #expect(unknown.isError && unknown.text.contains("publishing"))

        let board = try await connection.callTool("get_project", #"{"project":"cockpit"}"#)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(board.text.utf8)) as? [String: Any])
        let columns = try #require(json["columns"] as? [[String: Any]])
        #expect(columns.compactMap { $0["key"] as? String }[5] == "qa")
        #expect((columns[5]["cards"] as? [Any])?.count == 1)

        let refused = try await connection.callTool("delete_column", #"{"column":"qa"}"#)
        #expect(refused.isError)
        let protected = try await connection.callTool("delete_column", #"{"column":"done"}"#)
        #expect(protected.isError)
        await connection.close()
    }
}
