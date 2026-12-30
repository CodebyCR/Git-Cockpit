//
//  CockpitWatcher.swift
//  GitCockpitCore
//
//  Event-driven change detection via Swift-Hotfolder (FSEvents): the database folder for edits made
//  by the CLI or MCP server, and every location for repositories that appear or disappear.
//

import Foundation
import Hotfolder

public actor CockpitWatcher {
    public enum Event: Sendable, Equatable {
        /// A file of the SQLite database changed (another process may have committed).
        case database
        /// A repository appeared, disappeared, moved or was replaced below a location: rescan the repositories.
        case repositories
    }

    /// Events in arrival order. Consumers should debounce `.repositories` (a clone writes many files).
    public nonisolated let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private var watched: [String: (hotfolder: Hotfolder, task: Task<Void, Never>)] = [:]
    private var databaseFolder: String?
    private var databaseName = "cockpit.sqlite"
    /// Canonical location paths: a `.git` only counts if it is not inside a dependency folder below one.
    private var locations: [String] = []
    /// Canonical paths of the clones the last scan found or skipped on purpose; nil before the first one.
    private var repositories: Set<String>?
    private var isConfigured = false

    public init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        continuation.finish()
    }

    /// Watches the folder of `database` (nil = in-memory, nothing to watch) and the given locations.
    /// Call again whenever the locations change; only the difference is applied.
    public func watch(database: URL?, locations: [String]) async throws {
        let watcher = HotfolderWatcher.shared
        if !isConfigured {
            // Folders are never created by the watcher; hidden entries are filtered here (`.git` matters).
            // No debouncing: it merges the changes of one item, but a burst here is many repositories with one
            // change each, and it would delay the database, too. The consumer waits until the changes of all
            // repositories settle before it rescans, and reloads only when `data_version` changed.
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

        databaseFolder = database.map { CockpitStore.canonicalPath($0.deletingLastPathComponent().path) }
        databaseName = database?.lastPathComponent ?? databaseName
        self.locations = locations.map(CockpitStore.canonicalPath)
        let wanted = Set(([databaseFolder].compactMap { $0 } + locations.map(CockpitStore.canonicalPath))
            .filter { FileManager.default.fileExists(atPath: $0) })

        for (path, entry) in watched where !wanted.contains(path) {
            entry.task.cancel()
            await watcher.remove(entry.hotfolder)
            watched[path] = nil
        }
        for path in wanted where watched[path] == nil {
            let hotfolder = Hotfolder(at: URL(fileURLWithPath: path, isDirectory: true))
            let task = Task { [weak self] in
                for await change in hotfolder.changes {
                    await self?.handle(change)
                }
            }
            watched[path] = (hotfolder, task)
            if case .failure(let error) = await watcher.add(hotfolder) {
                task.cancel()
                watched[path] = nil
                throw error
            }
        }

        if !watched.isEmpty {
            try await watcher.startWatching()
        }
    }

    /// Tells the watcher which clones are known. A folder that is moved arrives as one change of that folder,
    /// without any for the `.git` inside, so moves are noticed by comparing with these.
    public func setRepositories(_ paths: some Sequence<String> & Sendable) {
        repositories = Set(paths.map(CockpitStore.canonicalPath))
    }

    public func stop() async {
        for entry in watched.values {
            entry.task.cancel()
            await HotfolderWatcher.shared.remove(entry.hotfolder)
        }
        watched.removeAll()
    }

    // MARK: Classification

    private func handle(_ change: Change) {
        if let event = Self.event(
            for: change, databaseFolder: databaseFolder, databaseName: databaseName, locations: locations,
            repositories: repositories
        ) {
            continuation.yield(event)
        }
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
