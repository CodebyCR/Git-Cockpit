//
//  MergedBranches.swift
//  GitCockpitCore
//
//  Finds local branches that are already part of the main branch and deletes them on request.
//  Used by `gitcockpit prune-branches`, the MCP tool `prune_merged_branches` and the app.
//

import Foundation

/// Local branches of one clone that are already in its main branch.
public struct MergedBranchReport: Codable, Hashable, Sendable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        /// The branch tip is an ancestor of the main branch (`git branch --merged`).
        case merged
        /// The branch's changes are in the main branch as one commit (GitHub "Squash and merge").
        case squashMerged = "squash_merged"
    }

    public struct Branch: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        public var reason: Reason
        /// Tracking branch, e.g. `origin/feature`; nil if none.
        public var upstream: String?
        /// True if the tracking branch no longer exists on the remote (deleted after the merge).
        public var upstreamGone: Bool
        public var lastCommitDate: Date?
        public var lastCommitSubject: String?

        public var id: String { name }
    }

    public var projectID: Int64?
    public var projectName: String
    public var path: String
    /// The main branch the others were compared with, e.g. `main` or `origin/main`.
    public var base: String?
    /// The checked-out branch. It is never deleted.
    public var currentBranch: String?
    public var branches: [Branch]
    /// Branches that were deleted (only after `delete`).
    public var deleted: [String] = []
    /// Why the repository was skipped or which deletions failed.
    public var errors: [String] = []

    public var id: String { path }
}

public enum MergedBranches {
    /// Branch names that are never offered for deletion.
    static let protectedNames: Set<String> = ["main", "master", "develop", "development", "trunk"]

    /// The merged branches of the clone at `path`.
    /// - Parameter fetch: Runs `git fetch --prune` first, so merges done on GitHub are known.
    public static func report(at path: String, projectID: Int64? = nil, projectName: String? = nil, fetch: Bool = false) -> MergedBranchReport {
        let git = Git(path: path)
        var report = MergedBranchReport(
            projectID: projectID,
            projectName: projectName ?? URL(fileURLWithPath: path).lastPathComponent,
            path: path,
            branches: []
        )
        guard FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appending(path: ".git").path) else {
            report.errors.append("not a git repository")
            return report
        }
        if fetch, git.run("fetch", "--prune", "--quiet") == nil {
            report.errors.append("git fetch failed; using the last known state of the remote")
        }

        report.currentBranch = git.run("rev-parse", "--abbrev-ref", "HEAD").flatMap { $0 == "HEAD" ? nil : $0 }
        let bases = baseRefs(git)
        guard let primary = bases.first else {
            report.errors.append("no main branch found (main, master or origin/HEAD)")
            return report
        }
        report.base = primary
        let defaultName = primary.hasPrefix("origin/") ? String(primary.dropFirst("origin/".count)) : primary

        let format = "%(refname:short)\u{1f}%(upstream:short)\u{1f}%(upstream:track)\u{1f}%(committerdate:unix)\u{1f}%(subject)"
        let lines = git.run("for-each-ref", "--format=\(format)", "refs/heads")?
            .split(whereSeparator: \.isNewline) ?? []
        let merged = Set(bases.flatMap { base in
            git.run("for-each-ref", "--merged=\(base)", "--format=%(refname:short)", "refs/heads")?
                .split(whereSeparator: \.isNewline).map(String.init) ?? []
        })

