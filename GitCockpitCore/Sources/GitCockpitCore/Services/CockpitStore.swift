//
//  CockpitStore.swift
//  GitCockpitCore
//
//  The data API of Git Cockpit. The app and the MCP server both work
//  exclusively through this type; it is the only place that knows SQL.
//

import Foundation

public final class CockpitStore: @unchecked Sendable {
    public let database: SQLiteDatabase

    /// `$GITCOCKPIT_DB` or `~/Library/Application Support/GitCockpit/cockpit.sqlite`.
    public static var defaultDatabaseURL: URL {
        if let override = ProcessInfo.processInfo.environment["GITCOCKPIT_DB"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return URL.applicationSupportDirectory
            .appending(path: "GitCockpit", directoryHint: .isDirectory)
            .appending(path: "cockpit.sqlite")
    }

    public init(url: URL = CockpitStore.defaultDatabaseURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        database = try SQLiteDatabase(path: url.path)
        try Schema.migrate(database)
        try ensureDefaultTags()
    }

    private init(database: SQLiteDatabase) throws {
        self.database = database
        try Schema.migrate(database)
        try ensureDefaultTags()
    }

    public static func inMemory() throws -> CockpitStore {
        try CockpitStore(database: SQLiteDatabase(path: ":memory:"))
    }

    /// Changes whenever another process (e.g. the MCP server) committed.
    public func dataVersion() -> Int64 {
        database.dataVersion()
    }

    // MARK: - Search paths

    public func searchPaths() throws -> [SearchPath] {
        try database.query("SELECT id, path FROM search_path ORDER BY path COLLATE NOCASE;").map {
            SearchPath(id: $0.int64("id")!, path: $0.string("path")!)
        }
    }

    @discardableResult
    public func addSearchPath(_ path: String) throws -> SearchPath {
        // Asking for exactly this folder outweighs having it ignored before.
        try database.run("DELETE FROM ignored_path WHERE path = ?;", [Self.canonicalPath(path)])
        try database.run(
            "INSERT OR IGNORE INTO search_path (path, created_at) VALUES (?, ?);",
            [path, Date.now]
        )
        let row = try database.query("SELECT id, path FROM search_path WHERE path = ?;", [path]).first!
        return SearchPath(id: row.int64("id")!, path: row.string("path")!)
    }

    public func removeSearchPath(id: Int64) throws {
        try database.run("DELETE FROM search_path WHERE id = ?;", [id])
    }

    // MARK: - Tags

    public func tags() throws -> [Tag] {
        try database.query("SELECT * FROM tag ORDER BY name COLLATE NOCASE;").map(Self.tag)
    }

    @discardableResult
    public func createTag(name: String, red: Double, green: Double, blue: Double) throws -> Tag {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CockpitError.invalidInput("Tag name must not be empty.") }
        guard try database.query("SELECT 1 FROM tag WHERE name = ?;", [trimmed]).isEmpty else {
            throw CockpitError.duplicate("tag '\(trimmed)'")
        }

        let id = try database.insert(
            "INSERT INTO tag (name, red, green, blue) VALUES (?, ?, ?, ?);",
            [trimmed, red, green, blue]
        )
        return Tag(id: id, name: trimmed, red: red, green: green, blue: blue)
    }

