//
//  CockpitWatcher.swift
//  GitCockpitCore
//
//  Event-driven change detection via Swift-Hotfolder (FSEvents): the database folder for edits made
//  by the CLI or MCP server, and every location for repositories that appear or disappear.
//

import Foundation
import Hotfolder
import Synchronization

public actor CockpitWatcher {
    public enum Event: Sendable, Equatable {
        /// A file of the SQLite database changed (another process may have committed).
        case database
        /// Repositories appeared, disappeared, moved or were replaced below the locations: rescan them.
        /// Arrives once for many changes, after they have settled.
        case repositories
    }

    /// Events in arrival order.
    public nonisolated let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private var watched: [String: Hotfolder] = [:]
    /// Read the changes of the watched folders; replaced together with them.
    private var tasks: [Task<Void, Never>] = []
    private var isConfigured = false

    /// What a change is compared with.
    private struct Scope {
        var databaseFolder: String?
        var databaseName = "cockpit.sqlite"
        /// Canonical location paths: a `.git` only counts if it is not inside a dependency folder below one.
        var locations: [String] = []
        /// Canonical paths of the clones the last scan found or skipped on purpose; nil before the first one.
        var repositories: Set<String>?
    }

    /// Behind a lock instead of in the actor: Swift-Hotfolder asks on its own queue which changes count.
    private nonisolated let scope = Mutex(Scope())

    public init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        continuation.finish()
    }

    /// Watches the folder of `database` (nil = in-memory, nothing to watch) and the given locations.
    /// Call again whenever the locations change, and rescan then: changes that are still settling are dropped.
    public func watch(database: URL?, locations: [String]) async throws {
        let watcher = HotfolderWatcher.shared
        if !isConfigured {
            // Folders are never created by the watcher; hidden entries are filtered here (`.git` matters).
            // No debouncing: it merges the changes of one item, but a burst here is many repositories with one
            // change each. Those are read in batches (`readChanges`), without delaying the database.
            let config = try WatcherConfig(
                createNonExistingFolders: false,
                watchInterval: 0.3,
                maxHotfolderCount: 64,
                enumerationOptions: [],
                debounceInterval: 0
            )
            // Fails only while the shared watcher already runs (with this configuration).
            try? await watcher.setup(config)
            isConfigured = true
        }

        let databaseFolder = database.map { CockpitStore.canonicalPath($0.deletingLastPathComponent().path) }
        let locations = locations.map(CockpitStore.canonicalPath)
        scope.withLock {
            $0.databaseFolder = databaseFolder
            $0.databaseName = database?.lastPathComponent ?? $0.databaseName
            $0.locations = locations
        }
        let wanted = Set(([databaseFolder].compactMap { $0 } + locations)
            .filter { FileManager.default.fileExists(atPath: $0) })

        let removed = watched.filter { !wanted.contains($0.key) }
        let added = wanted.subtracting(watched.keys).map { Hotfolder(at: URL(fileURLWithPath: $0, isDirectory: true)) }
        for (path, hotfolder) in removed {
            await watcher.remove(hotfolder)
            watched[path] = nil
        }
        // Read before the folders are added, so their first changes are not missed.
        readChanges(of: Array(watched.values) + added, databaseFolder: databaseFolder)
        for hotfolder in added {
            _ = try await watcher.add(hotfolder).get()
            watched[CockpitStore.canonicalPath(hotfolder.path.path)] = hotfolder
        }

        if !watched.isEmpty {
            try await watcher.startWatching()
        }
    }

    /// Reads the database folder at once and repositories in all folders together, once they have settled: a clone
    /// writes many files, sorting moves many clones, and a move from one location to another is one change.
    private func readChanges(of hotfolders: [Hotfolder], databaseFolder: String?) {
        tasks.forEach { $0.cancel() }
        let batches = Hotfolder.changes(in: hotfolders, settlingFor: .seconds(1)) { [weak self] change in
            self?.event(for: change) == .repositories
        }
        tasks = [Task { [continuation] in
            for await _ in batches { continuation.yield(.repositories) }
        }]
        for hotfolder in hotfolders where CockpitStore.canonicalPath(hotfolder.path.path) == databaseFolder {
            let changes = hotfolder.changes
            tasks.append(Task { [weak self, continuation] in
                for await change in changes where self?.event(for: change) == .database {
                    continuation.yield(.database)
                }
            })
        }
    }

    /// Tells the watcher which clones are known. A folder that is moved arrives as one change of that folder,
    /// without any for the `.git` inside, so moves are noticed by comparing with these.
    public func setRepositories(_ paths: some Sequence<String> & Sendable) {
        let known = Set(paths.map(CockpitStore.canonicalPath))
        scope.withLock { $0.repositories = known }
    }

    public func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        for hotfolder in watched.values {
            await HotfolderWatcher.shared.remove(hotfolder)
        }
        watched.removeAll()
    }

    // MARK: Classification

    private nonisolated func event(for change: Change) -> Event? {
        let scope = scope.withLock { $0 }
        return Self.event(
            for: change, databaseFolder: scope.databaseFolder, databaseName: scope.databaseName,
            locations: scope.locations, repositories: scope.repositories
        )
    }

    /// `databaseName` also matches its `-wal` and `-shm` companions.
    static func event(
        for change: Change, databaseFolder: String?, databaseName: String, locations: [String] = [],
        repositories: Set<String>? = nil
    ) -> Event? {
        let url = change.url

        if url.deletingLastPathComponent().path == databaseFolder, url.lastPathComponent.hasPrefix(databaseName) {
            return .database
        }
        // Only the `.git` folder itself matters, not every file inside it. `modified` counts, too: a clone
        // that was replaced quickly arrives like that. Commits, checkouts and fetches don't report the folder.
        if url.lastPathComponent == ".git" {
            return isIgnoredRepository(url.deletingLastPathComponent().path, locations: locations) ? nil : .repositories
        }
        return movesRepositories(url, locations: locations, repositories: repositories) ? .repositories : nil
    }

    /// True if a known clone was in `url`, which is gone, or if `url` is a folder with a clone that isn't known.
    /// Goes by what is on disk, not by the kind of change: an old folder moved here arrives as `modified`.
    private static func movesRepositories(_ url: URL, locations: [String], repositories: Set<String>?) -> Bool {
        guard let repositories else { return false }
        let path = url.path
        // Nearly every change is a file inside a clone.
        guard !repositories.contains(where: { path != $0 && CockpitStore.path(path, isInside: $0) }),
              !isIgnoredRepository(path, locations: locations)
        else { return false }
        guard FileManager.default.fileExists(atPath: path) else {
            return repositories.contains { CockpitStore.path($0, isInside: path) }
        }
        guard FileManager.default.directoryExists(atPath: path) else { return false }
        // The scanner's URLs drop `/private` from paths like `/private/var`.
        return !repositories.isSuperset(of: RepositoryScanner.repositoryRoots(below: url).map(CockpitStore.canonicalPath))
    }

    /// True for a `.git` the scanner would never find: below a hidden folder, build output or a dependency
    /// checkout (`.build/checkouts/…`, `node_modules`, DerivedData). Package builds create and remove these
    /// all the time, and every one of them used to trigger a full rescan.
    static func isIgnoredRepository(_ path: String, locations: [String]) -> Bool {
        let root = locations
            .filter { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            .max { $0.count < $1.count }
        let relative = root.map { String(path.dropFirst($0.count)) } ?? path
        return relative.split(separator: "/").contains { component in
            component.hasPrefix(".")
                || RepositoryScanner.skippedFolderNames.contains(String(component))
                || RepositoryScanner.isDerivedDataFolderName(String(component))
        }
    }
}
