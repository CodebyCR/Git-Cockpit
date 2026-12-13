//
//  CockpitWatcher.swift
//  GitCockpitCore
//
//  Event-driven change detection via Swift-Hotfolder (FSEvents): the database folder for edits made
//  by the CLI or MCP server, and every location for repositories that appear or disappear.
//

import Foundation
import Swift_Hotfolder

public actor CockpitWatcher {
    public enum Event: Sendable, Equatable {
        /// A file of the SQLite database changed (another process may have committed).
        case database
        /// A `.git` folder appeared or disappeared below a location: rescan the repositories.
        case repositories
    }

    /// Events in arrival order. Consumers should debounce `.repositories` (a clone writes many files).
    public nonisolated let events: AsyncStream<Event>

    private let continuation: AsyncStream<Event>.Continuation
    private var watched: [String: (hotfolder: Hotfolder, task: Task<Void, Never>)] = [:]
    private var databaseFolder: String?
    private var databaseName = "cockpit.sqlite"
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
            if let config = try WatcherConfig(
                createNonExistingFolders: false,
                watchInterval: 0.3,
                maxHotfolderCount: 64,
                enumerationOptions: []
            ) {
                try? await watcher.setup(config)
            }
            isConfigured = true
        }

        databaseFolder = database.map { CockpitStore.canonicalPath($0.deletingLastPathComponent().path) }
        databaseName = database?.lastPathComponent ?? databaseName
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

    public func stop() async {
        for entry in watched.values {
            entry.task.cancel()
            await HotfolderWatcher.shared.remove(entry.hotfolder)
        }
        watched.removeAll()
    }

    // MARK: Classification

    private func handle(_ change: Change) {
        if let event = Self.event(for: change, databaseFolder: databaseFolder, databaseName: databaseName) {
            continuation.yield(event)
        }
    }

    /// `databaseName` also matches its `-wal` and `-shm` companions.
    static func event(for change: Change, databaseFolder: String?, databaseName: String) -> Event? {
        let url: URL
        switch change {
        case .created(let changed), .modified(let changed), .deleted(let changed): url = changed
        }

        if url.deletingLastPathComponent().path == databaseFolder, url.lastPathComponent.hasPrefix(databaseName) {
            return .database
        }
        // Only the repository root matters: a new or removed `.git`, not every file inside it.
        if url.lastPathComponent == ".git" {
            if case .modified = change { return nil }
            return .repositories
        }
        return nil
    }
}
