//
//  MergedBranches.swift
//  GitCockpitCore
//
//  Finds branches that are already part of the main branch and deletes them on request: local
//  branches, and with `includeRemote` also their branches on `origin`.
//  Used by `gitcockpit prune-branches`, the MCP tool `prune_merged_branches` and the app.
//

import Foundation

/// Branches of one clone that are already in its main branch.
public struct MergedBranchReport: Codable, Hashable, Sendable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        /// The branch tip is an ancestor of the main branch (`git branch --merged`).
        case merged
        /// The branch's changes are in the main branch as one commit (GitHub "Squash and merge").
        case squashMerged = "squash_merged"
    }

    public struct Branch: Codable, Hashable, Sendable, Identifiable {
        /// The local branch name, e.g. `feature/x`. For a branch that exists only on the remote, the
        /// remote-tracking name, e.g. `origin/feature/x`.
        public var name: String
        public var reason: Reason
        /// False for a branch that exists only on the remote (no local branch tracks it).
        public var isLocal: Bool = true
        /// The merged remote branch that is deleted with it, e.g. `origin/feature/x`; only filled when
        /// the report includes remote branches.
        public var remoteRef: String?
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
    /// True if merged branches on `origin` are listed (and deleted) too.
    public var includesRemote: Bool = false
    /// Branches that were deleted (only after `delete`); remote ones as `origin/<branch>`.
    public var deleted: [String] = []
    /// Why the repository was skipped or which deletions failed.
    public var errors: [String] = []

    public var id: String { path }
}

public enum MergedBranches {
    /// Branch names that are never offered for deletion.
    static let protectedNames: Set<String> = ["main", "master", "develop", "development", "trunk"]
    /// The only remote whose branches are checked and deleted: the main branches come from it, too.
    static let remote = "origin"

    /// The merged branches of the clone at `path`.
    /// - Parameters:
    ///   - fetch: Runs `git fetch --prune` first, so merges done on GitHub are known.
    ///   - includeRemote: Also lists merged branches on `origin`: the remote twin of a local branch,
    ///     and remote branches no local branch tracks. A twin is offered only if it is merged itself.
    public static func report(
        at path: String, projectID: Int64? = nil, projectName: String? = nil,
        fetch: Bool = false, includeRemote: Bool = false
    ) -> MergedBranchReport {
        let git = Git(path: path)
        var report = MergedBranchReport(
            projectID: projectID,
            projectName: projectName ?? URL(fileURLWithPath: path).lastPathComponent,
            path: path,
            branches: [],
            includesRemote: includeRemote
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

        /// Why `ref` counts as merged into one of the bases, nil if it does not.
        func mergeReason(_ ref: String, merged: Set<String>) -> MergedBranchReport.Reason? {
            if merged.contains(ref) { return .merged }
            if bases.contains(where: { isSquashMerged(ref, into: $0, git: git) }) { return .squashMerged }
            return nil
        }
        /// Full ref names (`refs/heads/…`, `refs/remotes/origin/…`) under `prefix` that are ancestors of a base.
        func mergedRefs(_ prefix: String) -> Set<String> {
            Set(bases.flatMap { base in
                git.run("for-each-ref", "--merged=\(base)", "--format=%(refname)", prefix)?
                    .split(whereSeparator: \.isNewline).map(String.init) ?? []
            })
        }
        /// True for branch names that are never offered: the default branch and the protected names.
        func isProtected(_ name: String) -> Bool {
            name == defaultName || protectedNames.contains(name)
        }

        let remotePrefix = "refs/remotes/\(remote)/"
        let format = "%(refname)\u{1f}%(upstream)\u{1f}%(upstream:track)\u{1f}%(committerdate:unix)\u{1f}%(subject)"
        let lines = git.run("for-each-ref", "--format=\(format)", "refs/heads")?
            .split(whereSeparator: \.isNewline) ?? []
        let merged = mergedRefs("refs/heads")
        let remoteMerged = includeRemote ? mergedRefs(remotePrefix) : []
        /// Remote branches a local branch tracks (merged or not): they are never listed on their own.
        var tracked = Set<String>()

        for line in lines {
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 5 else { continue }
            let ref = fields[0]
            let name = String(ref.dropFirst("refs/heads/".count))
            let upstream = fields[1]
            let upstreamGone = fields[2].contains("gone")
            if !upstream.isEmpty { tracked.insert(upstream) }
            guard name != report.currentBranch, !isProtected(name),
                  let reason = mergeReason(ref, merged: merged)
            else { continue }

            // The remote twin goes with it only if it still exists and is merged itself (no commits
            // pushed after the merge), and if it is not a protected branch on the server.
            var remoteRef: String?
            if includeRemote, !upstreamGone, upstream.hasPrefix(remotePrefix),
               !isProtected(String(upstream.dropFirst(remotePrefix.count))),
               mergeReason(upstream, merged: remoteMerged) != nil {
                remoteRef = String(upstream.dropFirst("refs/remotes/".count))
            }
            report.branches.append(MergedBranchReport.Branch(
                name: name,
                reason: reason,
                remoteRef: remoteRef,
                upstream: upstream.isEmpty ? nil : shortName(upstream),
                upstreamGone: upstreamGone,
                lastCommitDate: TimeInterval(fields[3]).map(Date.init(timeIntervalSince1970:)),
                lastCommitSubject: fields[4...].joined(separator: "\u{1f}")
            ))
        }

        guard includeRemote else { return report }
        let remoteFormat = "%(refname)\u{1f}%(symref)\u{1f}%(committerdate:unix)\u{1f}%(subject)"
        let remoteLines = git.run("for-each-ref", "--format=\(remoteFormat)", remotePrefix)?
            .split(whereSeparator: \.isNewline) ?? []
        for line in remoteLines {
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 4 else { continue }
            let ref = fields[0]
            let branchName = String(ref.dropFirst(remotePrefix.count))
            // `origin/HEAD` is a symbolic ref to the default branch.
            guard fields[1].isEmpty, branchName != "HEAD", !isProtected(branchName), !tracked.contains(ref),
                  let reason = mergeReason(ref, merged: remoteMerged)
            else { continue }
            let short = shortName(ref)
            report.branches.append(MergedBranchReport.Branch(
                name: short,
                reason: reason,
                isLocal: false,
                remoteRef: short,
                upstream: nil,
                upstreamGone: false,
                lastCommitDate: TimeInterval(fields[2]).map(Date.init(timeIntervalSince1970:)),
                lastCommitSubject: fields[3...].joined(separator: "\u{1f}")
            ))
        }
        return report
    }

    /// `refs/heads/x` → `x`, `refs/remotes/origin/x` → `origin/x`.
    static func shortName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }

