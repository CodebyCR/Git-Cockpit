import Foundation

/// Clones sharing an upstream, with the working copy state of each clone.
/// Used by `gitcockpit duplicates` and the MCP tool `find_duplicates`.
///
/// Agents get more than the raw state: which clone to keep (`recommendedKeep`) and, per clone,
/// whether deleting it would lose anything (`safeToRemove` with the `blockers` that prevent it).
public struct DuplicateReport: Encodable, Sendable {
    public struct Clone: Encodable, Sendable {
        public var projectID: Int64
        public var name: String
        public var localPath: String
        public var git: GitStatus?
        /// Cards per column on this clone's board.
        public var cardCounts: [String: Int]
        public var agentEntries: Int
        public var hasNotes: Bool
        /// Links to external pages (see `ProjectReference`).
        public var references: Int
        public var tags: [String]
        /// True if deleting the folder loses nothing: no uncommitted changes, nothing unpushed,
        /// and no board data (cards, notes, references, agent entries) that only this clone's project holds.
        /// Nil without git state.
        public var safeToRemove: Bool?
        /// Why `safeToRemove` is false, in plain words.
        public var blockers: [String]
    }

    public var upstream: String
    public var clones: [Clone]
    /// True if the clones are on different commits (or branches).
    public var diverged: Bool?
    /// Project id of the clone to keep: the one with board data, then the most recent commit.
    public var recommendedKeep: Int64?
    /// One-line summary for agents and the command line.
    public var advice: String

    /// Reading the git state runs a few `git` commands per clone.
    /// - Parameter projectID: only the group containing this project.
    public static func make(store: CockpitStore, includeGitState: Bool = true, projectID: Int64? = nil) throws -> [DuplicateReport] {
        var groups = try store.duplicateGroups()
        if let projectID {
            groups = groups.filter { $0.projects.contains { $0.id == projectID } }
        }
        guard !groups.isEmpty else { return [] }

        let counts = try store.cardCounts()
        let agentCounts = try store.agentEntryCounts()
        let referenceCounts = Dictionary(grouping: try store.references(), by: \.repositoryID).mapValues(\.count)
        let tagNames = Dictionary(uniqueKeysWithValues: try store.tags().map { ($0.id, $0.name) })
        let tagIDs = try store.repositoryTagIDs()

        return groups.map { group in
            var clones = group.projects.compactMap { project -> Clone? in
                guard let path = project.localPath else { return nil }
                let cardCounts = counts[project.id] ?? [:]
                return Clone(
                    projectID: project.id,
                    name: project.name,
                    localPath: path,
                    git: includeGitState ? GitStatus.read(at: path) : nil,
                    cardCounts: Dictionary(uniqueKeysWithValues: cardCounts.map { ($0.key.rawValue, $0.value) }),
                    agentEntries: agentCounts[project.id] ?? 0,
                    hasNotes: !project.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    references: referenceCounts[project.id] ?? 0,
                    tags: (tagIDs[project.id] ?? []).compactMap { tagNames[$0] }.sorted(),
                    safeToRemove: nil,
                    blockers: []
                )
            }

            let keep = recommendedClone(clones)
            for index in clones.indices {
                clones[index].blockers = blockers(for: clones[index], keep: keep, includeGitState: includeGitState)
                if includeGitState, clones[index].git != nil {
                    clones[index].blockers += otherLocalWork(at: clones[index].localPath, current: clones[index].git?.branch)
                }
                clones[index].safeToRemove = includeGitState ? clones[index].blockers.isEmpty : nil
            }

            let states = Set(clones.compactMap { $0.git.map { "\($0.branch ?? "")@\($0.head ?? "")" } })
            let diverged = includeGitState ? states.count > 1 : nil
            return DuplicateReport(
                upstream: group.upstream,
                clones: clones,
                diverged: diverged,
                recommendedKeep: keep?.projectID,
                advice: advice(clones, keep: keep, diverged: diverged)
            )
        }
    }

    // MARK: - Recommendation

    private static func boardWeight(_ clone: Clone) -> Int {
        clone.cardCounts.values.reduce(0, +) + clone.agentEntries + clone.references + (clone.hasNotes ? 1 : 0) + clone.tags.count
    }

