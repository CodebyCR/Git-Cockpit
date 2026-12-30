//
//  AppDataStore.swift
//  Git Cockpit
//
//  UI-facing state on top of the shared SQLite store (GitCockpitCore).
//  Search paths, tags, projects (RepositoryWrapper) and boards live in the database,
//  so the MCP server sees and edits the same data.
//

import AppKit
import Foundation
import GitCockpitCore
import Observation
import SwiftUI

@MainActor
@Observable
final class AppDataStore {
    private(set) var searchPaths: [SearchPathModel] = []
    private(set) var tags: [TagModel] = []
    private(set) var wrappers: [RepositoryWrapper] = []
    private(set) var repositories: [RepositoryModel] = []
    private(set) var isScanning = false
    var errorMessage: String?

    /// Incremented on every reload (also after edits made by the MCP server).
    private(set) var revision = 0

    /// Sidebar entry to show next, set from places outside the sidebar (e.g. a tag in the search results).
    var pendingSidebarSelection: SidebarSelection?
    /// Text to put into the sidebar search field, e.g. `#Swift` after clicking a tag chip.
    var pendingSearch: String?

    /// Searches for everything carrying `tag` (same as typing `#name`).
    func search(for tag: TagModel) {
        pendingSearch = "#" + tag.name
    }

    /// Project (RepositoryWrapper id) shown in the detail column instead of the library, and its tab.
    private(set) var openedProjectID: Int64?
    var projectTab: ProjectTab = .board

    /// Project-Info reports by local path, so switching tabs or projects doesn't rescan.
    private(set) var insights: [String: ProjectReport] = [:]
    private(set) var insightsInProgress: Set<String> = []

    /// Tags a project shows (its own and those of its cards), and only its own.
    private var repositoryTagIDs: [Int64: [Int64]] = [:]
    private var assignedTagIDs: [Int64: [Int64]] = [:]
    /// Lookups the library cards hit on every render, rebuilt in `reload()` instead of
    /// scanning arrays or querying SQLite per card.
    private var wrapperByPath: [String: RepositoryWrapper] = [:]
    private var tagByID: [Int64: TagModel] = [:]
    private var cardCountsByWrapper: [Int64: [CardStatus: Int]] = [:]
    /// The board's columns, left to right (shared by every project).
    private(set) var columns: [BoardColumn] = []
    private var agentEntryCountsByWrapper: [Int64: Int] = [:]
    /// Clones that scans skip.
    private(set) var ignoredPaths: [IgnoredPath] = []
    /// Notes that apply to all projects, by title.
    private(set) var sharedNotes: [SharedNote] = []

    @ObservationIgnored let store: CockpitStore
    @ObservationIgnored let issues: IssueSyncService
    @ObservationIgnored private var lastDataVersion: Int64 = 0
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// FSEvents via Swift-Hotfolder: database folder and all locations.
    @ObservationIgnored private let watcher = CockpitWatcher()
    @ObservationIgnored private var watchUpdate: Task<Void, Never>?
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var reloadGeneration = 0

    init(store: CockpitStore? = nil) {
        let resolved: CockpitStore
        var openError: String?
        if let store {
            resolved = store
        } else {
            do {
                resolved = try CockpitStore()
            } catch {
                openError = String(localized: "Database could not be opened: \(error.userMessage)")
                // An in-memory database cannot fail to open.
                // swiftlint:disable:next force_try
                resolved = try! CockpitStore.inMemory()
            }
        }

        self.store = resolved
        self.issues = IssueSyncService(store: resolved)
        self.errorMessage = openError

        reload()
        watchExternalChanges()
        startPeriodicAutoTagRefresh()
    }

    static var preview: AppDataStore {
        // swiftlint:disable:next force_try
        AppDataStore(store: try! CockpitStore.inMemory())
    }

    // MARK: Loading

    /// Reloads from the database. The SQLite reads run on the concurrent pool (`snapshot()`);
    /// only applying the result happens on the main actor. When several reloads overlap,
    /// the last one requested wins.
    func reload() {
        reloadGeneration += 1
        let generation = reloadGeneration
        Task { [store] in
            do {
                let snapshot = try await store.snapshot()
                guard generation == reloadGeneration else { return }
                apply(snapshot)
            } catch {
                errorMessage = error.userMessage
            }
        }
    }

