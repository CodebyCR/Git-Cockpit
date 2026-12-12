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
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CockpitError.invalidInput("'\(url.path)' is not a folder.")
        }

        let roots = RepositoryScanner.repositoryRoots(below: url)
        guard !roots.isEmpty else {
            throw CockpitError.invalidInput("No git repository found in '\(url.path)'.")
        }

        return try database.transaction {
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
        guard let resolved = realpath(expanded, nil) else { return URL(fileURLWithPath: expanded).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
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

    public var isEmpty: Bool { projects.isEmpty && cards.isEmpty && notes.isEmpty }

    public init() {}
}

extension CockpitStore {
    /// Case-insensitive search over project names, paths, GitHub names, card titles/bodies and notes.
    public func search(_ query: String, limit: Int = 50) throws -> SearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SearchResults() }
        let pattern = "%" + trimmed
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"

        var results = SearchResults()
        results.projects = try database.query("""
            SELECT * FROM repository_wrapper
            WHERE name LIKE ?1 ESCAPE '\\' OR local_path LIKE ?1 ESCAPE '\\' OR github_full_name LIKE ?1 ESCAPE '\\'
            ORDER BY name COLLATE NOCASE LIMIT ?2;
            """, [pattern, limit]).map(Self.repository)
        results.cards = try database.query("""
            SELECT * FROM card WHERE title LIKE ?1 ESCAPE '\\' OR body LIKE ?1 ESCAPE '\\'
            ORDER BY updated_at DESC LIMIT ?2;
            """, [pattern, limit]).map(Self.card)
        results.notes = try database.query("""
            SELECT * FROM repository_wrapper WHERE notes LIKE ?1 ESCAPE '\\'
            ORDER BY name COLLATE NOCASE LIMIT ?2;
            """, [pattern, limit]).map(Self.repository)
        return results
    }
}