    /// Renames and/or recolors a tag. Names stay unique (case-insensitive).
    @discardableResult
    public func updateTag(id: Int64, name: String, red: Double, green: Double, blue: Double) throws -> Tag {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CockpitError.invalidInput("Tag name must not be empty.") }
        guard try database.query(
            "SELECT 1 FROM tag WHERE name = ? COLLATE NOCASE AND id != ?;", [trimmed, id]
        ).isEmpty else {
            throw CockpitError.duplicate("tag '\(trimmed)'")
        }
        guard try database.run(
            "UPDATE tag SET name = ?, red = ?, green = ?, blue = ? WHERE id = ?;",
            [trimmed, red, green, blue, id]
        ) > 0 else {
            throw CockpitError.notFound("tag \(id)")
        }
        return try database.query("SELECT * FROM tag WHERE id = ?;", [id]).first.map(Self.tag)!
    }

    /// Deletes a tag. Built-in tags (favorites) are refused.
    public func deleteTag(id: Int64) throws {
        if let tag = try database.query("SELECT * FROM tag WHERE id = ?;", [id]).first.map(Self.tag), tag.isSystemTag {
            throw CockpitError.protectedTag(tag.name)
        }
        try database.run("DELETE FROM tag WHERE id = ?;", [id])
    }

    /// The favorites tag. Every database has one (see `ensureDefaultTags`).
    public func favoriteTag() throws -> Tag {
        if let tag = try database.query("SELECT * FROM tag WHERE system_key = ?;", [Tag.favoriteKey]).first.map(Self.tag) {
            return tag
        }
        try ensureDefaultTags()
        return try database.query("SELECT * FROM tag WHERE system_key = ?;", [Tag.favoriteKey]).first.map(Self.tag)!
    }

    /// Adds or removes the favorites tag of a project.
    public func setFavorite(_ isFavorite: Bool, forRepository repositoryID: Int64) throws {
        let favorite = try favoriteTag()
        guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
        if isFavorite {
            try database.run(
                "INSERT OR IGNORE INTO repository_tag (repository_id, tag_id) VALUES (?, ?);",
                [repositoryID, favorite.id]
            )
        } else {
            try database.run(
                "DELETE FROM repository_tag WHERE repository_id = ? AND tag_id = ?;",
                [repositoryID, favorite.id]
            )
        }
    }

    /// Creates the built-in tags if they are missing. An existing tag with a matching name
    /// (e.g. a hand-made "Favoriten") is adopted instead of adding a second one.
    func ensureDefaultTags() throws {
        let german = Locale.preferredLanguages.first?.hasPrefix("de") == true
        var builtIns: [(key: String, names: [String], name: String, color: (Double, Double, Double))] = [
            (Tag.favoriteKey, Self.favoriteTagNames, german ? "Favoriten" : "Favorites", (1.0, 0.72, 0.0))
        ]
        builtIns += AutoTag.allCases.map { tag in
            (tag.rawValue, tag.adoptableNames, german ? tag.germanName : tag.englishName, tag.color)
        }

        try database.transaction {
            for builtIn in builtIns {
                guard try database.query("SELECT 1 FROM tag WHERE system_key = ?;", [builtIn.key]).isEmpty else { continue }
                let placeholders = builtIn.names.map { _ in "?" }.joined(separator: ", ")
                let adopted = try database.run(
                    """
                    UPDATE tag SET system_key = ? WHERE system_key IS NULL AND id = (
                        SELECT id FROM tag WHERE name IN (\(placeholders)) AND system_key IS NULL ORDER BY id LIMIT 1
                    );
                    """,
                    [builtIn.key] + builtIn.names
                )
                guard adopted == 0 else { continue }
                // A tag of the same name may already be another built-in; then add a suffix.
                var name = builtIn.name
                while try !database.query("SELECT 1 FROM tag WHERE name = ?;", [name]).isEmpty { name += " ✦" }
                try database.run(
                    "INSERT INTO tag (name, red, green, blue, system_key) VALUES (?, ?, ?, ?, ?);",
                    [name, builtIn.color.0, builtIn.color.1, builtIn.color.2, builtIn.key]
                )
            }
        }
    }

    /// Names an existing tag may already carry for favorites (compared case-insensitively).
    static let favoriteTagNames = ["Favoriten", "Favorit", "Favorites", "Favorite", "Favourites", "Favourite"]

    /// Replaces the tags assigned to a project. Tags of its cards are not affected.
    public func setTags(_ tagIDs: [Int64], forRepository repositoryID: Int64) throws {
        try database.transaction {
            // Automatic tags are kept: Git Cockpit assigns them (`refreshAutoTags`), not the caller.
            try database.run("""
                DELETE FROM repository_tag WHERE repository_id = ?1
                AND tag_id NOT IN (SELECT id FROM tag WHERE system_key IN (\(AutoTag.sqlList)));
                """, [repositoryID])
            let automatic = Set(try database.query(
                "SELECT id FROM tag WHERE system_key IN (\(AutoTag.sqlList));"
            ).compactMap { $0.int64("id") })
            for tagID in tagIDs where !automatic.contains(tagID) {
                try database.run(
                    "INSERT OR IGNORE INTO repository_tag (repository_id, tag_id) VALUES (?, ?);",
                    [repositoryID, tagID]
                )
            }
        }
    }

    // MARK: - Repository wrappers (projects)

    public func repositories() throws -> [RepositoryWrapper] {
        try database.query("SELECT * FROM repository_wrapper ORDER BY name COLLATE NOCASE;").map(Self.repository)
    }

    public func repository(id: Int64) throws -> RepositoryWrapper? {
        try database.query("SELECT * FROM repository_wrapper WHERE id = ?;", [id]).first.map(Self.repository)
    }

    public func repository(localPath: String) throws -> RepositoryWrapper? {
        try database.query("SELECT * FROM repository_wrapper WHERE local_path = ?;", [localPath])
            .first.map(Self.repository)
    }

    /// The project for a GitHub repository; a local clone is preferred over a GitHub-only entry.
    public func repository(githubFullName: String) throws -> RepositoryWrapper? {
        try database.query(
            "SELECT * FROM repository_wrapper WHERE github_full_name = ? ORDER BY local_path IS NULL, id LIMIT 1;",
            [githubFullName]
        ).first.map(Self.repository)
    }

    /// A GitHub-only project (no local clone) for `githubFullName`, if any.
    private func gitHubOnlyRepository(_ githubFullName: String) throws -> RepositoryWrapper? {
        try database.query(
            "SELECT * FROM repository_wrapper WHERE github_full_name = ? AND local_path IS NULL ORDER BY id LIMIT 1;",
            [githubFullName]
        ).first.map(Self.repository)
    }

    /// Resolves a user-supplied reference: numeric id, `owner/repo`, local path or name.
    public func findRepository(_ reference: String) throws -> RepositoryWrapper {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)

        if let id = Int64(reference), let match = try repository(id: id) { return match }
        if let match = try repository(githubFullName: reference) { return match }
        if let match = try repository(localPath: (reference as NSString).expandingTildeInPath) { return match }

        let byName = try database.query(
            "SELECT * FROM repository_wrapper WHERE name = ? COLLATE NOCASE;", [reference]
        ).map(Self.repository)
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 {
            let options = byName.map { $0.githubFullName ?? $0.localPath ?? "#\($0.id)" }.joined(separator: ", ")
            throw CockpitError.invalidInput("'\(reference)' is ambiguous: \(options)")
        }
        throw CockpitError.notFound("project '\(reference)'")
    }

    /// Creates or updates the project for a local clone and/or GitHub repository.
    ///
    /// - A local clone is identified by its path; every clone gets its own project.
    /// - A GitHub-only project is claimed by the first local clone of that repository
    ///   (its notes, cards and tags move along).
    /// - Upserting only a GitHub name returns an existing project for it if there is one.
    @discardableResult
    public func upsertRepository(name: String, localPath: String?, githubFullName: String?) throws -> RepositoryWrapper {
        guard localPath != nil || githubFullName != nil else {
            throw CockpitError.invalidInput("A project needs a local path or a GitHub repository.")
        }

        return try database.transaction {
            let now = Date.now

            guard let localPath else {
                // GitHub-only upsert.
                if let existing = try repository(githubFullName: githubFullName!) { return existing }
                return try insertRepository(name: name, localPath: nil, githubFullName: githubFullName, now: now)
            }

            if let existing = try repository(localPath: localPath) {
                if existing.githubFullName == nil, let githubFullName {
                    if let remoteOnly = try gitHubOnlyRepository(githubFullName) {
                        try merge(remoteOnly, into: existing)
                    }
                    try database.run(
                        "UPDATE repository_wrapper SET github_full_name = ?, updated_at = ? WHERE id = ?;",
                        [githubFullName, now, existing.id]
                    )
                }
                return try repository(id: existing.id)!
            }

            if let githubFullName, let remoteOnly = try gitHubOnlyRepository(githubFullName) {
                try database.run(
                    "UPDATE repository_wrapper SET local_path = ?, name = ?, updated_at = ? WHERE id = ?;",
                    [localPath, name, now, remoteOnly.id]
                )
                return try repository(id: remoteOnly.id)!
            }

            return try insertRepository(name: name, localPath: localPath, githubFullName: githubFullName, now: now)
        }
    }

    private func insertRepository(name: String, localPath: String?, githubFullName: String?, now: Date) throws -> RepositoryWrapper {
        try database.run(
            """
            INSERT INTO repository_wrapper (name, local_path, github_full_name, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?);
            """,
            [name, localPath, githubFullName, now, now]
        )
        return try repository(id: database.lastInsertRowID)!
    }

    public func setNotes(_ notes: String, forRepository repositoryID: Int64) throws {
        let changed = try database.run(
            "UPDATE repository_wrapper SET notes = ?, updated_at = ? WHERE id = ?;",
            [notes, Date.now, repositoryID]
        )
        guard changed > 0 else { throw CockpitError.notFound("project #\(repositoryID)") }
    }

    public func deleteRepository(id: Int64) throws {
        try database.run("DELETE FROM repository_wrapper WHERE id = ?;", [id])
    }

    // MARK: - Cards (kanban)

    public func cards(repositoryID: Int64) throws -> [Card] {
        try database.query(
            "SELECT * FROM card WHERE repository_id = ? ORDER BY position, id;", [repositoryID]
        ).map(Self.card)
    }

    public func card(id: Int64) throws -> Card {
        guard let card = try database.query("SELECT * FROM card WHERE id = ?;", [id]).first.map(Self.card) else {
            throw CockpitError.notFound("card #\(id)")
        }
        return card
    }

    /// Number of cards per status for every project.
    public func cardCounts() throws -> [Int64: [CardStatus: Int]] {
        var result: [Int64: [CardStatus: Int]] = [:]
        let rows = try database.query("SELECT repository_id, status, COUNT(*) AS n FROM card GROUP BY repository_id, status;")
        for row in rows {
            guard let status = row.string("status").map(CardStatus.init(rawValue:)) else { continue }
            result[row.int64("repository_id")!, default: [:]][status] = Int(row.int64("n")!)
        }
        return result
    }

    /// - Parameter readsTags: Tags the card with the `#words` in its text (see `HashTags`).
    @discardableResult
    public func addCard(
        repositoryID: Int64, title: String, body: String = "", status: CardStatus = .todo, readsTags: Bool = true
    ) throws -> Card {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CockpitError.invalidInput("Card title must not be empty.") }
        guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
        _ = try column(status)

        return try database.transaction {
            let now = Date.now
            try database.run(
                """
                INSERT INTO card (repository_id, title, body, status, position, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?);
                """,
                [repositoryID, title, body, status.rawValue, try nextPosition(repositoryID, status), now, now]
            )
            let card = try card(id: database.lastInsertRowID)
            if readsTags { try updateTags(of: card) }
            return card
        }
    }

    @discardableResult
    public func updateCard(id: Int64, title: String? = nil, body: String? = nil) throws -> Card {
        let previous = try card(id: id)
        var current = previous
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CockpitError.invalidInput("Card title must not be empty.") }
            current.title = trimmed
        }
        if let body { current.body = body }

        return try database.transaction {
            try database.run(
                "UPDATE card SET title = ?, body = ?, updated_at = ? WHERE id = ?;",
                [current.title, current.body, Date.now, id]
            )
            // Imported issues are not tagged; saving one without a change must not do it either.
            if !previous.hasIssue || previous.title != current.title || previous.body != current.body {
                try updateTags(of: current)
            }
            return try card(id: id)
        }
    }

    /// Moves a card to `status`, at `index` within that column (end of column if nil).
    /// This only touches the database; use `IssueSyncService.moveCard` to also sync GitHub.
    @discardableResult
    public func moveCard(id: Int64, to status: CardStatus, index: Int? = nil) throws -> Card {
        try database.transaction {
            _ = try column(status)
            let moving = try card(id: id)
            var column = try database.query(
                "SELECT id FROM card WHERE repository_id = ? AND status = ? AND id != ? ORDER BY position, id;",
                [moving.repositoryID, status.rawValue, id]
            ).compactMap { $0.int64("id") }

            let insertAt = min(max(index ?? column.count, 0), column.count)
            column.insert(id, at: insertAt)

            let now = Date.now
            for (position, cardID) in column.enumerated() {
                try database.run(
                    "UPDATE card SET position = ?, status = ?, updated_at = CASE WHEN id = ? THEN ? ELSE updated_at END WHERE id = ?;",
                    [Double(position), status.rawValue, id, now, cardID]
                )
            }
            return try card(id: id)
        }
    }

    public func deleteCard(id: Int64) throws {
        let changed = try database.run("DELETE FROM card WHERE id = ?;", [id])
        guard changed > 0 else { throw CockpitError.notFound("card #\(id)") }
    }

    @discardableResult
    public func linkIssue(cardID: Int64, number: Int, url: URL, state: IssueState) throws -> Card {
        try database.run(
            "UPDATE card SET issue_number = ?, issue_url = ?, issue_state = ?, updated_at = ? WHERE id = ?;",
            [number, url.absoluteString, state.rawValue, Date.now, cardID]
        )
        return try card(id: cardID)
    }

    public func setIssueState(cardID: Int64, state: IssueState) throws {
        try database.run("UPDATE card SET issue_state = ? WHERE id = ?;", [state.rawValue, cardID])
    }

    /// Adds open GitHub issues as cards in the "GitHub Issues" column, linked to their issue.
    /// Issues that already have a card in this project (in any column) are skipped.
    /// - Returns: The new cards, in the order of `issues`.
    @discardableResult
    public func importIssues(_ issues: [GitHubOpenIssue], repositoryID: Int64) throws -> [Card] {
        guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
        return try database.transaction {
            var known = Set(try database.query(
                "SELECT issue_number FROM card WHERE repository_id = ? AND issue_number IS NOT NULL;", [repositoryID]
            ).compactMap { $0.int64("issue_number").map(Int.init) })

            var imported: [Card] = []
            for issue in issues where !issue.isPullRequest && !known.contains(issue.number) {
                let title = issue.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let card = try addCard(
                    repositoryID: repositoryID,
                    title: title.isEmpty ? "#\(issue.number)" : title,
                    body: issue.body ?? "",
                    status: .issues,
                    // `#words` in an issue were not written with the user's tags in mind.
                    readsTags: false
                )
                imported.append(try linkIssue(cardID: card.id, number: issue.number, url: issue.htmlURL, state: issue.state))
                known.insert(issue.number)
            }
            return imported
        }
    }

    public func cardsWithIssues(repositoryID: Int64? = nil) throws -> [Card] {
        if let repositoryID {
            return try database.query(
                "SELECT * FROM card WHERE issue_number IS NOT NULL AND repository_id = ?;", [repositoryID]
            ).map(Self.card)
        }
        return try database.query("SELECT * FROM card WHERE issue_number IS NOT NULL;").map(Self.card)
    }

    // MARK: - Private

    private func nextPosition(_ repositoryID: Int64, _ status: CardStatus) throws -> Double {
        let row = try database.query(
            "SELECT MAX(position) AS maxPosition FROM card WHERE repository_id = ? AND status = ?;",
            [repositoryID, status.rawValue]
        ).first
        return (row?.double("maxPosition") ?? -1) + 1
    }

    /// Moves cards, agent entries, references, tags and notes from `source` to `target` and deletes `source`.
    func merge(_ source: RepositoryWrapper, into target: RepositoryWrapper) throws {
        try database.run("UPDATE card SET repository_id = ? WHERE repository_id = ?;", [target.id, source.id])
        try database.run("UPDATE agent_entry SET repository_id = ? WHERE repository_id = ?;", [target.id, source.id])
        try database.run(
            "UPDATE OR IGNORE project_reference SET repository_id = ? WHERE repository_id = ?;", [target.id, source.id]
        )
        // Links to the source project would be deleted with it (ON DELETE CASCADE).
        try database.run(
            "UPDATE OR IGNORE card_link SET target_repository_id = ? WHERE target_repository_id = ?;",
            [target.id, source.id]
        )
        try database.run(
            "INSERT OR IGNORE INTO repository_tag (repository_id, tag_id) SELECT ?, tag_id FROM repository_tag WHERE repository_id = ?;",
            [target.id, source.id]
        )
        let notes = [target.notes, source.notes].filter { !$0.isEmpty }.joined(separator: "\n\n")
        try database.run("UPDATE repository_wrapper SET notes = ? WHERE id = ?;", [notes, target.id])
        try database.run("DELETE FROM repository_wrapper WHERE id = ?;", [source.id])
    }

    static func tag(_ row: SQLiteRow) -> Tag {
        Tag(
            id: row.int64("id")!,
            name: row.string("name")!,
            red: row.double("red") ?? 0,
            green: row.double("green") ?? 0,
            blue: row.double("blue") ?? 0,
            systemKey: row.string("system_key")
        )
    }

    static func repository(_ row: SQLiteRow) -> RepositoryWrapper {
        RepositoryWrapper(
            id: row.int64("id")!,
            name: row.string("name")!,
            localPath: row.string("local_path"),
            githubFullName: row.string("github_full_name"),
            notes: row.string("notes") ?? "",
            createdAt: row.date("created_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }

    static func card(_ row: SQLiteRow) -> Card {
        Card(
            id: row.int64("id")!,
            repositoryID: row.int64("repository_id")!,
            title: row.string("title")!,
            body: row.string("body") ?? "",
            status: row.string("status").map(CardStatus.init(rawValue:)) ?? .todo,
            position: row.double("position") ?? 0,
            issueNumber: row.int64("issue_number").map(Int.init),
            issueURL: row.string("issue_url").flatMap(URL.init(string:)),
            issueState: row.string("issue_state").flatMap(IssueState.init(rawValue:)),
            createdAt: row.date("created_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }
}
