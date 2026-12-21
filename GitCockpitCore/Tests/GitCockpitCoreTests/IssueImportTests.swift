import Foundation
import Testing
@testable import GitCockpitCore

@Suite("GitHub issues column")
struct IssueImportTests {
    private func issue(_ number: Int, _ title: String, pullRequest: Bool = false) -> GitHubOpenIssue {
        GitHubOpenIssue(
            number: number, title: title, body: "Body of \(number)",
            htmlURL: URL(string: "https://github.com/me/cockpit/issues/\(number)")!,
            isPullRequest: pullRequest
        )
    }

    @Test("Open issues land in the issues column, linked; known issues and pull requests are skipped")
    func importsOpenIssues() throws {
        let store = try CockpitStore.inMemory()
        let project = try store.upsertRepository(name: "cockpit", localPath: nil, githubFullName: "me/cockpit")
        let existing = try store.addCard(repositoryID: project.id, title: "Already on the board", status: .todo)
        let url = try #require(URL(string: "https://github.com/me/cockpit/issues/1"))
        try store.linkIssue(cardID: existing.id, number: 1, url: url, state: .open)

        let imported = try store.importIssues(
            [issue(1, "Known"), issue(2, "New bug"), issue(3, "A pull request", pullRequest: true), issue(4, "  ")],
            repositoryID: project.id
        )
        #expect(imported.map(\.issueNumber) == [2, 4])
        #expect(imported.allSatisfy { $0.status == .issues && $0.issueState == .open })
        #expect(imported.first?.body == "Body of 2")
        #expect(imported.last?.title == "#4")  // an empty title falls back to the number

        // Importing again adds nothing, even after a card was sorted into another column.
        try store.moveCard(id: imported[0].id, to: .backlog)
        #expect(try store.importIssues([issue(2, "New bug")], repositoryID: project.id).isEmpty)
        #expect(try store.cards(repositoryID: project.id).count == 3)
    }

    @Test("The list endpoint's pull requests are recognized")
    func decodesPullRequests() throws {
        let json = Data("""
            [
              {"number": 7, "title": "Bug", "body": null, "state": "open",
               "html_url": "https://github.com/a/b/issues/7"},
              {"number": 8, "title": "PR", "body": "x", "state": "open", "html_url": "https://github.com/a/b/pull/8",
               "pull_request": {"url": "https://api.github.com/repos/a/b/pulls/8"}}
            ]
            """.utf8)
        let issues = try JSONDecoder().decode([GitHubOpenIssue].self, from: json)
        #expect(issues.map(\.isPullRequest) == [false, true])
        #expect(issues[0].body == nil)
    }

    @Test("Upgrading a v2 database keeps cards and the agent entries linked to them")
    func migratesFromVersion2() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gitcockpit-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "cockpit.sqlite")

        do {
            let database = try SQLiteDatabase(path: url.path)
            for sql in Schema.migrations.prefix(2) { try database.execute(sql) }
            try database.execute("PRAGMA user_version = 2;")
            try database.run(
                "INSERT INTO repository_wrapper (id, name, created_at, updated_at) VALUES (1, 'cockpit', 0, 0);"
            )
            try database.run(
                """
                INSERT INTO card (id, repository_id, title, status, position, issue_number, created_at, updated_at)
                VALUES (5, 1, 'Old card', 'in_progress', 0, 12, 0, 0);
                """
            )
            try database.run(
                """
                INSERT INTO agent_entry (repository_id, card_id, kind, title, created_at, updated_at)
                VALUES (1, 5, 'handoff', 'Handoff', 0, 0);
                """
            )
        }

        let store = try CockpitStore(url: url)
        #expect(try store.database.userVersion == Schema.migrations.count)
        let card = try store.card(id: 5)
        #expect(card.status == .inProgress && card.issueNumber == 12)
        #expect(try store.agentEntries(repositoryID: 1).first?.cardID == 5)
        #expect(try store.addCard(repositoryID: 1, title: "Issue", status: .issues).status == .issues)
        // Foreign keys are on again: deleting the card clears the link.
        try store.deleteCard(id: 5)
        #expect(try store.agentEntries(repositoryID: 1).first?.cardID == nil)
    }

    @Test("Upgrading a v3 database keeps its cards and accepts the publishing column")
    func migratesFromVersion3() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gitcockpit-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "cockpit.sqlite")

        do {
            let database = try SQLiteDatabase(path: url.path)
            for sql in Schema.migrations.prefix(2) { try database.execute(sql) }
            try database.execute("PRAGMA foreign_keys = OFF;")
            try database.execute(Schema.migrations[2])
            try database.execute("PRAGMA foreign_keys = ON;")
            try database.execute("PRAGMA user_version = 3;")
            try database.run(
                "INSERT INTO repository_wrapper (id, name, created_at, updated_at) VALUES (1, 'cockpit', 0, 0);"
            )
            try database.run(
                """
                INSERT INTO card (id, repository_id, title, status, position, created_at, updated_at)
                VALUES (7, 1, 'Imported issue', 'issues', 0, 0, 0);
                """
            )
            try database.run(
                """
                INSERT INTO agent_entry (repository_id, card_id, kind, title, created_at, updated_at)
                VALUES (1, 7, 'note', 'Note', 0, 0);
                """
            )
        }

        let store = try CockpitStore(url: url)
        #expect(try store.database.userVersion == Schema.migrations.count)
        #expect(try store.card(id: 7).status == .issues)
        #expect(try store.agentEntries(repositoryID: 1).first?.cardID == 7)
        let moved = try store.moveCard(id: 7, to: .publishing)
        #expect(moved.status == .publishing)
        #expect(try store.addCard(repositoryID: 1, title: "Screenshots", status: .publishing).status == .publishing)
    }
}