    /// Deletes `names` (default: every branch in the report) and returns the report with `deleted`
    /// and `errors` filled in. Only branches the report lists are touched, and each is checked again
    /// right before deletion. A branch with a `remoteRef` is deleted on the remote as well; each
    /// deletion that fails is reported on its own and the others go on.
    public static func delete(_ report: MergedBranchReport, names: Set<String>? = nil) -> MergedBranchReport {
        var result = report
        let git = Git(path: report.path)
        let fresh = Self.report(
            at: report.path, projectID: report.projectID, projectName: report.projectName,
            includeRemote: report.includesRemote
        )
        let stillMerged = Dictionary(uniqueKeysWithValues: fresh.branches.map { ($0.name, $0) })
        var remaining: [MergedBranchReport.Branch] = []

        for branch in report.branches {
            guard names?.contains(branch.name) ?? true else {
                remaining.append(branch)
                continue
            }
            guard let current = stillMerged[branch.name] else {
                result.errors.append("\(branch.name): no longer merged or now checked out, kept")
                remaining.append(branch)
                continue
            }
            var left = branch
            var localDone = !branch.isLocal
            if branch.isLocal {
                // `-d` refuses squash-merged branches (their commits are not ancestors of main); the
                // squash check above has verified that their changes are in main.
                let flag = current.reason == .merged ? "-d" : "-D"
                let outcome = git.runReportingErrors("branch", flag, branch.name)
                if outcome.succeeded {
                    result.deleted.append(branch.name)
                    localDone = true
                } else {
                    result.errors.append("\(branch.name): \(outcome.output)")
                }
            }
            var remoteDone = branch.remoteRef == nil
            if let remoteRef = branch.remoteRef {
                if current.remoteRef != remoteRef {
                    result.errors.append("\(remoteRef): no longer merged, kept on the remote")
                } else if let error = deleteOnRemote(remoteRef, git: git) {
                    result.errors.append("\(remoteRef): \(error)")
                } else {
                    result.deleted.append(remoteRef)
                    remoteDone = true
                }
            }
            switch (localDone, remoteDone) {
            case (true, true):
                continue
            case (true, false):
                // The local branch is gone, the remote one is left: offer it again on its own.
                left.name = branch.remoteRef ?? branch.name
                left.isLocal = false
                left.upstream = nil
            case (false, true):
                left.remoteRef = nil
            case (false, false):
                break
            }
            remaining.append(left)
        }
        result.branches = remaining
        return result
    }

    /// Runs `git push origin --delete <branch>` for `remoteRef` (`origin/<branch>`) and returns the error
    /// output, nil on success. The push only goes through if the branch on the server is still at the
    /// commit that was checked (`--force-with-lease`), so commits pushed since the last fetch are not lost.
    static func deleteOnRemote(_ remoteRef: String, git: Git) -> String? {
        let prefix = remote + "/"
        guard remoteRef.hasPrefix(prefix) else { return "not a branch on \(remote)" }
        let branch = String(remoteRef.dropFirst(prefix.count))
        guard let commit = git.run("rev-parse", "--verify", "--quiet", "refs/remotes/\(remoteRef)") else {
            return "remote-tracking branch not found"
        }
        let outcome = git.runReportingErrors(
            "push", "--quiet", "--force-with-lease=refs/heads/\(branch):\(commit)",
            remote, "--delete", "refs/heads/\(branch)"
        )
        return outcome.succeeded ? nil : outcome.output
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
    public func mergedBranchReports(
        project projectReference: String? = nil, fetch: Bool = false, includeRemote: Bool = false
    ) async throws -> [MergedBranchReport] {
        let projects = try projectReference.map { [try findRepository($0)] } ?? repositories()
        let local = projects.compactMap { project in project.localPath.map { (project.id, project.name, $0) } }
        if let projectReference, local.isEmpty {
            throw CockpitError.invalidInput("'\(projectReference)' has no local clone.")
        }
        let reports = await withTaskGroup(of: MergedBranchReport.self) { group in
            for (id, name, path) in local {
                group.addTask {
                    MergedBranches.report(at: path, projectID: id, projectName: name, fetch: fetch, includeRemote: includeRemote)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        return reports
            .filter { projectReference != nil || !$0.branches.isEmpty }
            .sorted { $0.projectName.localizedStandardCompare($1.projectName) == .orderedAscending }
    }
}