    private func apply(_ snapshot: CockpitSnapshot) {
        let previousPaths = searchPaths.map(\.path)
        let wasLoaded = hasLoaded
        hasLoaded = true

        searchPaths = snapshot.searchPaths.map { SearchPathModel(path: $0.path) }
        tags = snapshot.tags
        tagByID = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        wrappers = snapshot.repositories
        wrapperByPath = Dictionary(
            wrappers.compactMap { wrapper in wrapper.localPath.map { ($0, wrapper) } },
            uniquingKeysWith: { first, _ in first }
        )
        repositoryTagIDs = snapshot.repositoryTagIDs
        assignedTagIDs = snapshot.assignedTagIDs
        cardCountsByWrapper = snapshot.cardCounts
        columns = snapshot.columns
        agentEntryCountsByWrapper = snapshot.agentEntryCounts
        sharedNotes = snapshot.sharedNotes
        let ignoredChanged = ignoredPaths != snapshot.ignoredPaths
        ignoredPaths = snapshot.ignoredPaths
        lastDataVersion = snapshot.dataVersion
        revision += 1

        // Locations added or removed elsewhere (CLI, MCP) need a rescan, and so do
        // repositories registered inside an existing location (`gitcockpit add <repo>`).
        let pathsChanged = previousPaths != searchPaths.map(\.path)
        if !wasLoaded || pathsChanged {
            updateWatchedFolders()
        }
        // The first snapshot brings the locations, so the first scan starts here.
        if !wasLoaded || pathsChanged || ignoredChanged || hasNewExternalRepositories() {
            Task { await refreshRepositories() }
        }
    }

    /// Local paths in the database that the last scan didn't find. Remembered, so a project
    /// the scanner skips on purpose doesn't trigger a rescan on every reload.
    private var unscannedPaths: Set<String> = []

    private func hasNewExternalRepositories() -> Bool {
        let scanned = Set(repositories.map(\.pathToRoot))
        let missing = Set(wrappers.compactMap(\.localPath).filter {
            !scanned.contains($0) && FileManager.default.fileExists(atPath: $0)
        })
        defer { unscannedPaths.formUnion(missing) }
        return !missing.subtracting(unscannedPaths).isEmpty
    }

    /// Reacts to file system events instead of polling: a database write from the CLI or MCP server
    /// (a changed `data_version` means another connection committed) and `.git` folders that appear or
    /// disappear in a location (clone or delete in Finder/Terminal).
    private func watchExternalChanges() {
        watchTask = Task { [weak self, watcher] in
            for await event in watcher.events {
                guard let self else { return }
                switch event {
                case .database:
                    if self.store.dataVersion() != self.lastDataVersion {
                        self.reload()
                    }
                case .repositories:
                    self.scheduleRescan()
                }
            }
        }
    }

    /// Points the watcher at the current locations. Updates run one after another, so a quick
    /// add/remove sequence can't interleave inside the watcher.
    private func updateWatchedFolders() {
        let path = store.database.path
        let database = path == ":memory:" ? nil : URL(fileURLWithPath: path)
        let locations = searchPaths.map(\.path)
        let previous = watchUpdate
        watchUpdate = Task { [weak self, watcher] in
            await previous?.value
            do {
                try await watcher.watch(database: database, locations: locations)
            } catch {
                self?.errorMessage = String(localized: "Watching folders failed: \(error.userMessage)")
            }
        }
    }

