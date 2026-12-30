import Foundation

/// Finds git repositories on disk. Shared by the app (folder scan) and the CLI (`gitcockpit add`).
public enum RepositoryScanner {
    /// Folders that never contain own repositories: build output and checkouts
    /// of dependencies (SwiftPM, CocoaPods, Carthage, npm, …). They are also expensive to walk.
    static let skippedFolderNames: Set<String> = [
        "node_modules", "bower_components", "DerivedData", "SourcePackages", "checkouts", "Checkouts",
        "Pods", "Carthage", ".build", "build", "vendor", "target", "dist", ".venv", "venv",
        "__pycache__", "Library"
    ]

    /// True if `url` contains a `.git` folder (submodules and worktrees with a `.git` file are ignored).
    public static func isRepositoryRoot(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: ".git/config").path)
    }

    /// Repository roots at or below `root`. Stops descending at repository roots
    /// and skips hidden folders, packages, symlinks, build output and dependency checkouts.
    /// - Parameter ignored: Paths that are left out, with everything inside them.
    public static func repositoryRoots(below root: URL, skipping ignored: Set<String> = []) -> [String] {
        let root = root.standardizedFileURL
        if ignored.contains(root.path) { return [] }
        if isRepositoryRoot(root) { return [root.path] }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var result: [String] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true,
                  values.isSymbolicLink != true
            else { continue }

            if values.isPackage == true || isDependencyFolder(url) || ignored.contains(url.path) {
                enumerator.skipDescendants()
                continue
            }
            if isRepositoryRoot(url) {
                result.append(url.path)
                enumerator.skipDescendants()
            }
        }
        return result.sorted()
    }

    /// True for build output and dependency checkouts, including Xcode derived data folders
    /// that live next to the projects (`MyApp-abcdefghijklmnopqrstuvwxyzab/SourcePackages/...`).
    public static func isDependencyFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if skippedFolderNames.contains(name) { return true }
        return isXcodeDerivedDataFolder(url)
    }

    /// True for a folder that Xcode created for one project, going by its name and content.
    static func isXcodeDerivedDataFolder(_ url: URL) -> Bool {
        isDerivedDataFolderName(url.lastPathComponent) && hasDerivedDataContent(url)
    }

    static func hasDerivedDataContent(_ url: URL) -> Bool {
        ["SourcePackages", "Build", "Logs", "Index.noindex"].contains { child in
            FileManager.default.fileExists(atPath: url.appending(path: child).path)
        }
    }

    /// Xcode names derived data folders `<Project>-<28 lowercase letters>`.
    static func isDerivedDataFolderName(_ name: String) -> Bool {
        guard let dash = name.lastIndex(of: "-") else { return false }
        let suffix = name[name.index(after: dash)...]
        return suffix.count == 28 && suffix.allSatisfy { $0.isASCII && $0.isLowercase }
    }
}
