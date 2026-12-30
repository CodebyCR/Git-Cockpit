//
//  CockpitStore+Remove.swift
//  GitCockpitCore
//
//  Removing projects. A clone that stays on disk goes on the ignore list, or the next scan of its
//  location would add it again.
//

import Foundation

/// A clone that scans skip. The entry belongs to the path: it follows a move made with Git Cockpit,
/// but a folder moved in Finder shows up again at its new place.
public struct IgnoredPath: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public var path: String
    public var createdAt: Date
}

/// What removing a project would mean.
public struct ProjectRemovalCheck: Hashable, Codable, Sendable {
    public enum Folder: String, Codable, Sendable {
        /// The project has no local clone.
        case none
        case exists
        /// The folder is gone.
        case missing
        /// Its volume is not mounted.
        case unavailable
    }

    public var projectID: Int64
    public var name: String
    public var localPath: String?
    public var folder: Folder
    /// What the project holds and would lose, e.g. "3 cards".
    public var content: [String]
    /// Why deleting the folder would lose work, e.g. unpushed commits.
    public var folderBlockers: [String]
}

public enum ProjectFiles: String, CaseIterable, Codable, Sendable {
    /// Leaves the clone alone and ignores it from now on.
    case keep
    /// Moves the clone to the Trash.
    case trash
}

public struct ProjectRemoval: Hashable, Codable, Sendable {
    public var projectID: Int64
    public var name: String
    /// The path scans skip from now on.
    public var ignoredPath: String?
    /// Where the clone is in the Trash.
    public var trashPath: String?
}

extension CockpitStore {
    /// Reading the git state of the clone runs a few `git` commands.
    public func removalCheck(projectID: Int64) throws -> ProjectRemovalCheck {
        guard let project = try repository(id: projectID) else { throw CockpitError.notFound("project #\(projectID)") }

        func count(_ table: String) throws -> Int64 {
            try database.query("SELECT COUNT(*) AS n FROM \(table) WHERE repository_id = ?;", [projectID]).first?.int64("n") ?? 0
        }
        var content: [String] = []
        let (cards, entries, references) = (try count("card"), try count("agent_entry"), try count("project_reference"))
        if cards > 0 { content.append("\(cards) card(s)") }
        if !project.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { content.append("project notes") }
        if entries > 0 { content.append("\(entries) agent entr\(entries == 1 ? "y" : "ies")") }
        if references > 0 { content.append("\(references) reference(s)") }

        let folder: ProjectRemovalCheck.Folder = switch project.localPath.map(DerivedData.isMissing) {
        case nil: .none
        case .some(.some(true)): .missing
        case .some(.some(false)): .exists
        case .some(nil): .unavailable
        }
        var blockers: [String] = []
        if folder == .exists, let path = project.localPath {
            let git = GitStatus.read(at: path)
            blockers = DuplicateReport.localWork(git) + DuplicateReport.otherLocalWork(at: path, current: git.branch)
        }
        return ProjectRemovalCheck(
            projectID: projectID, name: project.name, localPath: project.localPath, folder: folder,
            content: content, folderBlockers: blockers
        )
    }

    /// Removes a project with its cards, notes, agent entries and references.
    /// - Parameters:
    ///   - files: What happens to the clone. Without a clone on disk it makes no difference.
    ///   - force: Remove it although the project has content, or trash the clone although it has work
    ///     that exists nowhere else.
    @discardableResult
    public func removeProject(id: Int64, files: ProjectFiles, force: Bool = false) throws -> ProjectRemoval {
        let check = try removalCheck(projectID: id)
        if !force {
            guard check.content.isEmpty else {
                throw CockpitError.invalidInput(
                    "Removing '\(check.name)' would delete \(check.content.joined(separator: ", ")). Use force to do it anyway."
                )
            }
            guard files == .keep || check.folderBlockers.isEmpty else {
                throw CockpitError.invalidInput(
                    "The clone has work that would be lost: \(check.folderBlockers.joined(separator: ", ")). Use force to trash it anyway."
                )
            }
        }

        var result = ProjectRemoval(projectID: id, name: check.name)
        var trashed: URL?
        let path = check.localPath.map(Self.canonicalPath)
        if files == .trash, let path {
            if check.folder == .unavailable { throw CockpitError.invalidInput("The volume of '\(path)' is not mounted.") }
            if check.folder == .exists {
                guard RepositoryScanner.isRepositoryRoot(URL(fileURLWithPath: path)) else {
                    throw CockpitError.invalidInput("'\(path)' is not a git repository, so it is not deleted.")
                }
                trashed = try FileManager.default.moveToTrash(URL(fileURLWithPath: path))
                result.trashPath = trashed?.path
            }
        }
        do {
            try database.transaction {
                try deleteRepository(id: id)
                guard let path, check.folder != .none else { return }
                // A location that is the clone itself.
                for location in try searchPaths() where Self.canonicalPath(location.path) == path {
                    try removeSearchPath(id: location.id)
                }
                if files == .keep, check.folder != .missing {
                    try ignorePath(path)
                    result.ignoredPath = path
                }
            }
        } catch {
            if let trashed, let path { try? FileManager.default.moveItem(at: trashed, to: URL(fileURLWithPath: path)) }
            throw error
        }
        return result
    }

    // MARK: Ignore list

    public func ignoredPaths() throws -> [IgnoredPath] {
        try database.query("SELECT * FROM ignored_path ORDER BY path COLLATE NOCASE;").map {
            IgnoredPath(id: $0.int64("id")!, path: $0.string("path")!, createdAt: $0.date("created_at") ?? .distantPast)
        }
    }

    func ignorePath(_ path: String) throws {
        try database.run("INSERT OR IGNORE INTO ignored_path (path, created_at) VALUES (?, ?);", [path, Date.now])
    }

    /// Takes a path off the ignore list. The next scan of its location adds the clone again.
    public func unignorePath(_ path: String) throws {
        // As it is stored, too: the folder may be gone by now.
        guard try database.run("DELETE FROM ignored_path WHERE path IN (?, ?);", [path, Self.canonicalPath(path)]) > 0 else {
            throw CockpitError.notFound("ignored path '\(path)'")
        }
    }
}

extension RepositoryWrapper {
    /// True if the project had a local clone that is gone. False while its volume is not mounted.
    public var isMissing: Bool { localPath.flatMap(DerivedData.isMissing) ?? false }
}