        for line in lines {
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 5 else { continue }
            let name = fields[0]
            guard name != report.currentBranch, name != defaultName, !protectedNames.contains(name) else { continue }

            let reason: MergedBranchReport.Reason
            if merged.contains(name) {
                reason = .merged
            } else if bases.contains(where: { isSquashMerged(name, into: $0, git: git) }) {
                reason = .squashMerged
            } else {
                continue
            }
            report.branches.append(MergedBranchReport.Branch(
                name: name,
                reason: reason,
                upstream: fields[1].isEmpty ? nil : fields[1],
                upstreamGone: fields[2].contains("gone"),
                lastCommitDate: TimeInterval(fields[3]).map(Date.init(timeIntervalSince1970:)),
                lastCommitSubject: fields[4...].joined(separator: "\u{1f}")
            ))
        }
        return report
    }

    /// Deletes `names` (default: every branch in the report) and returns the report with `deleted`
    /// and `errors` filled in. Only branches the report lists are touched, and each is checked again
    /// right before deletion.
    public static func delete(_ report: MergedBranchReport, names: Set<String>? = nil) -> MergedBranchReport {
        var result = report
        let git = Git(path: report.path)
        let fresh = Self.report(at: report.path, projectID: report.projectID, projectName: report.projectName)
        let stillMerged = Dictionary(uniqueKeysWithValues: fresh.branches.map { ($0.name, $0) })

        for branch in report.branches where names?.contains(branch.name) ?? true {
            guard let current = stillMerged[branch.name] else {
                result.errors.append("\(branch.name): no longer merged or now checked out, kept")
                continue
            }
            // `-d` refuses squash-merged branches (their commits are not ancestors of main); the
            // squash check above has verified that their changes are in main.
            let flag = current.reason == .merged ? "-d" : "-D"
            let outcome = git.runReportingErrors("branch", flag, branch.name)
            if outcome.succeeded {
                result.deleted.append(branch.name)
            } else {
                result.errors.append("\(branch.name): \(outcome.output)")
            }
        }
        let deleted = Set(result.deleted)
        result.branches.removeAll { deleted.contains($0.name) }
        return result
    }

    /// Main branches to compare with, most relevant first: the remote's default branch (it includes
    /// merges done on GitHub after a fetch), then the local one.
    static func baseRefs(_ git: Git) -> [String] {
        var names: [String] = []
        if let remoteHead = git.run("symbolic-ref", "--short", "refs/remotes/origin/HEAD") {
            names.append(remoteHead)
            names.append(String(remoteHead.dropFirst("origin/".count)))
        }
        names += ["origin/main", "main", "origin/master", "master"]

        var seen = Set<String>()
        return names.filter { name in
            guard seen.insert(name).inserted else { return false }
            return git.run("rev-parse", "--verify", "--quiet", name + "^{commit}") != nil
        }
    }

    /// True if the changes of `branch` are in `base` as a single commit: a commit with the branch's
    /// tree on top of the merge base has an equivalent patch in `base` (`git cherry` marks it "-").
    static func isSquashMerged(_ branch: String, into base: String, git: Git) -> Bool {
        guard let mergeBase = git.run("merge-base", base, branch),
              let tree = git.run("rev-parse", branch + "^{tree}"),
              tree != git.run("rev-parse", mergeBase + "^{tree}"),
              let probe = git.run(
                // A throwaway commit object (never referenced); the identity only has to exist.
                "-c", "user.name=Git Cockpit", "-c", "user.email=gitcockpit@localhost",
                "commit-tree", tree, "-p", mergeBase, "-m", "gitcockpit squash check"),
              let cherry = git.run("cherry", base, probe)
        else { return false }
        return cherry.hasPrefix("-")
    }
}

extension CockpitStore {
    /// Merged-branch reports for every local project, or for `projectReference` only. Without a
    /// project, repositories that have nothing to clean up are left out. Repositories are read in parallel.
    public func mergedBranchReports(project projectReference: String? = nil, fetch: Bool = false) async throws -> [MergedBranchReport] {
        let projects = try projectReference.map { [try findRepository($0)] } ?? repositories()
        let local = projects.compactMap { project in project.localPath.map { (project.id, project.name, $0) } }
        if let projectReference, local.isEmpty {
            throw CockpitError.invalidInput("'\(projectReference)' has no local clone.")
        }
        let reports = await withTaskGroup(of: MergedBranchReport.self) { group in
            for (id, name, path) in local {
                group.addTask { MergedBranches.report(at: path, projectID: id, projectName: name, fetch: fetch) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        return reports
            .filter { projectReference != nil || !$0.branches.isEmpty }
            .sorted { $0.projectName.localizedStandardCompare($1.projectName) == .orderedAscending }
    }
}
