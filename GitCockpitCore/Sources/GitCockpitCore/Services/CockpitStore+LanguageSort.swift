//
//  CockpitStore+LanguageSort.swift
//  GitCockpitCore
//
//  Sorting local clones into one folder per main language (Swift/, Python/, …), on top of
//  `moveLocalRepository`, so boards, notes and tags follow every repository.
//

import Foundation

/// One repository in a language sort: where it is, its main language and where it would go.
public struct LanguageMove: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        /// Will be moved to `destinationFolder`.
        case move
        /// Already in the folder of its language.
        case alreadySorted = "already_sorted"
        /// No programming language found (empty, docs only, …).
        case unknownLanguage = "unknown_language"
        /// A folder with the repository's name already exists at the destination.
        case conflict
        /// Moved (after `applyLanguageSort`).
        case moved
        /// Moving failed; see `error`.
        case failed
    }

    public var projectID: Int64?
    public var projectName: String
    public var path: String
    /// Main language by bytes of programming-language files, like GitHub.
    public var language: String?
    /// `<root>/<Language>`.
    public var destinationFolder: String?
    public var status: Status
    public var newPath: String?
    public var error: String?

    public var id: String { path }
}

extension CockpitStore {
    /// Plans sorting the repositories at `paths` into `<root>/<Language>/`. Nothing is moved.
    /// An existing language folder in `root` is reused regardless of case ("swift" for Swift).
    public func languageSortPlan(paths: [String], into root: String) async throws -> [LanguageMove] {
        let root = Self.canonicalPath(root)
        guard FileManager.default.directoryExists(atPath: root) else {
            throw CockpitError.invalidInput("'\(root)' is not a folder.")
        }
        let existingFolders = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        let projects = Dictionary(
            try repositories().compactMap { project in project.localPath.map { ($0, project) } },
            uniquingKeysWith: { first, _ in first }
        )

        let canonical = paths.map(Self.canonicalPath)
        let languages = await withTaskGroup(of: (String, String?).self) { group in
            for path in canonical {
                group.addTask { (path, await Self.mainLanguage(at: path)) }
            }
            return await group.reduce(into: [String: String?]()) { $0[$1.0] = $1.1 }
        }

        return canonical.map { path in
            let project = projects[path]
            var move = LanguageMove(
                projectID: project?.id,
                projectName: project?.name ?? URL(fileURLWithPath: path).lastPathComponent,
                path: path,
                status: .unknownLanguage
            )
            guard let language = languages[path] ?? nil else { return move }
            move.language = language
            let folderName = existingFolders.first { $0.caseInsensitiveCompare(Self.folderName(for: language)) == .orderedSame }
                ?? Self.folderName(for: language)
            let destination = URL(fileURLWithPath: root).appending(path: folderName).path
            move.destinationFolder = destination

            let target = URL(fileURLWithPath: destination).appending(path: URL(fileURLWithPath: path).lastPathComponent).path
            // Anywhere inside the language folder counts, e.g. Swift/Group/App.
            if Self.path(path, isInside: destination) {
                move.status = .alreadySorted
            } else if FileManager.default.fileExists(atPath: target) {
                move.status = .conflict
            } else {
                move.status = .move
            }
            return move
        }
        .sorted { ($0.language ?? "~", $0.projectName.lowercased()) < ($1.language ?? "~", $1.projectName.lowercased()) }
    }

    /// Moves every entry of `plan` with status `.move` (optionally only `paths`), creating the
    /// language folders. If no location covers `root`, it becomes one first, so the moved
    /// repositories don't each turn into a location of their own.
    /// - Parameter onProgress: Called with the result of every move, right after it.
    public func applyLanguageSort(
        _ plan: [LanguageMove],
        root: String,
        only paths: Set<String>? = nil,
        onProgress: ((LanguageMove) -> Void)? = nil
    ) throws -> [LanguageMove] {
        let root = Self.canonicalPath(root)
        let toMove = plan.filter { $0.status == .move && (paths?.contains($0.path) ?? true) }
        if !toMove.isEmpty, try !searchPaths().contains(where: { Self.path(root, isInside: $0.path) }) {
            try addSearchPath(root)
        }

        return plan.map { entry in
            guard entry.status == .move, paths?.contains(entry.path) ?? true, let folder = entry.destinationFolder else {
                return entry
            }
            var result = entry
            do {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                result.newPath = try moveLocalRepository(at: entry.path, into: folder).newPath
                result.status = .moved
            } catch {
                result.status = .failed
                result.error = error.localizedDescription
            }
            onProgress?(result)
            return result
        }
    }

    /// Local paths of the projects inside `folder` (at any depth) that still exist on disk.
    public func localRepositoryPaths(inside folder: String) throws -> [String] {
        let folder = Self.canonicalPath(folder)
        return try repositories().compactMap(\.localPath).filter {
            Self.path($0, isInside: folder) && $0 != folder && FileManager.default.fileExists(atPath: $0)
        }
    }

    /// Main programming language of the folder at `path`. A project manifest decides when there is
    /// one (Package.swift, Cargo.toml, …); otherwise the largest language by bytes, like GitHub, where
    /// build files (CMake, Makefile, Dockerfile) only count if there is nothing else.
    static func mainLanguage(at path: String) async -> String? {
        if let language = manifestLanguage(at: path) { return language }
        if let bytes = trackedLanguageBytes(at: path) {
            let largest = bytes.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
            return largest.first { !buildLanguages.contains($0) } ?? largest.first
        }
        guard let report = try? await ProjectInsights.report(at: path, includeHistory: false) else { return nil }
        let shares = report.shares(by: .bytes, kinds: [.programming])
        return (shares.first { !buildLanguages.contains($0.language) } ?? shares.first)?.language
    }

    /// Bytes per programming language of the files git knows, or nil if `path` is no work tree. Only looks
    /// at names and sizes: a full `ProjectInsights` report reads every file, seconds for a large repository.
    static func trackedLanguageBytes(at path: String) -> [String: Int]? {
        guard let files = Git(path: path).run("ls-files", "-z", "--cached", "--others", "--exclude-standard") else {
            return nil
        }
        var bytes: [String: Int] = [:]
        for file in files.split(separator: "\0") {
            let components = file.split(separator: "/")
            guard let name = components.last,
                  let language = Language.detect(fileName: String(name)), language.kind == .programming,
                  !components.contains(where: { ProjectScanner.defaultExcludedDirectories.contains(String($0)) }),
                  let values = try? URL(fileURLWithPath: path).appending(path: String(file))
                      .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize
            else { continue }
            bytes[language.name, default: 0] += size
        }
        return bytes
    }

    static let buildLanguages: Set<String> = ["CMake", "Makefile", "Dockerfile"]

    /// Language named by a manifest file in the repository's top folder.
    static func manifestLanguage(at path: String) -> String? {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
        if names.contains("Package.swift") || names.contains(where: { $0.hasSuffix(".xcodeproj") }) { return "Swift" }
        if names.contains("Cargo.toml") { return "Rust" }
        if names.contains("go.mod") { return "Go" }
        if names.contains("pubspec.yaml") { return "Dart" }
        return nil
    }

    /// Folder name for a language; `/` and `:` are not allowed in file names.
    static func folderName(for language: String) -> String {
        language.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }
}
