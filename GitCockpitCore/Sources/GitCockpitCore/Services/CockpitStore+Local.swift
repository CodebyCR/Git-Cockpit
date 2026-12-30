import Foundation

// MARK: - Registering local repositories

/// Result of `CockpitStore.addLocalRepositories(at:)`.
public struct AddRepositoriesResult: Sendable {
    /// The location stored as search path, or nil if the path already lies inside one.
    public var addedSearchPath: String?
    public var repositories: [RepositoryWrapper]
}

extension CockpitStore {
    /// Registers a repository, or every repository inside a folder, so the app shows it.
    /// The path becomes a search path unless an existing search path already contains it.
    public func addLocalRepositories(at path: String) throws -> AddRepositoriesResult {
        let url = URL(fileURLWithPath: Self.canonicalPath(path))
        guard FileManager.default.directoryExists(atPath: url.path) else {
            throw CockpitError.invalidInput("'\(url.path)' is not a folder.")
        }

        // Ignored clones stay ignored, except one that is asked for itself.
        let ignored = Set(try ignoredPaths().map(\.path)).filter { !Self.path(url.path, isInside: $0) }
        let roots = RepositoryScanner.repositoryRoots(below: url, skipping: ignored)
        guard !roots.isEmpty else {
            throw CockpitError.invalidInput("No git repository found in '\(url.path)'.")
        }

        return try database.transaction {
            for entry in try ignoredPaths() where Self.path(url.path, isInside: entry.path) { try unignorePath(entry.path) }
            let covered = try searchPaths().contains { Self.path(url.path, isInside: $0.path) }
            let added = covered ? nil : try addSearchPath(url.path).path
            let repositories = try roots.map(registerLocalRepository(at:))
            return AddRepositoriesResult(addedSearchPath: added, repositories: repositories)
        }
    }

    /// Creates or updates the project of one local clone (name from the folder, GitHub name from `origin`).
    @discardableResult
    public func registerLocalRepository(at path: String) throws -> RepositoryWrapper {
        try upsertRepository(
            name: URL(fileURLWithPath: path).lastPathComponent,
            localPath: path,
            githubFullName: GitRemote.originURL(ofRepositoryAt: path).flatMap(GitRemote.gitHubFullName)
        )
    }

    /// Absolute path with `~` expanded and symlinks resolved (`/tmp` → `/private/tmp`),
    /// matching the paths the scanner reports.
    public static func canonicalPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard let resolved = unsafe realpath(expanded, nil) else { return URL(fileURLWithPath: expanded).standardizedFileURL.path }
        defer { unsafe free(resolved) }
        return unsafe String(cString: resolved)
    }

    static func path(_ path: String, isInside folder: String) -> Bool {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return path == folder || path.hasPrefix(prefix)
    }
}

// MARK: - Duplicates

/// Several local clones of the same upstream repository.
public struct DuplicateGroup: Sendable {
    /// `owner/repo` or the normalized remote (`host/path`).
    public var upstream: String
    public var projects: [RepositoryWrapper]
}

extension CockpitStore {
    /// Local clones that share an upstream (same `origin`), sorted by upstream.
    /// Clones whose folder no longer exists are ignored.
    public func duplicateGroups() throws -> [DuplicateGroup] {
        let clones = try repositories().filter { project in
            guard let path = project.localPath else { return false }
            return FileManager.default.fileExists(atPath: path)
        }
        let grouped = Dictionary(grouping: clones) { project -> String in
            if let fullName = project.githubFullName { return fullName.lowercased() }
            return project.localPath
                .flatMap(GitRemote.originURL(ofRepositoryAt:))
                .flatMap(GitRemote.normalizedKey) ?? "path:" + (project.localPath ?? "")
        }
        return grouped
            .filter { $0.value.count > 1 && !$0.key.hasPrefix("path:") }
            .map { DuplicateGroup(upstream: $0.key, projects: $0.value.sorted { ($0.localPath ?? "") < ($1.localPath ?? "") }) }
            .sorted { $0.upstream < $1.upstream }
    }
}

