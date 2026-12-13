import Foundation
import Swift_Hotfolder
import Testing
@testable import GitCockpitCore

@Suite("Change watching")
struct CockpitWatcherTests {
    @Test("Database files and .git folders are classified, everything else is ignored")
    func classification() {
        let folder = "/Users/test/Library/Application Support/GitCockpit"
        func event(_ change: Change) -> CockpitWatcher.Event? {
            CockpitWatcher.event(for: change, databaseFolder: folder, databaseName: "cockpit.sqlite")
        }

        #expect(event(.modified(URL(fileURLWithPath: folder + "/cockpit.sqlite-wal"))) == .database)
        #expect(event(.modified(URL(fileURLWithPath: folder + "/cockpit.sqlite"))) == .database)
        #expect(event(.modified(URL(fileURLWithPath: folder + "/other.sqlite"))) == nil)
        #expect(event(.created(URL(fileURLWithPath: "/Code/new-repo/.git"))) == .repositories)
        #expect(event(.deleted(URL(fileURLWithPath: "/Code/old-repo/.git"))) == .repositories)
        #expect(event(.modified(URL(fileURLWithPath: "/Code/repo/.git"))) == nil)
        #expect(event(.created(URL(fileURLWithPath: "/Code/repo/Sources/main.swift"))) == nil)
    }

    @Test("A new clone in a location and a database write arrive as events", .timeLimit(.minutes(1)))
    func liveEvents() async throws {
        let root = URL(fileURLWithPath: CockpitStore.canonicalPath(FileManager.default.temporaryDirectory.path))
            .appending(path: "gitcockpit-watch-\(UUID().uuidString)")
        let location = root.appending(path: "Code")
        let databaseFolder = root.appending(path: "Support")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: databaseFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let watcher = CockpitWatcher()
        try await watcher.watch(database: databaseFolder.appending(path: "cockpit.sqlite"), locations: [location.path])

        let received = Task {
            var events: Set<CockpitWatcher.Event> = []
            for await event in watcher.events {
                events.insert(event)
                if events.count == 2 { break }
            }
            return events
        }

        try await Task.sleep(for: .milliseconds(400))
        let clone = location.appending(path: "fresh/.git")
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: databaseFolder.appending(path: "cockpit.sqlite-wal"))

        let events = await received.value
        #expect(events == [.database, .repositories])
        await watcher.stop()
    }
}

extension CockpitWatcher.Event: Hashable {}
