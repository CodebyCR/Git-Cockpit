//
//  AutoTags.swift
//  GitCockpitCore
//
//  Built-in tags Git Cockpit assigns itself from the commit activity of the local branches:
//  "Latest", "Today's Favorite", "Week's Favorite" and "Stale".
//

import Foundation

/// An automatic tag. Its raw value is the tag's `system_key`.
public enum AutoTag: String, CaseIterable, Codable, Sendable {
    /// Last commit on a local branch at most `latestDays` ago.
    case latest = "auto_latest"
    /// Most of your own commits today (top `todayLimit`).
    case todaysFavorite = "auto_today"
    /// Most of your own commits in the last 7 days (top `weekLimit`).
    case weeksFavorite = "auto_week"
    /// No commit on a local branch for more than `staleDays`.
    case stale = "auto_stale"

    public static let latestDays = 7
    public static let staleDays = 180
    public static let todayLimit = 3
    public static let weekLimit = 5

    var englishName: String {
        switch self {
        case .latest: "Latest"
        case .todaysFavorite: "Today's Favorite"
        case .weeksFavorite: "Week's Favorite"
        case .stale: "Stale"
        }
    }

    var germanName: String {
        switch self {
        case .latest: "Aktuell"
        case .todaysFavorite: "Tagesfavorit"
        case .weeksFavorite: "Wochenfavorit"
        case .stale: "Verstaubt"
        }
    }

    /// Hand-made tags with one of these names become the built-in tag (compared case-insensitively).
    var adoptableNames: [String] {
        switch self {
        case .latest: ["Latest", "Aktuell", "Neueste"]
        case .todaysFavorite: ["Today's Favorite", "Days Favorit", "Day's Favorite", "Tagesfavorit"]
        case .weeksFavorite: ["Week's Favorite", "Wochenfavorit"]
        case .stale: ["Stale", "Verstaubt", "Inaktiv"]
        }
    }

    var color: (Double, Double, Double) {
        switch self {
        case .latest: (0.20, 0.62, 0.98)
        case .todaysFavorite: (1.0, 0.42, 0.20)
        case .weeksFavorite: (0.72, 0.38, 0.95)
        case .stale: (0.55, 0.55, 0.58)
        }
    }

    /// SF Symbol for the sidebar.
    public var systemImage: String {
        switch self {
        case .latest: "clock"
        case .todaysFavorite: "flame"
        case .weeksFavorite: "chart.bar"
        case .stale: "moon.zzz"
        }
    }

    /// What the tag means, for tooltips and the MCP server.
    public var explanation: String {
        switch self {
        case .latest: "Commit on a local branch in the last \(Self.latestDays) days"
        case .todaysFavorite: "Among the \(Self.todayLimit) repositories with most of your commits today"
        case .weeksFavorite: "Among the \(Self.weekLimit) repositories with most of your commits in the last 7 days"
        case .stale: "No commit for more than \(Self.staleDays) days"
        }
    }

    /// `'auto_latest', 'auto_today', …` for `system_key IN (…)`.
    static var sqlList: String { allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ") }
}

/// Commit activity of one clone, read from its local branches.
public struct RepositoryActivity: Sendable {
    public var lastCommit: Date?
    /// Commits by the configured `user.email` since the start of today / in the last 7 days.
    public var ownCommitsToday: Int
    public var ownCommitsThisWeek: Int

    public static func read(at path: String, now: Date = .now, calendar: Calendar = .current) -> RepositoryActivity {
        let git = Git(path: path)
        let lastCommit = git.run("log", "--branches", "-1", "--format=%ct")
            .flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        var activity = RepositoryActivity(lastCommit: lastCommit, ownCommitsToday: 0, ownCommitsThisWeek: 0)

        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        guard let lastCommit, lastCommit >= weekAgo,
              let email = git.run("config", "user.email"), !email.isEmpty,
              let log = git.run(
                "log", "--branches", "--no-merges", "--format=%ct",
                "--since=\(Int(weekAgo.timeIntervalSince1970))", "--author=<\(email)>"
              )
        else { return activity }

        let startOfToday = calendar.startOfDay(for: now)
        let dates = log.split(whereSeparator: \.isNewline)
            .compactMap { TimeInterval($0) }.map(Date.init(timeIntervalSince1970:))
        activity.ownCommitsThisWeek = dates.count
        activity.ownCommitsToday = dates.filter { $0 >= startOfToday }.count
        return activity
    }