    /// A clone writes many files; wait until it settles, then scan once.
    private func scheduleRescan() {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.refreshRepositories()
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.userMessage
        }
        reload()
    }

    // MARK: Search paths

    func addSearchPath(_ path: String) {
        // reload() notices the new location and rescans.
        perform { try store.addSearchPath(path) }
    }

    func removeSearchPath(_ searchPath: SearchPathModel) {
        perform {
            if let match = try store.searchPaths().first(where: { $0.path == searchPath.path }) {
                try store.removeSearchPath(id: match.id)
            }
        }
    }

    // MARK: Local repositories

    /// Moves in progress. A scan in between would find a moved folder before its project has the new
    /// path, and every scan of a large location costs seconds.
    @ObservationIgnored private var pausedScans = 0

    /// Runs `moves` without scans in between, then reloads and scans once.
    private func withPausedScans<Result: Sendable>(_ moves: () async throws -> Result) async throws -> Result {
        pausedScans += 1
        // Drops the result of a scan that is already running.
        scanGeneration += 1
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await moves())
        } catch {
            result = .failure(error)
        }
        pausedScans -= 1
        reload()
        await refreshRepositories()
        return try result.get()
    }

    /// Moves the entries of `plan` at `paths` into their language folders, off the main actor.
    func applyLanguageSort(
        _ plan: [LanguageMove], root: String, only paths: Set<String>,
        onProgress: @escaping @MainActor (LanguageMove) -> Void
    ) async throws -> [LanguageMove] {
        let store = store
        return try await withPausedScans {
            try await Task.detached {
                try store.applyLanguageSort(plan, root: root, only: paths) { move in
                    Task { @MainActor in onProgress(move) }
                }
            }.value
        }
    }

    func refreshRepositories() async {
        guard pausedScans == 0 else { return }
        let paths = searchPaths
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true

        let scanned = await GitRepoHandler.getGitRepositories(from: paths, skipping: Set(ignoredPaths.map(\.path)))

        // A newer scan (e.g. after adding another path) supersedes this one.
        guard generation == scanGeneration else { return }
        // A rescan that finds the same clones leaves the library alone instead of redrawing every card.
        if repositories != scanned { repositories = scanned }
        // Ignored clones count as known, or every change of them would look like a new one.
        await watcher.setRepositories(scanned.map(\.pathToRoot) + ignoredPaths.map(\.path))
        isScanning = false

        // Every local clone becomes (or stays) a project; empty projects of clones that are gone or
        // now filtered out (e.g. dependency checkouts) are dropped. One transaction, off the main actor.
        let records = repositories.map {
            LocalRepositoryRecord(name: $0.getName(), localPath: $0.pathToRoot, githubFullName: $0.gitHubFullName)
        }
        do {
            try await store.syncLocalRepositories(records)
            try await store.refreshAutoTags()
        } catch {
            errorMessage = error.userMessage
        }
        reload()
    }

    // MARK: Automatic tags (helpers in the extension at the end of the file)

    /// Commits don't produce file events in the locations, and "today" changes at midnight:
    /// the automatic tags are refreshed every 15 minutes.
    @ObservationIgnored private var autoTagTask: Task<Void, Never>?

    // MARK: Maintenance sheets

    /// Shows the "Clean Up Merged Branches" sheet.
    var branchCleanup: BranchCleanupRequest?
    /// Shows the "Sort by Language" sheet.
    var languageSort: LanguageSortRequest?
    /// Shows the "Remove Project" sheet.
    var projectRemoval: RemoveProjectRequest?
    /// Shows the DerivedData sheet.
    var showsDerivedData = false

    /// Repository paths currently being moved (a move across volumes copies and can take a while).
    private(set) var movingPaths: Set<String> = []

    /// Moves the clone into `folder`; its project (board, notes, tags) follows it.
    /// The file operation runs off the main actor.
    func moveRepository(_ repository: RepositoryModel, into folder: String) async {
        let path = repository.pathToRoot
        guard !movingPaths.contains(path) else { return }
        movingPaths.insert(path)
        defer { movingPaths.remove(path) }

        let store = store
        do {
            let result = try await withPausedScans {
                try await Task.detached {
                    try store.moveLocalRepository(at: path, into: folder)
                }.value
            }
            insights[result.newPath] = insights.removeValue(forKey: path)
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "Moving \(repository.displayName) failed: \(error.userMessage)")
        }
    }

    /// Asks for a destination folder and moves the repository there.
    func chooseDestinationAndMove(_ repository: RepositoryModel) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Move \(repository.displayName)")
        panel.message = String(localized: "Choose the folder to move the repository into.")
        panel.prompt = String(localized: "Move Here")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: repository.pathToRoot).deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url?.path else { return }
        Task { await moveRepository(repository, into: folder) }
    }

    func repositories(inSearchPath path: String) -> [RepositoryModel] {
        let prefix = path.hasSuffix("/") ? path : path + "/"
        return repositories.filter { $0.pathToRoot == path || $0.pathToRoot.hasPrefix(prefix) }
    }

    func repositories(withTag tag: TagModel) -> [RepositoryModel] {
        repositories.filter { tags(for: $0).contains { $0.id == tag.id } }
    }

    func usageCount(of tag: TagModel) -> Int {
        repositoryTagIDs.values.reduce(0) { $0 + ($1.contains(tag.id) ? 1 : 0) }
    }

    func cardCounts(for repository: RepositoryModel) -> [CardStatus: Int] {
        guard let wrapper = wrapper(for: repository) else { return [:] }
        return cardCountsByWrapper[wrapper.id] ?? [:]
    }

    /// Projects, cards and notes matching `query` (see `CockpitStore.search`).
    func search(_ query: String) -> SearchResults {
        (try? store.search(query)) ?? SearchResults()
    }

    /// Cards in every column but Done.
    func openCardCount(for repository: RepositoryModel) -> Int {
        cardCounts(for: repository).filter { $0.key != .done }.values.reduce(0, +)
    }

    /// Local clone matching a GitHub `owner/repo` full name, if any.
    func localRepository(forGitHubFullName fullName: String) -> RepositoryModel? {
        let key = fullName.lowercased()
        return repositories.first { $0.gitHubFullName == key }
    }

    // MARK: Projects (RepositoryWrapper)

    /// Makes sure every GitHub repository has a project, so boards and MCP can reach it.
    func registerGitHubRepositories(_ gitHubRepositories: [GitHubRepository]) {
        perform {
            for repository in gitHubRepositories {
                try store.upsertRepository(name: repository.name, localPath: nil, githubFullName: repository.fullName)
            }
        }
    }

    func wrapper(id: Int64) -> RepositoryWrapper? {
        wrappers.first { $0.id == id }
    }

    func wrapper(for repository: RepositoryModel) -> RepositoryWrapper? {
        wrapperByPath[repository.pathToRoot]
    }

    /// Project for a GitHub repository, preferring one with a local clone.
    func wrapper(forGitHubFullName fullName: String) -> RepositoryWrapper? {
        let matches = wrappers.filter { $0.githubFullName?.caseInsensitiveCompare(fullName) == .orderedSame }
        return matches.first { $0.localPath != nil } ?? matches.first
    }

    func ensureWrapper(for repository: RepositoryModel) -> RepositoryWrapper? {
        if let existing = wrapper(for: repository) { return existing }
        var created: RepositoryWrapper?
        perform {
            created = try store.upsertRepository(
                name: repository.getName(), localPath: repository.pathToRoot, githubFullName: repository.gitHubFullName
            )
        }
        return created
    }

    func ensureWrapper(for repository: GitHubRepository) -> RepositoryWrapper? {
        if let existing = wrapper(forGitHubFullName: repository.fullName) { return existing }
        var created: RepositoryWrapper?
        perform {
            created = try store.upsertRepository(name: repository.name, localPath: nil, githubFullName: repository.fullName)
        }
        return created
    }

    // MARK: Tags

    /// - Returns: `false` if the name is empty or already taken.
    @discardableResult
    func createTag(name: String, color: Color) -> Bool {
        let components = ColorComponents.fromColor(color)
        do {
            try store.createTag(name: name, red: components.red, green: components.green, blue: components.blue)
            reload()
            return true
        } catch {
            return false
        }
    }

    /// Creates a tag and returns it, or `nil` if the name is empty or taken.
    @discardableResult
    func createTag(name: String, components: ColorComponents) -> TagModel? {
        do {
            let tag = try store.createTag(
                name: name, red: components.red, green: components.green, blue: components.blue
            )
            reload()
            return tag
        } catch {
            return nil
        }
    }

    /// Renames and/or recolors a tag. - Returns: `false` if the new name is empty or taken.
    @discardableResult
    func updateTag(_ tag: TagModel, name: String, components: ColorComponents) -> Bool {
        do {
            try store.updateTag(
                id: tag.id, name: name, red: components.red, green: components.green, blue: components.blue
            )
            reload()
            return true
        } catch {
            return false
        }
    }

    /// Adds `tag` to the local repository at `path` (drag and drop onto a sidebar tag).
    @discardableResult
    func addTag(_ tag: TagModel, toRepositoryAt path: String) -> Bool {
        guard !tag.isAutomatic else { return false }
        guard let repository = repositories.first(where: { $0.pathToRoot == path }) else { return false }
        let current = assignedTags(for: repository)
        guard !current.contains(where: { $0.id == tag.id }) else { return true }
        setTags(current + [tag], for: repository)
        return true
    }

    func deleteTag(_ tag: TagModel) {
        // Built-in tags (favorites) are refused by the store; the UI doesn't offer it either.
        guard !tag.isSystemTag else { return }
        perform { try store.deleteTag(id: tag.id) }
    }

    // MARK: Favorites

    /// The built-in favorites tag (every database has one).
    var favoriteTag: TagModel? {
        tags.first(where: \.isFavorite)
    }

    func isFavorite(_ repository: RepositoryModel) -> Bool {
        tags(for: repository).contains(where: \.isFavorite)
    }

    func toggleFavorite(_ repository: RepositoryModel) {
        guard let wrapper = ensureWrapper(for: repository) else { return }
        let favorite = !isFavorite(repository)
        perform { try store.setFavorite(favorite, forRepository: wrapper.id) }
    }

    /// Number of agent entries (handoffs, plans, …) of a project.
    func agentEntryCount(forWrapper id: Int64) -> Int {
        agentEntryCountsByWrapper[id] ?? 0
    }

    /// Everything the project shows, including the tags of its cards.
    func tags(for repository: RepositoryModel) -> [TagModel] {
        guard let wrapper = wrapper(for: repository) else { return [] }
        let ids = repositoryTagIDs[wrapper.id] ?? []
        return ids.compactMap { tagByID[$0] }
    }

    /// Only the tags assigned to the project itself: those can be changed there.
    func assignedTags(for repository: RepositoryModel) -> [TagModel] {
        guard let wrapper = wrapper(for: repository) else { return [] }
        return (assignedTagIDs[wrapper.id] ?? []).compactMap { tagByID[$0] }
    }

    /// Tags per card of a project, by name.
    func cardTags(repositoryID: Int64) -> [Int64: [TagModel]] {
        let ids = (try? store.cardTagIDs(repositoryID: repositoryID)) ?? [:]
        return ids.mapValues { $0.compactMap { tagByID[$0] }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    }

    func setTags(_ newTags: [TagModel], for repository: RepositoryModel) {
        guard let wrapper = ensureWrapper(for: repository) else { return }
        perform { try store.setTags(newTags.map(\.id), forRepository: wrapper.id) }
    }

    func tagsBinding(for repository: RepositoryModel) -> Binding<[TagModel]> {
        Binding(
            get: { self.assignedTags(for: repository) },
            set: { self.setTags($0, for: repository) }
        )
    }
}

