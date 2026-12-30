import Foundation
import Hotfolder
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

    @Test("A replaced database file or .git folder (deleted, then created) is reported")
    func replacedItems() {
        func events(_ path: String) -> [CockpitWatcher.Event?] {
            let url = URL(fileURLWithPath: path)
            return [Change.deleted(url), .created(url)].map {
                CockpitWatcher.event(for: $0, databaseFolder: "/Support", databaseName: "cockpit.sqlite")
            }
        }

        #expect(events("/Support/cockpit.sqlite") == [.database, .database])
        #expect(events("/Code/repo/.git") == [.repositories, .repositories])
        // Git replaces files inside .git all the time (index, HEAD, refs).
        #expect(events("/Code/repo/.git/index") == [nil, nil])
    }

    @Test(".git folders in dependency checkouts and hidden folders don't trigger a rescan")
    func dependencyCheckoutsAreIgnored() {
        func event(_ path: String) -> CockpitWatcher.Event? {
            CockpitWatcher.event(
                for: .created(URL(fileURLWithPath: path)), databaseFolder: nil, databaseName: "cockpit.sqlite",
                locations: ["/Users/test/Library/Code"]
            )
        }

        // "Library" is in the location itself and must not count.
        #expect(event("/Users/test/Library/Code/app/.git") == .repositories)
        #expect(event("/Users/test/Library/Code/Swift/app/.git") == .repositories)
        #expect(event("/Users/test/Library/Code/app/.build/checkouts/dep/.git") == nil)
        #expect(event("/Users/test/Library/Code/web/node_modules/pkg/.git") == nil)
        #expect(event("/Users/test/Library/Code/app/.swiftpm/x/.git") == nil)
        #expect(event("/Users/test/Library/Code/App-abcdefghijklmnopqrstuvwxyzab/SourcePackages/a/.git") == nil)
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
