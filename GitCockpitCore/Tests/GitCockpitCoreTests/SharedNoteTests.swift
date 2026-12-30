import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Shared notes")
struct SharedNoteTests {
    let store: CockpitStore

    init() throws { store = try CockpitStore.inMemory() }

    @Test func storesChangesAndFindsNotes() async throws {
        let devices = try store.addSharedNote(title: " Test devices ", content: "iPhone 17, iOS 27")
        try store.addSharedNote(title: "CI", content: "Run act locally")
        #expect(try store.sharedNotes().map(\.title) == ["CI", "Test devices"])

        try store.updateSharedNote(id: devices.id, content: "iPhone 17, iOS 27.2")
        #expect(try store.sharedNote(id: devices.id).title == "Test devices")
        #expect(try store.search("ios 27.2").sharedNotes.map(\.id) == [devices.id])
        #expect(try await store.snapshot().sharedNotes.count == 2)

        try store.deleteSharedNote(id: devices.id)
        #expect(throws: CockpitError.self) { try store.sharedNote(id: devices.id) }
        #expect(throws: CockpitError.self) { try store.addSharedNote(title: "  ") }
    }

    @Test func toolsAndProjectHint() async throws {
        try store.upsertRepository(name: "App", localPath: "/code/app", githubFullName: nil)
        let connection = try await MCPTestConnection(store: store)
        let written = try await connection.callTool("write_shared_note", #"{"title":"Devices","content":"secret-free text"}"#)
        #expect(!written.isError, "\(written.text)")
        let id = try #require(try store.sharedNotes().first?.id)

        let board = try await connection.callTool("get_project", #"{"project":"App"}"#).text
        #expect(board.contains("shared_notes") && board.contains("Devices") && !board.contains("secret-free text"))
        #expect(try await connection.callTool("read_shared_note", #"{"note_id":\#(id)}"#).text.contains("secret-free text"))

        _ = try await connection.callTool("write_shared_note", #"{"note_id":\#(id),"title":"Test devices"}"#)
        #expect(try store.sharedNote(id: id).content == "secret-free text")
        #expect(try await connection.callTool("write_shared_note", #"{"content":"no title"}"#).isError)
        #expect(try await !connection.callTool("delete_shared_note", #"{"note_id":\#(id)}"#).isError)
        #expect(try await connection.callTool("list_shared_notes", "{}").text == "[\n\n]")
        await connection.close()
    }
}