// MARK: - Project detail

enum ProjectTab: String, CaseIterable, Identifiable {
    case board, notes, references, insights, graph
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .board: "Board"
        case .notes: "Notes"
        case .references: "References"
        case .insights: "Insights"
        case .graph: "Graph"
        }
    }

    var systemImage: String {
        switch self {
        case .board: "rectangle.split.3x1"
        case .notes: "note.text"
        case .references: "link"
        case .insights: "chart.bar.xaxis"
        case .graph: "point.3.connected.trianglepath.dotted"
        }
    }
}

extension AppDataStore {
    /// Shows the project in the main window (detail column), optionally on a specific tab.
    func openProject(_ id: Int64, tab: ProjectTab? = nil) {
        if let tab { projectTab = tab }
        // Insights need a local clone; projects that only exist on GitHub fall back to the board.
        if projectTab == .insights, wrapper(id: id)?.localPath == nil { projectTab = .board }
        openedProjectID = id
    }

    func openProject(for repository: RepositoryModel, tab: ProjectTab? = nil) {
        guard let wrapper = ensureWrapper(for: repository) else { return }
        openProject(wrapper.id, tab: tab)
    }

    func closeProject() {
        openedProjectID = nil
    }

    /// Scans `path` with Project-Info unless a report is cached (or `force` is set).
    func loadInsights(for path: String, force: Bool = false) async {
        guard force || insights[path] == nil, !insightsInProgress.contains(path) else { return }
        insightsInProgress.insert(path)
        defer { insightsInProgress.remove(path) }
        do {
            insights[path] = try await ProjectInsights.report(at: path)
        } catch {
            errorMessage = error.userMessage
        }
    }
}

