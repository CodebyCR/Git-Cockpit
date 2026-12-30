import Foundation
import Hotfolder
import Synchronization
import Testing
@testable import GitCockpitCore

/// One after another: they share `HotfolderWatcher.shared`, and changes get lost while another test adds or
/// removes a folder, because Swift-Hotfolder 2.2.0 then restarts its event stream.
@Suite("Change watching", .serialized)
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
        // A clone that was replaced within the latency of the watcher.
        #expect(event(.modified(URL(fileURLWithPath: "/Code/repo/.git"))) == .repositories)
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

    /// A location with a clone in `App` and one in `Group/Tool`; removed by the caller.
    private func makeLocation() throws -> String {
        let root = CockpitStore.canonicalPath(FileManager.default.temporaryDirectory.path) + "/watch-\(UUID().uuidString)"
        for clone in ["App", "Group/Tool"] { try makeClone(root + "/" + clone) }
        return root
    }

    private func makeClone(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: path + "/.git/config"))
    }

    @Test("Moved folders are noticed by the clones they contain")
    func movedFolders() throws {
        let root = try makeLocation()
        defer { try? FileManager.default.removeItem(atPath: root) }
        func event(_ change: (URL) -> Change, _ path: String, known: Set<String>?) -> CockpitWatcher.Event? {
            CockpitWatcher.event(
                for: change(URL(fileURLWithPath: root + "/" + path)), databaseFolder: nil, databaseName: "cockpit.sqlite",
                locations: [root], repositories: known
            )
        }
        let known: Set = [root + "/App", root + "/Group/Tool"]
        // Moved here: the clone itself or a folder around it. An old folder arrives as modified.
        #expect(event(Change.created, "App", known: [root + "/Group/Tool"]) == .repositories)
        #expect(event(Change.modified, "Group", known: [root + "/App"]) == .repositories)
        // Moved away.
        #expect(event(Change.deleted, "Old", known: known.union([root + "/Old"])) == .repositories)
        #expect(event(Change.deleted, "OldGroup", known: known.union([root + "/OldGroup/Deep/X"])) == .repositories)
        // Nothing new.
        #expect(event(Change.modified, "App", known: known) == nil)
        #expect(event(Change.modified, "Group", known: known) == nil)
        #expect(event(Change.deleted, "Old", known: known) == nil)
        #expect(event(Change.deleted, "App/Sources", known: known) == nil)
        // Before the first scan, which finds everything anyway.
        #expect(event(Change.created, "App", known: nil) == nil)
        // Build output.
        try makeClone(root + "/App-abcdefghijklmnopqrstuvwxyzab/SourcePackages/checkouts/Dep")
        #expect(event(Change.created, "App-abcdefghijklmnopqrstuvwxyzab/SourcePackages/checkouts", known: known) == nil)
    }

    /// Waits for a `.repositories` event, at most 5 seconds.
    private func reportsRepositories(_ watcher: CockpitWatcher, after action: () throws -> Void) async throws -> Bool {
        try action()
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await event in watcher.events where event == .repositories { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    @Test("Moving a clone out of or into a location arrives as event", .timeLimit(.minutes(1)))
    func liveMoves() async throws {
        let root = try makeLocation()
        let outside = root + "-outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        defer { for path in [root, outside] { try? FileManager.default.removeItem(atPath: path) } }

        // The folders' own creation must not be part of the stream.
        try await Task.sleep(for: .seconds(1))
        let out = CockpitWatcher()
        try await out.watch(database: nil, locations: [root])
        await out.setRepositories([root + "/App", root + "/Group/Tool"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await reportsRepositories(out) {
            try FileManager.default.moveItem(atPath: root + "/Group", toPath: outside + "/Group")
        })
        await out.stop()

        let back = CockpitWatcher()
        try await back.watch(database: nil, locations: [root])
        await back.setRepositories([root + "/App"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await reportsRepositories(back) {
            try FileManager.default.moveItem(atPath: outside + "/Group", toPath: root + "/Group")
        })
        await back.stop()
    }

    @Test("Many new clones in several locations are one event and don't delay the database", .timeLimit(.minutes(1)))
    func liveBurst() async throws {
        let roots = [try makeLocation(), try makeLocation()]
        let support = roots[0] + "-support"
        try FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true)
        defer { for path in roots + [support] { try? FileManager.default.removeItem(atPath: path) } }
        try await Task.sleep(for: .seconds(1))

        let watcher = CockpitWatcher()
        try await watcher.watch(database: URL(fileURLWithPath: support + "/cockpit.sqlite"), locations: [roots[0]])
        // The second location is added while the watcher runs.
        try await watcher.watch(database: URL(fileURLWithPath: support + "/cockpit.sqlite"), locations: roots)
        await watcher.setRepositories(roots.flatMap { [$0 + "/App", $0 + "/Group/Tool"] })
        try await Task.sleep(for: .milliseconds(500))

        let received = Mutex<[CockpitWatcher.Event]>([])
        let reader = Task { for await event in watcher.events { received.withLock { $0.append(event) } } }
        defer { reader.cancel() }
        for index in 0..<20 { try makeClone(roots[index % 2] + "/New\(index)") }
        try Data("x".utf8).write(to: URL(fileURLWithPath: support + "/cockpit.sqlite-wal"))

        try await Task.sleep(for: .seconds(4))
        let events = received.withLock { $0 }
        #expect(events.first == .database, "got \(events)")
        #expect(events.filter { $0 == .repositories }.count == 1, "got \(events)")
        await watcher.stop()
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
