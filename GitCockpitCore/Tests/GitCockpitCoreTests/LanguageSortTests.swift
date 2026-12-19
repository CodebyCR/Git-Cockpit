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
}