// MARK: - Automatic tags and moving

extension AppDataStore {
    /// Refreshes the automatic tags every 15 minutes (see `autoTagTask`).
    func startPeriodicAutoTagRefresh() {
        autoTagTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                await self?.refreshAutoTags()
            }
        }
    }

    /// Built-in tags assigned from the commit activity (Latest, Today's/Week's Favorite, Stale).
    var autoTags: [TagModel] {
        AutoTag.allCases.compactMap { key in tags.first { $0.autoTag == key } }
    }

    /// Tags a person can assign: everything except the automatic ones.
    var assignableTags: [TagModel] {
        tags.filter { !$0.isAutomatic }
    }

    /// Recomputes the automatic tags; called after every scan and by the periodic refresh.
    func refreshAutoTags() async {
        do {
            if try await store.refreshAutoTags() { reload() }
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// Folders the "Move To" menu offers: the locations, except the folder the repository is in
    /// and locations inside the repository itself.
    func moveDestinations(for repository: RepositoryModel) -> [String] {
        let path = repository.pathToRoot
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        return searchPaths.map(\.path).filter { $0 != parent && $0 != path && !$0.hasPrefix(path + "/") }
    }

    /// Default root for sorting one repository into a language folder: the location that contains
    /// it (".../Code" → ".../Code/Swift"), else the folder above its parent.
    func languageSortRoot(for repository: RepositoryModel) -> String {
        let path = repository.pathToRoot
        let containing = searchPaths.map(\.path).filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        return containing ?? URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent().path
    }
}

extension AppDataStore {
    /// The column cards with `status` are in; nil only for a status no column has (never by the schema).
    func column(_ status: CardStatus) -> BoardColumn? {
        columns.first { $0.key == status }
    }
}

// MARK: - Shared notes

extension AppDataStore {
    func addSharedNote(title: String) -> SharedNote? {
        do {
            let note = try store.addSharedNote(title: title)
            // Shown at once, so it can be selected before the reload is through.
            sharedNotes.append(note)
            reload()
            return note
        } catch {
            errorMessage = error.userMessage
            return nil
        }
    }

    /// - Returns: Whether the note was saved.
    func updateSharedNote(_ note: SharedNote, title: String, content: String) -> Bool {
        do {
            try store.updateSharedNote(id: note.id, title: title, content: content)
            reload()
            return true
        } catch {
            errorMessage = error.userMessage
            return false
        }
    }

    func deleteSharedNote(_ note: SharedNote) {
        do {
            try store.deleteSharedNote(id: note.id)
            sharedNotes.removeAll { $0.id == note.id }
        } catch {
            errorMessage = error.userMessage
        }
        reload()
    }
}

// MARK: - Removing projects, moving locations

extension AppDataStore {
    /// Removes the project whatever it contains; the caller has asked before.
    func removeProject(_ id: Int64, files: ProjectFiles) async throws {
        let store = store
        let path = wrapper(id: id)?.localPath
        try await withPausedScans {
            _ = try await Task.detached { try store.removeProject(id: id, files: files, force: true) }.value
            // The scan that follows skips the clone already.
            ignoredPaths = try store.ignoredPaths()
        }
        if openedProjectID == id { closeProject() }
        if let path { insights[path] = nil }
    }

    func unignore(_ ignored: IgnoredPath) {
        // reload() notices the shorter list and rescans.
        perform { try store.unignorePath(ignored.path) }
    }

    /// Projects whose folder no longer exists.
    func missingProjects() -> [RepositoryWrapper] {
        wrappers.filter(\.isMissing).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Asks for a folder and moves the location with everything in it there.
    func chooseDestinationAndMove(_ searchPath: SearchPathModel) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Move \(searchPath.displayName)")
        panel.message = String(localized: "Choose the folder to move the location into. All repositories in it move along.")
        panel.prompt = String(localized: "Move Here")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: searchPath.path).deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url?.path else { return }
        let store = store
        Task {
            do {
                _ = try await withPausedScans {
                    let result = try await Task.detached {
                        try store.moveLocation(id: try store.findLocation(searchPath.path).id, into: folder)
                    }.value
                    // The scan that follows looks at the new place.
                    searchPaths = try store.searchPaths().map { SearchPathModel(path: $0.path) }
                    updateWatchedFolders()
                    return result
                }
                errorMessage = nil
            } catch {
                errorMessage = String(localized: "Moving \(searchPath.displayName) failed: \(error.userMessage)")
            }
        }
    }
}
