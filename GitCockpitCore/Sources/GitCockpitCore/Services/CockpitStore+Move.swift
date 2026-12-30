//
//  CockpitStore+Move.swift
//  GitCockpitCore
//
//  Moving or renaming a local clone while keeping its project
//  (notes, cards and tags) attached.
//

import Foundation

/// Result of `CockpitStore.moveLocalRepository(at:into:name:)`.
public struct MoveRepositoryResult: Sendable {
    public var oldPath: String
    public var newPath: String
    /// The location stored as search path for the new place, or nil if one already covers it.
    public var addedSearchPath: String?
    /// Nil if the clone is on the ignore list; it stays there with its new path.
    public var repository: RepositoryWrapper?
}

extension CockpitStore {
    /// Moves the repository at `path` into `folder` and points its project to the new path.
    /// The clone keeps its folder name unless `name` gives a new one; to only rename it, pass
    /// its current parent folder. If no location covers the new place, the repository itself
    /// becomes a location, so the app keeps showing it. The project's GitHub repository is read
    /// again from `origin`, so a renamed remote is picked up as well.
    ///
    /// The folder is moved first; if updating the database fails, it is moved back.
    @discardableResult
    public func moveLocalRepository(
        at path: String,
        into folder: String,
        name: String? = nil
    ) throws -> MoveRepositoryResult {
        let fileManager = FileManager.default
        let source = Self.canonicalPath(path)
        let destinationFolder = Self.canonicalPath(folder)

        guard fileManager.fileExists(atPath: URL(fileURLWithPath: source).appending(path: ".git").path) else {
            throw CockpitError.invalidInput("'\(source)' is not a git repository.")
        }
        guard fileManager.directoryExists(atPath: destinationFolder) else {
            throw CockpitError.invalidInput("'\(destinationFolder)' is not a folder.")
        }
        guard !Self.path(destinationFolder, isInside: source) else {
            throw CockpitError.invalidInput("A repository cannot be moved into itself.")
        }

        let folderName = try Self.validatedFolderName(name) ?? URL(fileURLWithPath: source).lastPathComponent
        let destination = URL(fileURLWithPath: destinationFolder).appending(path: folderName).path
        guard destination != source else {
            throw CockpitError.invalidInput("'\(source)' already is in '\(destinationFolder)' under that name.")
        }
        guard !fileManager.fileExists(atPath: destination) else {
            throw CockpitError.duplicate("'\(destination)'")
        }

        // Across volumes, FileManager copies and then removes the source.
        try fileManager.moveItem(atPath: source, toPath: destination)

        do {
            return try database.transaction {
                try relocateProject(from: source, to: destination)
            }
        } catch {
            try? fileManager.moveItem(atPath: destination, toPath: source)
            throw error
        }
    }

    /// Database part of a move: project path, plus the locations that pointed at the old place.
    private func relocateProject(from source: String, to destination: String) throws -> MoveRepositoryResult {
        let name = URL(fileURLWithPath: destination).lastPathComponent
        // An entry at the new place is left from a folder that is gone.
        try database.run("DELETE FROM ignored_path WHERE path = ?;", [destination])
        let wasIgnored = try database.run("UPDATE ignored_path SET path = ? WHERE path = ?;", [destination, source]) > 0
        let repository: RepositoryWrapper?
        if let existing = try self.repository(localPath: source) {
            try vacate(destination, for: existing)
            let githubFullName = GitRemote.originURL(ofRepositoryAt: destination).flatMap(GitRemote.gitHubFullName)
                ?? existing.githubFullName
            try database.run(
                """
                UPDATE repository_wrapper SET local_path = ?, name = ?, github_full_name = ?, updated_at = ?
                WHERE id = ?;
                """,
                [destination, name, githubFullName, Date.now, existing.id]
            )
            repository = try self.repository(id: existing.id)!
        } else if wasIgnored {
            repository = nil
        } else {
            repository = try registerLocalRepository(at: destination)
        }

        // A location that was the repository itself (or lay inside it) is obsolete now.
        for searchPath in try searchPaths() where Self.path(searchPath.path, isInside: source) {
            try removeSearchPath(id: searchPath.id)
        }

        let covered = try searchPaths().contains { Self.path(destination, isInside: $0.path) }
        let added = covered || wasIgnored ? nil : try addSearchPath(destination).path

        return MoveRepositoryResult(oldPath: source, newPath: destination, addedSearchPath: added, repository: repository)
    }

    /// Frees `path` (unique per project) for `project`. Another project can have it although nothing was
    /// there on disk: a clone deleted long ago whose tags or cards were kept, or a scan in another
    /// process that registered the moved folder before this move reached the database.
    func vacate(_ path: String, for project: RepositoryWrapper) throws {
        guard let occupant = try repository(localPath: path), occupant.id != project.id else { return }
        if let mine = project.githubFullName, let theirs = occupant.githubFullName,
           mine.caseInsensitiveCompare(theirs) != .orderedSame {
            // A different repository: it keeps its board, as a project without a local clone.
            try database.run(
                "UPDATE repository_wrapper SET local_path = NULL, updated_at = ? WHERE id = ?;",
                [Date.now, occupant.id]
            )
        } else {
            try merge(occupant, into: project)
        }
    }

    /// A new folder name for a clone: nil keeps the current one, otherwise it must be a single path component.
    static func validatedFolderName(_ name: String?) throws -> String? {
        guard let name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw CockpitError.invalidInput("'\(name)' is not a valid folder name.")
        }
        return trimmed
    }
}
