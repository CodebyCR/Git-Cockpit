//
//  DerivedData.swift
//  GitCockpitCore
//
//  Finds and deletes build output: Xcode's DerivedData folders next to the repositories and in
//  ~/Library, and on request the build folders inside the repositories.
//

import Foundation

/// A folder with build output that Xcode or SwiftPM creates again when needed.
public struct DerivedDataFolder: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `<Project>-<28 letters>`, created by Xcode.
        case xcode
        /// `.build` or `DerivedData` inside a repository.
        case buildFolder = "build_folder"
    }

    public var path: String
    public var name: String
    public var kind: Kind
    /// Space on disk.
    public var sizeInBytes: Int64
    public var lastModified: Date?
    /// The project, workspace or package it was built for, if Xcode noted it.
    public var workspacePath: String?
    public var projectID: Int64?
    public var projectName: String?
    /// True if what it was built for no longer exists. Nil if that is unknown, e.g. because the
    /// volume is not mounted.
    public var isOrphan: Bool?
    /// Programs that have files in it open, e.g. Xcode with the project.
    public var inUseBy: [String]

    public var id: String { path }
}

/// What happened to one folder.
public struct DerivedDataDeletion: Hashable, Codable, Sendable {
    public var path: String
    public var isDeleted: Bool
    /// Where it is in the Trash.
    public var trashPath: String?
    public var error: String?
}

extension CockpitStore {
    public static var xcodeDerivedDataFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/Xcode/DerivedData")
    }

    /// DerivedData folders in the locations, largest first. Nothing is changed.
    /// - Parameters:
    ///   - xcodeFolder: Also look in this folder (`xcodeDerivedDataFolder`).
    ///   - includeBuildFolders: Also list `.build` and `DerivedData` inside the repositories.
    ///   - onProgress: Called with the number of measured folders and the total.
    @concurrent
    public func derivedDataFolders(
        xcodeFolder: URL? = nil, includeBuildFolders: Bool = false,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [DerivedDataFolder] {
        let locations = try searchPaths().map { URL(fileURLWithPath: $0.path) }
        let projects = try repositories()

        var found: [String: DerivedDataFolder.Kind] = [:]
        for folder in DerivedData.xcodeFolders(below: locations) { found[folder] = .xcode }
        if let xcodeFolder {
            for folder in DerivedData.children(of: xcodeFolder) { found[folder] = .xcode }
        }
        if includeBuildFolders {
            let paths = Set(locations.flatMap { RepositoryScanner.repositoryRoots(below: $0) })
            for folder in paths.flatMap(DerivedData.buildFolders(inRepository:)) { found[folder] = .buildFolder }
        }

        let users = DerivedData.openFolders(among: Array(found.keys))
        let total = found.count
        onProgress?(0, total)
        return await withTaskGroup(of: DerivedDataFolder.self) { group in
            for (path, kind) in found {
                group.addTask {
                    DerivedData.describe(path, kind: kind, projects: projects, inUseBy: users[path] ?? [])
                }
            }
            var result: [DerivedDataFolder] = []
            for await folder in group {
                result.append(folder)
                onProgress?(result.count, total)
            }
            return result.sorted { ($1.sizeInBytes, $0.path) < ($0.sizeInBytes, $1.path) }
        }
    }

    /// Moves folders to the Trash, or deletes them for good with `trash: false`.
    ///
    /// Every path is checked again: only what `derivedDataFolders` would list is deleted, whatever the
    /// caller passes, and folders a program has open only with `force`.
    @concurrent
    public func deleteDerivedData(
        _ paths: [String], trash: Bool = true, force: Bool = false, xcodeFolder: URL = CockpitStore.xcodeDerivedDataFolder
    ) async throws -> [DerivedDataDeletion] {
        let locations = try searchPaths().map(\.path) + [Self.canonicalPath(xcodeFolder.path)]
        let candidates = paths.map { (given: $0, path: Self.canonicalPath($0)) }
        let users = force ? [:] : DerivedData.openFolders(among: candidates.map(\.path))

        return candidates.map { given, path in
            var result = DerivedDataDeletion(path: path, isDeleted: false)
            do {
                let url = URL(fileURLWithPath: path)
                guard FileManager.default.directoryExists(atPath: path) else { throw CockpitError.notFound("folder \(given)") }
                guard locations.contains(where: { path != $0 && Self.path(path, isInside: $0) }),
                      DerivedData.kind(of: url) != nil
                else { throw CockpitError.invalidInput("'\(path)' is not a build folder in a location or in Xcode's DerivedData.") }
                if let programs = users[path] {
                    throw CockpitError.invalidInput("In use by \(programs.joined(separator: ", ")). Close the project first.")
                }
                if trash {
                    result.trashPath = try FileManager.default.moveToTrash(url)?.path
                } else {
                    try FileManager.default.removeItem(at: url)
                }
                result.isDeleted = true
            } catch {
                result.error = error.localizedDescription
            }
            return result
        }
    }
}

extension FileManager {
    /// Moves an item to the Trash of its volume and returns where it is now.
    func moveToTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        try unsafe trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }
}

// MARK: - Scanning