// MARK: - Search

public struct SearchResults: Sendable {
    public var projects: [RepositoryWrapper] = []
    public var cards: [Card] = []
    /// Projects whose notes contain the query.
    public var notes: [RepositoryWrapper] = []
    /// Notes for all projects whose title or text contains the query.
    public var sharedNotes: [SharedNote] = []
    /// Tags whose name contains the query; their projects are part of `projects`.
    public var tags: [Tag] = []

    public var isEmpty: Bool { projects.isEmpty && cards.isEmpty && notes.isEmpty && sharedNotes.isEmpty && tags.isEmpty }

    public init() {}
}

extension CockpitStore {
    /// Search over project names, paths, GitHub names, tags, card titles/bodies and notes that ignores
    /// case, diacritics, spaces and punctuation (see `SearchKey`): "Git Cockpit" finds "Git-Cockpit".
    /// A query starting with `#` searches tags only: `#swift` finds the tags starting with "swift"
    /// and the projects and cards that carry them.
    public func search(_ query: String, limit: Int = 50) throws -> SearchResults {
        var trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tagsOnly = trimmed.hasPrefix("#")
        if tagsOnly { trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) }
        guard !trimmed.isEmpty else { return SearchResults() }

        // Normally both sides are folded with `search_key`. A query of punctuation only ("%") has no
        // key, so it is matched literally (LIKE wildcards escaped).
        let key = SearchKey.make(trimmed)
        let term = key.isEmpty
            ? trimmed
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            : key
        let pattern = "%" + term + "%"
        func matches(_ column: String) -> String {
            key.isEmpty ? "\(column) LIKE ?1 ESCAPE '\\'" : "search_key(\(column)) LIKE ?1"
        }

        var results = SearchResults()
        results.tags = try database.query("""
            SELECT * FROM tag WHERE \(matches("name")) ORDER BY name COLLATE NOCASE LIMIT ?2;
            """, [tagsOnly ? term + "%" : pattern, limit]).map(Self.tag)
        let tagIDs = results.tags.map(\.id)
        let tagged = tagIDs.isEmpty ? [] : try database.query("""
            SELECT DISTINCT w.* FROM repository_wrapper w
            JOIN project_tag rt ON rt.repository_id = w.id
            WHERE rt.tag_id IN (\(tagIDs.map(String.init).joined(separator: ",")))
            ORDER BY w.name COLLATE NOCASE LIMIT ?1;
            """, [limit]).map(Self.repository)
        if tagsOnly {
            results.projects = tagged
            results.cards = tagIDs.isEmpty ? [] : try database.query("""
                SELECT * FROM card WHERE id IN (
                    SELECT card_id FROM card_tag WHERE tag_id IN (\(tagIDs.map(String.init).joined(separator: ",")))
                ) ORDER BY updated_at DESC LIMIT ?1;
                """, [limit]).map(Self.card)
            return results
        }

        let named = try database.query("""
            SELECT * FROM repository_wrapper
            WHERE \(matches("name")) OR \(matches("local_path")) OR \(matches("github_full_name"))
            ORDER BY name COLLATE NOCASE LIMIT ?2;
            """, [pattern, limit]).map(Self.repository)
        let namedIDs = Set(named.map(\.id))
        results.projects = named + tagged.filter { !namedIDs.contains($0.id) }
        results.cards = try database.query("""
            SELECT * FROM card WHERE \(matches("title")) OR \(matches("body"))
            ORDER BY updated_at DESC LIMIT ?2;
            """, [pattern, limit]).map(Self.card)
        results.notes = try database.query("""
            SELECT * FROM repository_wrapper WHERE \(matches("notes"))
            ORDER BY name COLLATE NOCASE LIMIT ?2;
            """, [pattern, limit]).map(Self.repository)
        results.sharedNotes = try database.query("""
            SELECT * FROM shared_note WHERE \(matches("title")) OR \(matches("content"))
            ORDER BY title COLLATE NOCASE LIMIT ?2;
            """, [pattern, limit]).map(Self.sharedNote)
        return results
    }
}