    /// The automatic tags per project, from the activity of every local project.
    public static func assignments(_ activities: [Int64: RepositoryActivity], now: Date = .now) -> [AutoTag: Set<Int64>] {
        var result: [AutoTag: Set<Int64>] = Dictionary(uniqueKeysWithValues: AutoTag.allCases.map { ($0, []) })
        let latestCutoff = now.addingTimeInterval(-Double(AutoTag.latestDays) * 86_400)
        let staleCutoff = now.addingTimeInterval(-Double(AutoTag.staleDays) * 86_400)

        for (id, activity) in activities {
            guard let last = activity.lastCommit else { continue }
            if last >= latestCutoff { result[.latest, default: []].insert(id) }
            if last < staleCutoff { result[.stale, default: []].insert(id) }
        }
        func top(_ limit: Int, by count: (RepositoryActivity) -> Int) -> Set<Int64> {
            Set(activities.filter { count($0.value) > 0 }
                .sorted { count($0.value) != count($1.value) ? count($0.value) > count($1.value) : $0.key < $1.key }
                .prefix(limit).map(\.key))
        }
        result[.todaysFavorite] = top(AutoTag.todayLimit) { $0.ownCommitsToday }
        result[.weeksFavorite] = top(AutoTag.weekLimit) { $0.ownCommitsThisWeek }
        return result
    }
}

extension CockpitStore {
    /// Reads the commit activity of every local project and updates the automatic tags.
    /// Writes only when an assignment changed, so watchers aren't woken for nothing.
    /// - Returns: Whether anything changed.
    @discardableResult
    public func refreshAutoTags(now: Date = .now) async throws -> Bool {
        let local = try repositories().compactMap { project in project.localPath.map { (project.id, $0) } }
            .filter { FileManager.default.fileExists(atPath: $0.1) }
        let activities = await withTaskGroup(of: (Int64, RepositoryActivity).self) { group in
            for (id, path) in local {
                group.addTask { (id, RepositoryActivity.read(at: path, now: now)) }
            }
            return await group.reduce(into: [Int64: RepositoryActivity]()) { $0[$1.0] = $1.1 }
        }
        return try setAutoTags(RepositoryActivity.assignments(activities, now: now))
    }

    /// Replaces the assignments of the automatic tags. Returns whether anything changed.
    @discardableResult
    public func setAutoTags(_ assignments: [AutoTag: Set<Int64>]) throws -> Bool {
        try ensureDefaultTags()
        return try database.transaction {
            var changed = false
            for autoTag in AutoTag.allCases {
                guard let tagID = try database.query(
                    "SELECT id FROM tag WHERE system_key = ?;", [autoTag.rawValue]
                ).first?.int64("id") else { continue }
                let current = Set(try database.query(
                    "SELECT repository_id FROM repository_tag WHERE tag_id = ?;", [tagID]
                ).compactMap { $0.int64("repository_id") })
                let wanted = assignments[autoTag] ?? []
                for id in current.subtracting(wanted) {
                    try database.run("DELETE FROM repository_tag WHERE repository_id = ? AND tag_id = ?;", [id, tagID])
                    changed = true
                }
                for id in wanted.subtracting(current) {
                    try database.run(
                        "INSERT OR IGNORE INTO repository_tag (repository_id, tag_id) VALUES (?, ?);", [id, tagID]
                    )
                    changed = true
                }
            }
            return changed
        }
    }
}