enum DerivedData {
    /// What kind of build output `url` is, or nil if it is something else.
    static func kind(of url: URL) -> DerivedDataFolder.Kind? {
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return nil }
        if RepositoryScanner.isXcodeDerivedDataFolder(url) { return .xcode }
        return isBuildFolder(url) ? .buildFolder : nil
    }

    /// `.build` next to a Package.swift, or a DerivedData folder with Xcode's content, that is not under version control.
    private static func isBuildFolder(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        let isBuildOutput = switch url.lastPathComponent {
        case ".build": FileManager.default.fileExists(atPath: parent.appending(path: "Package.swift").path)
        case "DerivedData": RepositoryScanner.hasDerivedDataContent(url) || !children(of: url).isEmpty
        default: false
        }
        guard isBuildOutput, let repository = repositoryRoot(above: parent) else { return false }
        return Git(path: repository).run("ls-files", "--", url.path)?.isEmpty == true
    }

    private static func repositoryRoot(above url: URL) -> String? {
        var folder = url.standardizedFileURL
        while folder.path != "/" {
            if RepositoryScanner.isRepositoryRoot(folder) { return folder.path }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// Xcode's folders directly in `folder`.
    static func children(of folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .map { folder.appending(path: $0) }
            .filter { RepositoryScanner.isXcodeDerivedDataFolder($0) && kind(of: $0) == .xcode }
            .map { CockpitStore.canonicalPath($0.path) }
    }

    /// Xcode's folders below `locations`, outside of repositories.
    static func xcodeFolders(below locations: [URL]) -> Set<String> {
        var result: Set<String> = []
        for location in locations where !RepositoryScanner.isRepositoryRoot(location) {
            walk(location, options: [.skipsHiddenFiles, .skipsPackageDescendants]) { url in
                if RepositoryScanner.isXcodeDerivedDataFolder(url) {
                    result.insert(CockpitStore.canonicalPath(url.path))
                    return false
                }
                if url.lastPathComponent == "DerivedData" { result.formUnion(children(of: url)) }
                return !RepositoryScanner.isDependencyFolder(url) && !RepositoryScanner.isRepositoryRoot(url)
            }
        }
        return result
    }

    static func buildFolders(inRepository path: String) -> [String] {
        var result: [String] = []
        walk(URL(fileURLWithPath: path), options: [.skipsPackageDescendants]) { url in
            let name = url.lastPathComponent
            if name == ".build" || name == "DerivedData" {
                if kind(of: url) == .buildFolder { result.append(CockpitStore.canonicalPath(url.path)) }
                return false
            }
            return !name.hasPrefix(".") && !RepositoryScanner.isDependencyFolder(url)
        }
        return result
    }

    /// Visits the folders below `root`; `visit` says whether to go into one.
    private static func walk(
        _ root: URL, options: FileManager.DirectoryEnumerationOptions, visit: (URL) -> Bool
    ) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root.standardizedFileURL, includingPropertiesForKeys: Array(keys), options: options
        ) else { return }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true
            else { continue }
            if !visit(url) { enumerator.skipDescendants() }
        }
    }

    // MARK: Details

    static func describe(
        _ path: String, kind: DerivedDataFolder.Kind, projects: [RepositoryWrapper], inUseBy: [String]
    ) -> DerivedDataFolder {
        let url = URL(fileURLWithPath: path)
        let workspace = kind == .xcode ? workspacePath(of: url) : nil
        let owner = workspace ?? (kind == .buildFolder ? path : nil)
        // The innermost project that contains it.
        let project = owner.flatMap { owner in
            projects.filter { $0.localPath.map { CockpitStore.path(owner, isInside: $0) } ?? false }
                .max { ($0.localPath?.count ?? 0) < ($1.localPath?.count ?? 0) }
        }
        return DerivedDataFolder(
            path: path,
            name: url.lastPathComponent,
            kind: kind,
            sizeInBytes: size(of: url),
            lastModified: lastModified(url),
            workspacePath: workspace,
            projectID: project?.id,
            projectName: project?.name,
            isOrphan: kind == .buildFolder ? false : workspace.flatMap(isMissing),
            inUseBy: inUseBy
        )
    }

    private struct Info: Decodable {
        let WorkspacePath: String?
    }

    private static func workspacePath(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url.appending(path: "info.plist")) else { return nil }
        return (try? PropertyListDecoder().decode(Info.self, from: data))?.WorkspacePath
    }

    /// Nil if the path is on a volume that isn't mounted.
    static func isMissing(_ path: String) -> Bool? {
        if FileManager.default.fileExists(atPath: path) { return false }
        let components = URL(fileURLWithPath: path).pathComponents
        if components.count > 2, components[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + components[2]) { return nil }
        return true
    }

    private static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: keys).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// The newest date of the folder and what is directly in it.
    private static func lastModified(_ url: URL) -> Date? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return ([url] + names.filter { $0 != ".DS_Store" }.map { url.appending(path: $0) })
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max()
    }

    /// The programs of this user that have a file inside one of `folders` open.
    static func openFolders(among folders: [String]) -> [String: [String]] {
        guard !folders.isEmpty else { return [:] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        // -b, -w: don't wait for file systems that don't answer. -F: one field per line.
        process.arguments = ["-b", "-w", "-n", "-P", "-u", String(getuid()), "-Fcn"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return openFolders(among: folders, lsof: String(decoding: data, as: UTF8.self))
    }

    static func openFolders(among folders: [String], lsof output: String) -> [String: [String]] {
        var result: [String: Set<String>] = [:]
        var program = ""
        for line in output.split(separator: "\n") {
            switch line.first {
            case "c": program = String(line.dropFirst())
            case "n":
                let file = String(line.dropFirst())
                guard file.hasPrefix("/") else { continue }
                for folder in folders where CockpitStore.path(file, isInside: folder) { result[folder, default: []].insert(program) }
            default: break
            }
        }
        return result.mapValues { $0.sorted() }
    }
}
