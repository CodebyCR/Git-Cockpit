//
//  CockpitStore+Locations.swift
//  GitCockpitCore
//
//  Managing locations, the folders that are scanned for repositories.
//

import Foundation

public struct Location: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public var path: String
    /// Projects whose clone is inside.
    public var projectCount: Int
    public var exists: Bool
}

public struct MoveLocationResult: Hashable, Codable, Sendable {
    public var oldPath: String
    public var newPath: String
    /// Projects that point to the new place now.
    public var movedProjects: Int
}

extension CockpitStore {
    public func locations() throws -> [Location] {
        let paths = try repositories().compactMap(\.localPath)
        return try searchPaths().map { location in
            Location(
                id: location.id, path: location.path,
                projectCount: paths.count { Self.path($0, isInside: location.path) },
                exists: FileManager.default.directoryExists(atPath: location.path)
            )
        }
    }

    /// The location with this id or path.
    public func findLocation(_ reference: String) throws -> Location {
        let path = Self.canonicalPath(reference)
        guard let match = try locations().first(where: {
            String($0.id) == reference || $0.path == reference || Self.canonicalPath($0.path) == path
        }) else { throw CockpitError.notFound("location '\(reference)'") }
        return match
    }

    /// Adds a folder as location and registers the repositories in it, except ignored ones.
    @discardableResult
    public func addLocation(at path: String) throws -> Location {
        let path = Self.canonicalPath(path)
        guard FileManager.default.directoryExists(atPath: path) else {
            throw CockpitError.invalidInput("'\(path)' is not a folder.")
        }
        return try database.transaction {
            let added = try addSearchPath(path)
            let ignored = Set(try ignoredPaths().map(\.path))
            for root in RepositoryScanner.repositoryRoots(below: URL(fileURLWithPath: path), skipping: ignored) {
                try registerLocalRepository(at: root)
            }
            return try findLocation(String(added.id))
        }
    }

    /// Moves the location's folder into `folder`, optionally under a new name, and repoints the location,
    /// everything it contains and the ignore list. Boards, notes and tags stay with their projects.
    ///
    /// The folder is moved first; if updating the database fails, it is moved back.
    @discardableResult
    public func moveLocation(id: Int64, into folder: String, name: String? = nil) throws -> MoveLocationResult {
        let fileManager = FileManager.default
        guard let location = try searchPaths().first(where: { $0.id == id }) else {
            throw CockpitError.notFound("location #\(id)")
        }
        let source = Self.canonicalPath(location.path)
        let destinationFolder = Self.canonicalPath(folder)
        guard fileManager.directoryExists(atPath: source) else {
            throw CockpitError.invalidInput("The folder '\(source)' does not exist.")
        }
        guard fileManager.directoryExists(atPath: destinationFolder) else {
            throw CockpitError.invalidInput("'\(destinationFolder)' is not a folder.")
        }
        guard !Self.path(destinationFolder, isInside: source) else {
            throw CockpitError.invalidInput("A location cannot be moved into itself.")
        }
        let folderName = try Self.validatedFolderName(name) ?? URL(fileURLWithPath: source).lastPathComponent
        let destination = URL(fileURLWithPath: destinationFolder).appending(path: folderName).path
        guard !fileManager.fileExists(atPath: destination) else { throw CockpitError.duplicate("'\(destination)'") }

        // Paths can be stored the way the location was added, or with symlinks resolved.
        func relocated(_ path: String) -> String? {
            for root in [source, location.path] where Self.path(path, isInside: root) {
                return destination + path.dropFirst(root.count)
            }
            return nil
        }

        try fileManager.moveItem(atPath: source, toPath: destination)
        do {
            return try database.transaction {
                var moved = 0
                for project in try repositories() {
                    guard let path = project.localPath, let newPath = relocated(path) else { continue }
                    try vacate(newPath, for: project)
                    try database.run(
                        "UPDATE repository_wrapper SET local_path = ?, name = ?, updated_at = ? WHERE id = ?;",
                        [newPath, newPath == destination ? folderName : project.name, Date.now, project.id]
                    )
                    moved += 1
                }
                for (table, paths) in [
                    ("search_path", try searchPaths().map(\.path)), ("ignored_path", try ignoredPaths().map(\.path))
                ] {
                    for path in paths {
                        guard let newPath = relocated(path) else { continue }
                        try database.run("DELETE FROM \(table) WHERE path = ?;", [newPath])
                        try database.run("UPDATE \(table) SET path = ? WHERE path = ?;", [newPath, path])
                    }
                }
                return MoveLocationResult(oldPath: source, newPath: destination, movedProjects: moved)
            }
        } catch {
            try? fileManager.moveItem(atPath: destination, toPath: source)
            throw error
        }
    }
}
