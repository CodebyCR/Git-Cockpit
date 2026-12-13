//
//  RepositoyModel.swift
//
//  Created by Christoph Rohde on 20.10.23.
//

import AppKit
import Foundation

/// A local git repository, read from disk on every scan (not persisted).
nonisolated struct RepositoryModel: Identifiable, Hashable, Sendable {
    let name: String
    let pathToRoot: String
    let gitConfig: GitConfig
    let remote: URL?
    /// Checked-out branch (or short hash for a detached HEAD), read once during the scan.
    let currentBranch: String?
    /// Last modification of the working copy's `.git` folder (commits, checkouts, fetches).
    let lastModified: Date?

    var id: String { pathToRoot }

    /// Folder name of the repository.
    var displayName: String { getName() }

    /// Path with the home folder abbreviated to `~`.
    var abbreviatedPath: String {
        (pathToRoot as NSString).abbreviatingWithTildeInPath
    }

    /// Host of the origin remote, e.g. `github.com`.
    var remoteHost: String? {
        guard let remote = remote?.absoluteString else { return nil }
        if let host = URL(string: remote)?.host() { return host }
        // scp-like syntax: git@host:owner/repo.git
        guard let at = remote.firstIndex(of: "@"), let colon = remote[at...].firstIndex(of: ":") else { return nil }
        return String(remote[remote.index(after: at)..<colon])
    }

    /// Browser URL of the origin remote (also for SSH remotes).
    var remoteWebURL: URL? {
        if let fullName = gitHubFullName { return URL(string: "https://github.com/\(fullName)") }
        guard let remote, remote.scheme == "https" || remote.scheme == "http" else { return nil }
        return remote
    }

    /// - Parameter pathToRoot: The path to the root of the Git Repository as String
    init?(from pathToRoot: String) {
        self.pathToRoot = pathToRoot

        let gitConfigPath = pathToRoot.hasSuffix("/")
            ? "\(pathToRoot).git/config"
            : "\(pathToRoot)/.git/config"

        guard let gitConfig = GitConfig(atPath: gitConfigPath) else {
            print("Failed to create GitConfig for Path: \(gitConfigPath)")
            return nil
        }

        self.gitConfig = gitConfig
        self.name = gitConfig.getRepoName() ?? "Unknown"
        self.remote = gitConfig.getOriginURL()

        let rootURL = URL(fileURLWithPath: pathToRoot)
        self.currentBranch = try? GitHeadParser(withRepositoryRoot: rootURL).getCurrentBranch().get()
        self.lastModified = try? rootURL.appending(path: ".git").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func == (lhs: RepositoryModel, rhs: RepositoryModel) -> Bool {
        lhs.pathToRoot == rhs.pathToRoot
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pathToRoot)
    }

    /// `owner/repo` (lowercased) if the origin remote points to GitHub.
    var gitHubFullName: String? {
        guard let remote = remote?.absoluteString.lowercased(),
              let hostRange = remote.range(of: "github.com")
        else { return nil }

        var path = remote[hostRange.upperBound...]
        while path.first == ":" || path.first == "/" { path = path.dropFirst() }
        if path.hasSuffix(".git") { path = path.dropLast(4) }
        if path.hasSuffix("/") { path = path.dropLast() }
        return path.isEmpty ? nil : String(path)
    }

    func showLocal() {
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-R", pathToRoot]

        ProcessHandler
            .execute(task: task)
    }

    func showRemote() {
        guard let remoteWebURL else { return }
        NSWorkspace.shared.open(remoteWebURL)
    }

    func openInTerminal() {
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-a", "Terminal", pathToRoot]
        ProcessHandler.execute(task: task)
    }

    func open(editor inEditor: String) -> Process {
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-R", pathToRoot]

        return task
    }

    /// Return the Repository name
    func getName() -> String {
        let branchName = URL(fileURLWithPath: pathToRoot).lastPathComponent
        return String(branchName).replacingOccurrences(of: "%20", with: " ")
    }

    /// Return the currently selected branch name
    /// or nil if the git HEAD file can't be read
    func getCurrentBranchName() -> String? {
        currentBranch
    }

    /// Return the last date where the finder tracked an access on Folder path
    var lastAccessDate: String? {
        let saferPath = pathToRoot.replacingOccurrences(of: "%20", with: " ")
        guard let accessDate = FileUtils.getLastAccessDate(forFolderPath: saferPath) else {
            return nil
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "dd. MMM yyyy HH:mm:ss"
        return dateFormatter.string(from: accessDate)
    }
}
