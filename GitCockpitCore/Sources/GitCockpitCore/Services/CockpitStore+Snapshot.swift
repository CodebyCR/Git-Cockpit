//
//  CockpitStore+Snapshot.swift
//  GitCockpitCore
//
//  Bulk reads and writes for the app, executed on the concurrent pool so the
//  caller's actor (in the app: the main actor) never waits for SQLite.
//

import Foundation

/// Everything the app's library shows, read together.
public struct CockpitSnapshot: Sendable {
    public let searchPaths: [SearchPath]
    public let tags: [Tag]
    public let repositories: [RepositoryWrapper]
    /// Tag ids per project id, including the tags of its cards.
    public let repositoryTagIDs: [Int64: [Int64]]
    /// Tag ids per project id, only those assigned to the project itself.
    public let assignedTagIDs: [Int64: [Int64]]
    /// The board's columns, left to right.
    public let columns: [BoardColumn]
    /// Card counts per status and project id.
    public let cardCounts: [Int64: [CardStatus: Int]]
    /// Number of agent entries (handoffs, plans, …) per project id.
    public let agentEntryCounts: [Int64: Int]
    /// Clones that scans skip.
    public let ignoredPaths: [IgnoredPath]
    /// Notes that apply to all projects, by title.
    public let sharedNotes: [SharedNote]
    /// `PRAGMA data_version` at the time of the read, to spot later commits of other processes.
    public let dataVersion: Int64
}

/// A clone found by the scanner, as it should be registered as a project.
public struct LocalRepositoryRecord: Sendable, Hashable {
    public let name: String
    public let localPath: String
    public let githubFullName: String?

    public init(name: String, localPath: String, githubFullName: String?) {
        self.name = name
        self.localPath = localPath
        self.githubFullName = githubFullName
    }
}

extension CockpitStore {
    /// Reads search paths, tags, projects, tag assignments and card counts.
    /// `@concurrent`: runs off the caller's actor. The connection is thread-safe.
    @concurrent
    public func snapshot() async throws -> CockpitSnapshot {
        // One read transaction: a scan or an MCP write committing halfway through must not leave
        // e.g. tag assignments pointing at projects the snapshot doesn't contain.
        try database.read {
            CockpitSnapshot(
                searchPaths: try searchPaths(),
                tags: try tags(),
                repositories: try repositories(),
                repositoryTagIDs: try repositoryTagIDs(),
                assignedTagIDs: try assignedTagIDs(),
                columns: try columns(),
                cardCounts: try cardCounts(),
                agentEntryCounts: try agentEntryCounts(),
                ignoredPaths: try ignoredPaths(),
                sharedNotes: try sharedNotes(),
                dataVersion: dataVersion()
            )
        }
    }

    /// Registers every scanned clone as a project and removes empty projects of clones that are
    /// gone, in one transaction (one commit instead of one per repository).
    @concurrent
    public func syncLocalRepositories(_ records: [LocalRepositoryRecord]) async throws {
        try database.transaction {
            // The scan may have started before a project was removed.
            let ignored = Set(try ignoredPaths().map(\.path))
            let records = records.filter { !ignored.contains($0.localPath) }
            for record in records {
                try upsertRepository(name: record.name, localPath: record.localPath, githubFullName: record.githubFullName)
            }
            try pruneUnusedLocalRepositories(keeping: Set(records.map(\.localPath)))
        }
    }
}
