//
//  AppDataStoreTests.swift
//  Git CockpitTests
//

import Foundation
@testable import Git_Cockpit
import GitCockpitCore
import SwiftUI
import Testing

/// The state behind the UI, on an in-memory database.
@Suite("App data store", .timeLimit(.minutes(1)))
@MainActor
struct AppDataStoreSuite {
    private let store: CockpitStore
    private let data: AppDataStore

    init() throws {
        store = try CockpitStore.inMemory()
        data = AppDataStore(store: store)
    }

    /// Loading runs in the background; waits until its result has arrived.
    private func wait(until condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("The first load brings the columns and the built-in tags")
    func loads() async throws {
        try await wait { !data.columns.isEmpty }
        #expect(data.column(.done) != nil)
        #expect(data.favoriteTag != nil)
        #expect(data.autoTags.count == AutoTag.allCases.count)
        #expect(data.assignableTags.allSatisfy { !$0.isAutomatic })
    }

    @Test("A project that only exists on GitHub opens its board instead of the insights")
    func insightsNeedAClone() async throws {
        let project = try store.upsertRepository(name: "app", localPath: nil, githubFullName: "me/app")
        data.reload()
        try await wait { data.wrapper(id: project.id) != nil }

        data.openProject(project.id, tab: .insights)
        #expect(data.openedProjectID == project.id)
        #expect(data.projectTab == .board)

        data.openProject(project.id, tab: .notes)
        #expect(data.projectTab == .notes)
        data.closeProject()
        #expect(data.openedProjectID == nil)
    }

    @Test("Built-in tags cannot be deleted, own ones can; names stay unique")
    func tags() async throws {
        try await wait { data.favoriteTag != nil }
        data.deleteTag(try #require(data.favoriteTag))

        let own = try #require(data.createTag(name: "Client", components: .black))
        #expect(data.createTag(name: "client", components: .black) == nil)
        #expect(try store.tags().contains { $0.isFavorite })

        data.deleteTag(own)
        #expect(try !store.tags().contains { $0.id == own.id })
    }

    @Test("Favorites and open cards of a clone; done cards don't count")
    func clone() async throws {
        let repository = try TemporaryRepository()
        defer { repository.delete() }
        let model = try #require(repository.model)

        data.toggleFavorite(model)
        try await wait { data.isFavorite(model) }
        let project = try #require(data.wrapper(for: model))
        try store.addCard(repositoryID: project.id, title: "Open", status: .todo)
        try store.addCard(repositoryID: project.id, title: "Closed", status: .done)
        data.reload()
        try await wait { data.openCardCount(for: model) > 0 }
        #expect(data.openCardCount(for: model) == 1)

        data.toggleFavorite(model)
        try await wait { !data.isFavorite(model) }
    }
}

/// Tags have to stay inside the card or column they are shown in.
@Suite("Tag layout")
@MainActor
struct TagLayoutSuite {
    private let data: AppDataStore
    private let tags = ["Package", "Mechanical Sympathy", "Performance", "Week's Favorite"].enumerated().map {
        TagModel(id: Int64($0.offset + 1), name: $0.element, red: 0.5, green: 0.4, blue: 0.9)
    }

    init() throws {
        data = AppDataStore(store: try CockpitStore.inMemory())
    }

    private func size(of view: some View, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view.environment(data)).sizeThatFits(in: CGSize(width: width, height: 1000))
    }

    @Test("The tag row of a card never gets wider than the card", arguments: [60, 150, 232, 260, 400] as [CGFloat])
    func stripFits(width: CGFloat) {
        #expect(size(of: TagStrip(tags: tags), width: width).width <= width)
    }

    @Test("The tags in the inspector wrap together with the edit button")
    func inspectorWraps() {
        let view = MultiTagView(tags: tags, assigned: .constant(tags))
        let wide = size(of: view, width: 800)
        let narrow = size(of: view, width: 300)
        #expect(narrow.width <= 300)
        #expect(narrow.height > wide.height)
    }
}
