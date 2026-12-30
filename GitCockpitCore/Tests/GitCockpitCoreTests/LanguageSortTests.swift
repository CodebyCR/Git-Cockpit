import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Sort by language")
struct LanguageSortTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "sort-\(UUID().uuidString)").path

    func makeRepository(_ name: String, file: String, content: String) throws -> String {
        let path = root + "/inbox/" + name
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        try content.write(toFile: path + "/" + file, atomically: true, encoding: .utf8)
        return path
    }

    @Test func plansAndMovesRepositoriesIntoLanguageFolders() async throws {
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = try CockpitStore.inMemory()
        let app = try makeRepository("App", file: "main.swift", content: "print(\"hi\")\n")
        let tool = try makeRepository("Tool", file: "tool.py", content: "print('hi')\n")
        let docs = try makeRepository("Docs", file: "README.md", content: "# Docs\n")
        // An existing lowercase folder is reused for Python.
        try FileManager.default.createDirectory(atPath: root + "/python", withIntermediateDirectories: true)
        let project = try store.upsertRepository(name: "App", localPath: CockpitStore.canonicalPath(app), githubFullName: nil)
        try store.addCard(repositoryID: project.id, title: "Keep me")

        let plan = try await store.languageSortPlan(paths: [app, tool, docs], into: root)
        let byName = Dictionary(uniqueKeysWithValues: plan.map { ($0.projectName, $0) })
        #expect(byName["App"]?.language == "Swift")
        #expect(byName["App"]?.status == .move)
        #expect(byName["Tool"]?.destinationFolder?.hasSuffix("/python") == true)
        #expect(byName["Docs"]?.status == .unknownLanguage)

        let result = try store.applyLanguageSort(plan, root: root)
        #expect(result.filter { $0.status == .moved }.count == 2)
        let moved = try #require(try store.repository(id: project.id)?.localPath)
        #expect(moved.hasSuffix("/Swift/App"))
        #expect(try store.cards(repositoryID: project.id).map(\.title) == ["Keep me"])
        #expect(FileManager.default.fileExists(atPath: root + "/python/Tool"))
        // The root became a location, not each moved repository.
        #expect(try store.searchPaths().map(\.path) == [CockpitStore.canonicalPath(root)])

        let again = try await store.languageSortPlan(paths: [moved], into: root)
        #expect(again.first?.status == .alreadySorted)
    }

    @Test("A project that still has the destination path doesn't make the move fail")
    func movesOntoAStalePath() async throws {
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = try CockpitStore.inMemory()
        let app = CockpitStore.canonicalPath(try makeRepository("App", file: "main.swift", content: "print(1)\n"))
        let tool = CockpitStore.canonicalPath(try makeRepository("Tool", file: "main.swift", content: "print(1)\n"))
        let folder = CockpitStore.canonicalPath(root) + "/Swift/"
        let project = try store.upsertRepository(name: "App", localPath: app, githubFullName: nil)
        try store.addCard(repositoryID: project.id, title: "Mine")
        // Same path, folder gone: its board joins the moved project.
        let stale = try store.upsertRepository(name: "App", localPath: folder + "App", githubFullName: nil)
        try store.addCard(repositoryID: stale.id, title: "Old")
        try store.addAgentEntry(repositoryID: stale.id, kind: .handoff, title: "Handoff", content: "")
        // Same path, but another GitHub repository: it stays a project of its own.
        let toolProject = try store.upsertRepository(name: "Tool", localPath: tool, githubFullName: "me/tool")
        let other = try store.upsertRepository(name: "Tool", localPath: folder + "Tool", githubFullName: "you/tool")
        try store.addCard(repositoryID: other.id, title: "Theirs")

        let plan = try await store.languageSortPlan(paths: [app, tool], into: root)
        var progress: [String] = []
        let result = try store.applyLanguageSort(plan, root: root) { progress.append($0.projectName) }

        #expect(result.map(\.status) == [.moved, .moved])
        #expect(progress == ["App", "Tool"])
        #expect(try store.repository(id: stale.id) == nil)
        #expect(try store.repository(id: project.id)?.localPath == folder + "App")
        #expect(Set(try store.cards(repositoryID: project.id).map(\.title)) == ["Mine", "Old"])
        #expect(try store.agentEntries(repositoryID: project.id).map(\.title) == ["Handoff"])
        #expect(try store.repository(id: toolProject.id)?.localPath == folder + "Tool")
        let detached = try #require(try store.repository(id: other.id))
        #expect(detached.localPath == nil)
        #expect(try store.cards(repositoryID: other.id).map(\.title) == ["Theirs"])
    }

    @Test("Git repositories: the largest programming language wins, ignored and build files don't count")
    func languageFromTrackedFiles() async throws {
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = root + "/mixed"
        try FileManager.default.createDirectory(atPath: path + "/node_modules", withIntermediateDirectories: true)
        #expect(Git(path: path).runReportingErrors("init", "-q").succeeded)
        func write(_ file: String, bytes: Int) throws {
            try String(repeating: "x", count: bytes).write(toFile: path + "/" + file, atomically: true, encoding: .utf8)
        }
        try write("tool.py", bytes: 20)
        try write("run.sh", bytes: 10)
        try write("Makefile", bytes: 500)
        try write("node_modules/big.js", bytes: 900)
        try write("ignored.c", bytes: 900)
        try "ignored.c\n".write(toFile: path + "/.gitignore", atomically: true, encoding: .utf8)

        #expect(CockpitStore.trackedLanguageBytes(at: path) == ["Python": 20, "Shell": 10, "Makefile": 500])
        #expect(await CockpitStore.mainLanguage(at: path) == "Python")
    }
}