    /// Board data first (moving it is work), then unsaved work, then the newest commit, then the shortest path.
    private static func recommendedClone(_ clones: [Clone]) -> Clone? {
        clones.max { lhs, rhs in
            let left = (boardWeight(lhs), lhs.git.map(hasLocalWork) ?? false, lhs.git?.lastCommitDate ?? .distantPast, -lhs.localPath.count)
            let right = (boardWeight(rhs), rhs.git.map(hasLocalWork) ?? false, rhs.git?.lastCommitDate ?? .distantPast, -rhs.localPath.count)
            if left.0 != right.0 { return left.0 < right.0 }
            if left.1 != right.1 { return !left.1 }
            if left.2 != right.2 { return left.2 < right.2 }
            return left.3 < right.3
        }
    }

    private static func hasLocalWork(_ git: GitStatus) -> Bool {
        git.uncommittedChanges > 0 || (git.ahead ?? 0) > 0
    }

    private static func blockers(for clone: Clone, keep: Clone?, includeGitState: Bool) -> [String] {
        var result: [String] = []
        if clone.projectID == keep?.projectID { result.append("recommended clone to keep") }
        if let git = clone.git {
            result += localWork(git)
        } else if includeGitState {
            result.append("git state could not be read")
        }
        let cards = clone.cardCounts.values.reduce(0, +)
        if cards > 0 { result.append("\(cards) card(s) on its board") }
        if clone.agentEntries > 0 { result.append("\(clone.agentEntries) agent entr\(clone.agentEntries == 1 ? "y" : "ies")") }
        if clone.hasNotes { result.append("project notes") }
        if clone.references > 0 { result.append("\(clone.references) reference(s)") }
        return result
    }

    /// Work on the checked-out branch that exists only in this clone.
    static func localWork(_ git: GitStatus) -> [String] {
        var result: [String] = []
        if git.uncommittedChanges > 0 { result.append("\(git.uncommittedChanges) uncommitted change(s)") }
        if let ahead = git.ahead, ahead > 0 { result.append("\(ahead) unpushed commit(s) on \(git.branch ?? "HEAD")") }
        if git.upstream == nil { result.append("branch \(git.branch ?? "HEAD") has no tracking branch, unpushed commits unknown") }
        return result
    }

    /// Work outside the checked-out branch that deleting the folder would lose:
    /// other local branches with unpushed commits or without a remote, and stashes.
    static func otherLocalWork(at path: String, current: String?) -> [String] {
        let git = Git(path: path)
        var result: [String] = []
        let branches = git.run("for-each-ref", "--format=%(refname:short)\u{1f}%(upstream)\u{1f}%(upstream:track)", "refs/heads")?
            .split(whereSeparator: \.isNewline) ?? []
        for line in branches {
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count == 3, fields[0] != current else { continue }
            if fields[1].isEmpty {
                result.append("local branch \(fields[0]) has no remote")
            } else if fields[2].contains("ahead") {
                result.append("branch \(fields[0]) has unpushed commits \(fields[2])")
            } else if fields[2].contains("gone") {
                // Nothing left to compare with: its commits may exist only here.
                result.append("branch \(fields[0]) was deleted on the remote, unpushed commits unknown")
            }
        }
        if let stashes = git.run("stash", "list"), !stashes.isEmpty {
            result.append("\(stashes.split(whereSeparator: \.isNewline).count) stash(es)")
        }
        return result
    }

    private static func advice(_ clones: [Clone], keep: Clone?, diverged: Bool?) -> String {
        guard let keep else { return "No local clones." }
        let removable = clones.filter { $0.safeToRemove == true }
        var parts = ["Keep \(keep.localPath) (project \(keep.projectID))."]
        if diverged == nil {
            parts.append("Git state not read; run with git state to see what can be removed.")
        } else if removable.isEmpty {
            parts.append("No other clone can be removed without losing work or board data; push, commit or move it first.")
        } else {
            parts.append("Safe to remove: " + removable.map(\.localPath).joined(separator: ", ") + ".")
        }
        if diverged == true { parts.append("The clones are on different commits.") }
        return parts.joined(separator: " ")
    }
}

/// JSON settings shared by the CLI and the MCP server: snake_case keys, ISO dates.
public enum CockpitJSON {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
