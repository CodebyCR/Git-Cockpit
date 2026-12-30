//
//  main.swift
//  gitcockpit
//
//  Command line interface for Git Cockpit. Uses the same database as the app,
//  so everything done here shows up in the app right away.
//

import Foundation
import GitCockpitCore
import GitCockpitMCP

// MARK: - Output helpers

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("gitcockpit: \(message)\n".utf8))
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) throws {
    print(String(decoding: try CockpitJSON.makeEncoder().encode(value), as: UTF8.self))
}

func tildePath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

func relative(_ date: Date?) -> String {
    guard let date else { return "–" }
    // The formatter says "in 0 seconds" for timestamps written a moment ago.
    if abs(date.timeIntervalSinceNow) < 60 { return "just now" }
    return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: .now)
}

let usage = """
gitcockpit \(MCPServer.serverVersion) — Git Cockpit on the command line

USAGE
  gitcockpit [--db <path>] <command> [options]

COMMANDS
  list [<filter>] [--json]            List projects with open cards
  add <path>...                       Add a repository or a folder with repositories
  clone <url|owner/repo> [--into <folder>]
                                      git clone, then add the new repository
  move <path|project> <folder> [--name <new>]
                                      Move (and/or rename) a repository; board, notes and tags follow
  prune-branches [<project>] [--fetch] [--remote] [--delete] [--json]
                                      Local branches already in main (also squash merges); --remote
                                      adds merged branches on origin, --delete removes them.
                                      Without a project: every repository
  sort-by-language <root> [--from <folder>] [--apply] [--json]
                                      Sort the repositories inside --from (default: <root>) into
                                      <root>/<Language>/ by main language; --apply moves them
  auto-tags                           Update the automatic tags (Latest, Today's/Week's Favorite, Stale)
  duplicates [<project>] [--json] [--no-git]
                                      Repositories cloned more than once, the state of each clone,
                                      which one to keep and which can be removed safely
  agents <project> [--json]           The agents column: handoffs, plans, status, reports
  agents show <id>                    One agent entry with its content
  remove <project> --keep-files|--trash [--force]
                                      Remove a project; a kept folder is ignored by scans from now on
  ignored [--remove <path>] [--json]  Clones that scans skip; --remove: stop ignoring one
  locations [--json]                  The folders that are scanned for repositories
  locations add <path> | remove <id|path> | move <id|path> <folder> [--name <new>]
  derived-data [--build-folders] [--json]
                                      DerivedData folders in the locations and in Xcode's folder, with size
  derived-data --delete <path>...     Move the given folders to the Trash (--permanently: delete, --force: even if in use)
  references <project> [--json]       External pages: forum posts, issues elsewhere, documentation
  notes [--json]                      The notes shared by all projects
  notes show <id>                     One shared note with its content
  favorite <project> [--off]          Add a project to the favorites (or remove it)
  search <query> [--json]             Search projects, tags, cards and notes (#tag: tags only)
  graph [<project>] [--depth <n>] [--all] [--json]
                                      Open work as a graph: projects, open cards, tags; mentions,
                                      package dependencies and card links. With a project: its
                                      neighborhood (default depth 2). --all adds idle projects
                                      and the automatic tags
  stats [<path|project>] [--json] [--history]
                                      Languages, lines of code and TODOs (via Project-Info)
  mcp                                 Run the MCP server on stdio (same as gitcockpit-mcp)
  help                                Show this help

OPTIONS
  --db <path>   SQLite database (default: \(tildePath(CockpitStore.defaultDatabaseURL.path)), or $GITCOCKPIT_DB)
"""

// MARK: - Argument parsing

var arguments = Array(CommandLine.arguments.dropFirst())
var databaseURL = CockpitStore.defaultDatabaseURL

if let index = arguments.firstIndex(of: "--db") {
    guard index + 1 < arguments.count else { fail("--db needs a path", code: 64) }
    databaseURL = URL(fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath)
    arguments.removeSubrange(index...index + 1)
}

/// Removes a flag and reports whether it was present.
@MainActor func takeFlag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

/// Removes `--name <value>` and returns the value.
@MainActor func takeOption(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard index + 1 < arguments.count else { fail("\(name) needs a value", code: 64) }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}

guard !arguments.isEmpty else {
    print(usage)
    exit(0)
}
let command = arguments.removeFirst()

if ["help", "--help", "-h"].contains(command) {
    print(usage)
    exit(0)
}
if ["--version", "version"].contains(command) {
    print(MCPServer.serverVersion)
    exit(0)
}

let store: CockpitStore
do {
    store = try CockpitStore(url: databaseURL)
} catch {
    fail("Cannot open database \(databaseURL.path): \(error.localizedDescription)")
}

// MARK: - Commands

@MainActor func add(_ paths: [String]) throws {
    guard !paths.isEmpty else { fail("add needs at least one path", code: 64) }
    for path in paths {
        let result = try store.addLocalRepositories(at: path)
        if let location = result.addedSearchPath {
            print("Added location \(tildePath(location))")
        }
        for project in result.repositories {
            let remote = project.githubFullName.map { "  (\($0))" } ?? ""
            print("  ✓ \(project.name)\(remote)  \(tildePath(project.localPath ?? ""))")
        }
    }
}

@MainActor func move(_ reference: String, into folder: String, name: String?) throws {
    let expanded = (reference as NSString).expandingTildeInPath
    let path = FileManager.default.fileExists(atPath: expanded)
        ? expanded
        : try store.findRepository(reference).localPath
    guard let path else { fail("'\(reference)' has no local clone") }

    let result = try store.moveLocalRepository(at: path, into: folder, name: name)
    print("Moved \(tildePath(result.oldPath)) → \(tildePath(result.newPath))")
    if let location = result.addedSearchPath {
        print("Added location \(tildePath(location))")
    }
}

@MainActor func pruneBranches(project: String?, fetch: Bool, remote: Bool, delete: Bool, json: Bool) async throws {
    var reports = try await store.mergedBranchReports(project: project, fetch: fetch, includeRemote: remote)
    if delete { reports = reports.map { MergedBranches.delete($0) } }
    if json { return try printJSON(reports) }
    guard !reports.isEmpty else { return print("No local repository has merged branches.") }

    for report in reports {
        print("\(report.projectName)  \(tildePath(report.path))" + (report.base.map { "  (base \($0))" } ?? ""))
        for name in report.deleted { print("  ✗ \(name)  deleted") }
        for branch in report.branches {
            let how = branch.reason == .squashMerged ? "squash-merged" : "merged"
            let gone = branch.upstreamGone ? ", remote branch gone" : ""
            let remote = branch.isLocal ? branch.remoteRef.map { ", also \($0)" } ?? "" : ", remote only"
            print("  • \(branch.name)  \(how)\(gone)\(remote), \(relative(branch.lastCommitDate))")
        }
        for error in report.errors { print("  ! \(error)") }
        if report.branches.isEmpty, report.deleted.isEmpty, report.errors.isEmpty { print("  nothing to clean up") }
    }
    if !delete, reports.contains(where: { !$0.branches.isEmpty }) {
        print("\nRun again with --delete to remove the listed branches.")
    }
}

@MainActor func graph(project: String?, depth: Int, all: Bool, json: Bool) throws {
    // A project's neighborhood includes it even if it is idle.
    let options = ProjectGraphOptions(includeAutomaticTags: all, includeIdleRepositories: all || project != nil)
    var graph = try store.projectGraph(options: options)
    if let project {
        graph = graph.neighborhood(of: ProjectGraph.repositoryNodeID(try store.findRepository(project).id), depth: depth)
    }
    if json { return try printJSON(graph) }

    let nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
    func label(_ id: String) -> String {
        guard let node = nodes[id] else { return id }
        switch node.kind {
        case .repository: return node.title
        case .card: return "#\(node.cardID ?? 0) \(node.title)"
        case .tag: return "#" + node.title
        case .reference: return node.title + (node.url.map { " <\($0.absoluteString)>" } ?? "")
        }
    }
    let counts = Dictionary(grouping: graph.nodes, by: \.kind).mapValues(\.count)
    print("\(counts[.repository] ?? 0) project(s), \(counts[.card] ?? 0) open card(s), \(counts[.tag] ?? 0) tag(s)")

    for project in graph.nodes where project.kind == .repository {
        print("\n\(project.title)" + (project.githubFullName.map { "  (\($0))" } ?? ""))
        let tags = graph.edges.filter { $0.kind == .tagged && $0.source == project.id }.map { label($0.target) }
        if !tags.isEmpty { print("  tags: " + tags.joined(separator: " ")) }
        let cards = graph.edges.filter { $0.kind == .belongsTo && $0.target == project.id }.map(\.source)
        for source in [project.id] + cards {
            let prefix = source == project.id ? "  " : "    "
            if source != project.id { print("  • \(label(source))  [\(nodes[source]?.status?.rawValue ?? "")]") }
            for edge in graph.edges where edge.source == source && edge.kind != .belongsTo && edge.kind != .tagged {
                let how = switch edge.kind {
                case .mentions: "mentions"
                case .dependsOn: "depends on"
                case .references: "refers to"
                case .linked: edge.linkKind?.title ?? "linked"
                case .belongsTo, .tagged: ""
                }
                let evidence = edge.evidence.map { "  (\($0))" } ?? edge.linkID.map { "  (link \($0))" } ?? ""
                print("\(prefix)→ \(how) \(label(edge.target))\(evidence)")
            }
        }
    }
}

@MainActor func sortByLanguage(root: String, from: String?, apply: Bool, json: Bool) async throws {
    let root = (root as NSString).expandingTildeInPath
    let source = from.map { ($0 as NSString).expandingTildeInPath } ?? root
    var plan = try await store.languageSortPlan(paths: try store.localRepositoryPaths(inside: source), into: root)
    if apply { plan = try store.applyLanguageSort(plan, root: root) }
    if json { return try printJSON(plan) }
    guard !plan.isEmpty else { return print("No repositories in \(tildePath(source)).") }

    for entry in plan {
        let language = entry.language ?? "?"
        let line: String = switch entry.status {
        case .move: "→ \(tildePath(entry.destinationFolder ?? ""))/"
        case .moved: "moved to \(tildePath(entry.newPath ?? ""))"
        case .alreadySorted: "already sorted"
        case .unknownLanguage: "no programming language found, stays"
        case .conflict: "\(tildePath(entry.destinationFolder ?? ""))/ already has a folder with this name, stays"
        case .failed: "failed: \(entry.error ?? "")"
        }
        print("  \(entry.projectName)  [\(language)]  \(line)")
    }
    if !apply, plan.contains(where: { $0.status == .move }) {
        print("\nRun again with --apply to move the repositories marked with →.")
    }
}

@MainActor func autoTags() async throws {
    let changed = try await store.refreshAutoTags()
    let tags = try store.tags().filter(\.isAutomatic)
    let assigned = try store.repositoryTagIDs()
    let names = Dictionary(uniqueKeysWithValues: try store.repositories().map { ($0.id, $0.name) })
    for tag in tags {
        let projects = assigned.filter { $0.value.contains(tag.id) }.keys.compactMap { names[$0] }.sorted()
        print("\(tag.name) (\(projects.count)): \(projects.joined(separator: ", "))")
    }
    if !changed { print("(unchanged)") }
}

@MainActor func clone(_ reference: String, into folder: String) throws {
    let url = GitRemote.cloneURL(for: reference)
    let folderURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL
    var name = URL(string: url)?.lastPathComponent ?? (url as NSString).lastPathComponent
    if name.hasSuffix(".git") { name.removeLast(4) }
    let destination = folderURL.appending(path: name).path

    if FileManager.default.fileExists(atPath: destination) {
        fail("\(tildePath(destination)) already exists")
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["clone", url, destination]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fail("git clone failed", code: process.terminationStatus) }

    try add([destination])
    let duplicates = try store.duplicateGroups().filter { group in
        group.projects.contains { $0.localPath == destination }
    }
    for group in duplicates {
        let others = group.projects.compactMap(\.localPath).filter { $0 != destination }
        print("Note: \(group.upstream) is also cloned at \(others.map(tildePath).joined(separator: ", "))")
    }
}

@MainActor func list(filter: String?, json: Bool) throws {
    let counts = try store.cardCounts()
    let projects = try store.repositories().filter { project in
        guard let filter = filter?.lowercased() else { return true }
        return [project.name, project.localPath, project.githubFullName]
            .compactMap { $0?.lowercased() }
            .contains { $0.contains(filter) }
    }
    if json {
        struct Row: Encodable {
            let id: Int64, name: String, localPath: String?, githubFullName: String?, openCards: Int
        }
        try printJSON(projects.map { project in
            Row(
                id: project.id, name: project.name, localPath: project.localPath,
                githubFullName: project.githubFullName,
                openCards: (counts[project.id] ?? [:]).filter { $0.key != .done }.values.reduce(0, +)
            )
        })
        return
    }
    for project in projects {
        let open = (counts[project.id] ?? [:]).filter { $0.key != .done }.values.reduce(0, +)
        let cards = open > 0 ? "  [\(open) open]" : ""
        let location = project.localPath.map(tildePath) ?? project.githubFullName.map { "github.com/\($0)" } ?? ""
        print("\(String(project.id).padding(toLength: 5, withPad: " ", startingAt: 0)) \(project.name)\(cards)  \(location)")
    }
}

@MainActor func duplicates(project: String?, json: Bool, readGit: Bool) throws {
    let projectID = try project.map { try store.findRepository($0).id }
    let reports = try DuplicateReport.make(store: store, includeGitState: readGit, projectID: projectID)
    if json {
        try printJSON(reports)
        return
    }
    guard !reports.isEmpty else {
        print("No repository is cloned more than once.")
        return
    }
    for report in reports {
        let marker = report.diverged == true ? "  ⚠︎ clones differ" : (report.diverged == false ? "  ✓ same commit" : "")
        print("\(report.upstream)  (\(report.clones.count) clones)\(marker)")
        for clone in report.clones {
            let verdict = clone.projectID == report.recommendedKeep ? "  ★ keep"
                : (clone.safeToRemove == true ? "  ✓ safe to remove" : "")
            print("  \(tildePath(clone.localPath))\(verdict)")
            if clone.projectID != report.recommendedKeep, clone.safeToRemove == false {
                print("    ✗ " + clone.blockers.joined(separator: ", "))
            }
            guard let git = clone.git else { continue }
            var parts = ["\(git.branch ?? "detached") @ \(git.head ?? "?")", "last commit \(relative(git.lastCommitDate))"]
            if let ahead = git.ahead, let behind = git.behind, ahead + behind > 0 {
                parts.append("↑\(ahead) ↓\(behind) vs \(git.upstream ?? "upstream")")
            }
            if git.uncommittedChanges > 0 { parts.append("\(git.uncommittedChanges) uncommitted") }
            print("    " + parts.joined(separator: " · "))
        }
        print("  → \(report.advice)")
    }
}

// MARK: - Agents column and favorites

@MainActor func agents(_ reference: String, json: Bool) throws {
    let project = try store.findRepository(reference)
    let entries = try store.agentEntries(repositoryID: project.id)
    if json {
        try printJSON(entries)
        return
    }
    guard !entries.isEmpty else {
        print("\(project.name): no agent entries yet.")
        return
    }
    print("\(project.name) — agents column")
    for entry in entries {
        let card = entry.cardID.map { " · card #\($0)" } ?? ""
        let agent = entry.agent.map { " · \($0)" } ?? ""
        print("  #\(entry.id) [\(entry.kind.title)] \(entry.title)  (\(relative(entry.updatedAt))\(agent)\(card))")
    }
}

@MainActor func showAgentEntry(_ id: String) throws {
    guard let id = Int64(id) else { fail("agents show needs an entry id", code: 64) }
    let entry = try store.agentEntry(id: id)
    print("# \(entry.title)")
    var meta = ["\(entry.kind.title)", "updated \(relative(entry.updatedAt))"]
    if let agent = entry.agent { meta.append(agent) }
    if let card = entry.cardID { meta.append("card #\(card)") }
    if let session = entry.session { meta.append(session) }
    print(meta.joined(separator: " · ") + "\n")
    print(entry.content)
}

@MainActor func favorite(_ reference: String, on: Bool) throws {
    let project = try store.findRepository(reference)
    try store.setFavorite(on, forRepository: project.id)
    let tag = try store.favoriteTag()
    print(on ? "★ \(project.name) → \(tag.name)" : "\(project.name) removed from \(tag.name)")
}

@MainActor func search(_ query: String, json: Bool) throws {
    let results = try store.search(query)
    if json {
        struct Output: Encodable {
            let projects: [RepositoryWrapper]
            let cards: [Card]
            let notes: [RepositoryWrapper]
            let tags: [String]
        }
        try printJSON(Output(
            projects: results.projects, cards: results.cards, notes: results.notes, tags: results.tags.map(\.name)
        ))
        return
    }
    guard !results.isEmpty else {
        print("Nothing found for “\(query)”.")
        return
    }
    let names = Dictionary(uniqueKeysWithValues: try store.repositories().map { ($0.id, $0.name) })
    if !results.tags.isEmpty {
        print("Tags  " + results.tags.map { "#\($0.name)" }.joined(separator: "  "))
    }
    if !results.projects.isEmpty {
        print("Projects")
        results.projects.forEach { print("  \($0.name)  \(tildePath($0.localPath ?? $0.githubFullName ?? ""))") }
    }
    if !results.cards.isEmpty {
        print("Cards")
        let columnTitles = Dictionary(uniqueKeysWithValues: try store.columns().map { ($0.key, $0.title) })
        results.cards.forEach { card in
            let column = columnTitles[card.status] ?? card.status.rawValue
            print("  #\(card.id) [\(column)] \(card.title)  — \(names[card.repositoryID] ?? "?")")
        }
    }
    if !results.sharedNotes.isEmpty {
        print("Shared notes")
        results.sharedNotes.forEach { print("  #\($0.id) \($0.title)") }
    }
    if !results.notes.isEmpty {
        print("Notes")
        results.notes.forEach { print("  \($0.name)") }
    }
}

// MARK: - Removing projects, locations

@MainActor func remove(_ reference: String, files: ProjectFiles, force: Bool) throws {
    let result = try store.removeProject(id: try store.findRepository(reference).id, files: files, force: force)
    print("Removed \(result.name)")
    if let path = result.ignoredPath { print("Ignoring \(tildePath(path)) from now on") }
    if let path = result.trashPath { print("The clone is in the Trash: \(tildePath(path))") }
}

@MainActor func ignored(json: Bool) throws {
    let paths = try store.ignoredPaths()
    if json { return try printJSON(paths) }
    guard !paths.isEmpty else { return print("No ignored repositories.") }
    paths.forEach { print("  \(tildePath($0.path))") }
}

@MainActor func locations(json: Bool) throws {
    let locations = try store.locations()
    if json { return try printJSON(locations) }
    guard !locations.isEmpty else { return print("No locations.") }
    for location in locations {
        print("  #\(location.id)  \(tildePath(location.path))  \(location.projectCount) project(s)\(location.exists ? "" : "  folder missing")")
    }
}

@MainActor func changeLocations(_ action: String, _ arguments: [String], name: String?) throws {
    switch (action, arguments.count) {
    case ("add", 1):
        let location = try store.addLocation(at: arguments[0])
        print("Added location \(tildePath(location.path)) with \(location.projectCount) project(s)")
    case ("remove", 1):
        let location = try store.findLocation(arguments[0])
        try store.removeSearchPath(id: location.id)
        print("Removed location \(tildePath(location.path)); its files are untouched")
    case ("move", 2):
        let result = try store.moveLocation(id: try store.findLocation(arguments[0]).id, into: arguments[1], name: name)
        print("Moved \(tildePath(result.oldPath)) → \(tildePath(result.newPath)) with \(result.movedProjects) project(s)")
    default:
        fail("usage: locations [add <path> | remove <id|path> | move <id|path> <folder> [--name <new>]]", code: 64)
    }
}

// MARK: - DerivedData

@MainActor func derivedData(buildFolders: Bool, json: Bool) async throws {
    let folders = try await store.derivedDataFolders(
        xcodeFolder: CockpitStore.xcodeDerivedDataFolder, includeBuildFolders: buildFolders
    )
    if json { return try printJSON(folders) }
    guard !folders.isEmpty else { return print("No DerivedData found.") }
    for folder in folders {
        var details = [folder.projectName ?? folder.workspacePath.map(tildePath) ?? "unknown project"]
        if folder.isOrphan == true { details.append("project gone") }
        if !folder.inUseBy.isEmpty { details.append("in use by " + folder.inUseBy.joined(separator: ", ")) }
        if let date = folder.lastModified { details.append(relative(date)) }
        print("\(folder.sizeInBytes.formatted(.byteCount(style: .file)))  \(tildePath(folder.path))")
        print("    " + details.joined(separator: " · "))
    }
    print("\nTotal: \(folders.reduce(0) { $0 + $1.sizeInBytes }.formatted(.byteCount(style: .file)))")
    print("Move folders to the Trash with: gitcockpit derived-data --delete <path>...")
}

@MainActor func deleteDerivedData(_ paths: [String], trash: Bool, force: Bool, json: Bool) async throws {
    guard !paths.isEmpty else { fail("--delete needs the paths of the folders", code: 64) }
    let results = try await store.deleteDerivedData(paths, trash: trash, force: force)
    if json {
        try printJSON(results)
    } else {
        for result in results {
            print(result.error.map { "✗ \(tildePath(result.path)): \($0)" }
                ?? "✓ \(tildePath(result.path)) \(trash ? "moved to the Trash" : "deleted")")
        }
    }
    if results.contains(where: { !$0.isDeleted }) { exit(1) }
}

// MARK: - References

@MainActor func references(_ project: String, json: Bool) throws {
    let references = try store.references(repositoryID: try store.findRepository(project).id)
    if json { return try printJSON(references) }
    guard !references.isEmpty else { return print("No references.") }
    for reference in references {
        print("  \(reference.isOpen ? "○" : "✓") #\(reference.id) [\(reference.kind.rawValue)] \(reference.title)")
        print("      \(reference.url.absoluteString)")
        if !reference.note.isEmpty { print("      \(reference.note)") }
    }
}

// MARK: - Shared notes

@MainActor func sharedNotes(json: Bool) throws {
    let notes = try store.sharedNotes()
    if json { return try printJSON(notes) }
    guard !notes.isEmpty else { return print("No shared notes.") }
    notes.forEach { print("  #\($0.id)  \($0.title)  (\(relative($0.updatedAt)))") }
}

@MainActor func showSharedNote(_ reference: String) throws {
    guard let id = Int64(reference) else { fail("'\(reference)' is not a note id", code: 64) }
    let note = try store.sharedNote(id: id)
    print("# \(note.title)\n\n\(note.content)")
}

// MARK: - Stats

@MainActor func stats(_ reference: String?, json: Bool, history: Bool) async throws {
    let path: String
    let candidate = (reference.map { ($0 as NSString).expandingTildeInPath }) ?? FileManager.default.currentDirectoryPath
    if FileManager.default.fileExists(atPath: candidate) {
        path = candidate
    } else if let reference, let local = try store.findRepository(reference).localPath {
        path = local
    } else {
        fail("No folder or project named '\(reference ?? "")'", code: 66)
    }

    let report = try await ProjectInsights.report(at: path, includeHistory: history)
    if json {
        print(String(decoding: try CockpitJSON.makeEncoder().encode(report), as: UTF8.self))
        return
    }

    let total = report.totalLines
    print("\(tildePath(report.root))")
    let percent = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).precision(.fractionLength(1))
    let shares = report.shares(by: .bytes).prefix(6).map { "\($0.language) \(($0.share * 100).formatted(percent))%" }
    print("  Languages  \(shares.joined(separator: " · "))")
    print("  Lines      \(total.total) total · \(total.code) code · \(total.comment) comments · \(total.blank) blank")
    print("  Files      \(report.totalFiles)")
    if let git = report.git {
        print("  Git        \(git.branch ?? "detached") · \(git.commitCount) commits · \(git.contributors.count) contributors"
              + (git.uncommittedChanges > 0 ? " · \(git.uncommittedChanges) uncommitted" : ""))
    }
    if let history = report.history, let first = history.points.first, let last = history.points.last {
        print("  Growth     \(first.lines) → \(last.lines) lines since \(first.date.formatted(date: .abbreviated, time: .omitted))")
    }
    if !report.todos.isEmpty {
        print("  TODOs      \(report.todos.count)")
    }
    print("\n  Language        Files      Code  Comments     Blank")
    for language in report.languages.prefix(10) {
        let name = language.language.padding(toLength: 14, withPad: " ", startingAt: 0)
        let columns = [language.files, language.lines.code, language.lines.comment, language.lines.blank]
            .map { String($0).leftPadded(to: 9) }
        print("  \(name)\(columns.joined(separator: ""))")
    }
    if let hotspots = report.hotspots, !hotspots.isEmpty {
        print("\n  Changes      Code  Hotspot")
        for hotspot in hotspots {
            print("  \(String(hotspot.commits).leftPadded(to: 7)) \(String(hotspot.codeLines).leftPadded(to: 9))  \(hotspot.path)")
        }
    }
}

extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}

// MARK: - Dispatch

do {
    switch command {
    case "list", "ls":
        let json = takeFlag("--json")
        try list(filter: arguments.first, json: json)
    case "add":
        try add(arguments)
    case "clone":
        let folder = takeOption("--into") ?? FileManager.default.currentDirectoryPath
        guard let reference = arguments.first else { fail("clone needs a URL or owner/repo", code: 64) }
        try clone(reference, into: folder)
    case "move", "mv":
        let name = takeOption("--name")
        guard arguments.count == 2 else { fail("move needs a repository and a destination folder", code: 64) }
        try move(arguments[0], into: arguments[1], name: name)
    case "prune-branches", "prune":
        let json = takeFlag("--json")
        let fetch = takeFlag("--fetch")
        let remote = takeFlag("--remote")
        let delete = takeFlag("--delete")
        try await pruneBranches(project: arguments.first, fetch: fetch, remote: remote, delete: delete, json: json)
    case "sort-by-language":
        let json = takeFlag("--json")
        let apply = takeFlag("--apply")
        let from = takeOption("--from")
        guard let root = arguments.first else { fail("sort-by-language needs a root folder", code: 64) }
        try await sortByLanguage(root: root, from: from, apply: apply, json: json)
    case "auto-tags":
        try await autoTags()
    case "duplicates", "dupes":
        let json = takeFlag("--json")
        let readGit = !takeFlag("--no-git")
        try duplicates(project: arguments.first, json: json, readGit: readGit)
    case "agents":
        let json = takeFlag("--json")
        if arguments.first == "show" {
            guard arguments.count == 2 else { fail("agents show needs an entry id", code: 64) }
            try showAgentEntry(arguments[1])
        } else {
            guard let project = arguments.first else { fail("agents needs a project", code: 64) }
            try agents(project, json: json)
        }
    case "remove":
        let (keep, trash, force) = (takeFlag("--keep-files"), takeFlag("--trash"), takeFlag("--force"))
        guard keep != trash, arguments.count == 1 else { fail("remove needs a project and --keep-files or --trash", code: 64) }
        try remove(arguments[0], files: trash ? .trash : .keep, force: force)
    case "ignored":
        if let path = takeOption("--remove") {
            try store.unignorePath(path)
            print("No longer ignoring \(path)")
        } else {
            try ignored(json: takeFlag("--json"))
        }
    case "locations":
        let json = takeFlag("--json")
        let name = takeOption("--name")
        if let action = arguments.first {
            try changeLocations(action, Array(arguments.dropFirst()), name: name)
        } else {
            try locations(json: json)
        }
    case "derived-data":
        let json = takeFlag("--json")
        let buildFolders = takeFlag("--build-folders")
        let permanently = takeFlag("--permanently")
        let force = takeFlag("--force")
        if takeFlag("--delete") {
            try await deleteDerivedData(arguments, trash: !permanently, force: force, json: json)
        } else {
            try await derivedData(buildFolders: buildFolders, json: json)
        }
    case "references", "refs":
        let json = takeFlag("--json")
        guard let project = arguments.first else { fail("references needs a project", code: 64) }
        try references(project, json: json)
    case "notes":
        let json = takeFlag("--json")
        if arguments.first == "show" {
            guard arguments.count == 2 else { fail("notes show needs a note id", code: 64) }
            try showSharedNote(arguments[1])
        } else {
            try sharedNotes(json: json)
        }
    case "favorite", "fav":
        let off = takeFlag("--off")
        guard let project = arguments.first else { fail("favorite needs a project", code: 64) }
        try favorite(project, on: !off)
    case "search":
        let json = takeFlag("--json")
        guard !arguments.isEmpty else { fail("search needs a query", code: 64) }
        try search(arguments.joined(separator: " "), json: json)
    case "graph":
        let json = takeFlag("--json")
        let all = takeFlag("--all")
        let depth = takeOption("--depth").map { Int($0) ?? -1 } ?? 2
        guard depth >= 0 else { fail("--depth needs a number", code: 64) }
        try graph(project: arguments.first, depth: depth, all: all, json: json)
    case "stats":
        let json = takeFlag("--json")
        let history = takeFlag("--history")
        try await stats(arguments.first, json: json, history: history)
    case "mcp":
        try await MCPServer(store: store, issues: IssueSyncService(store: store)).run()
    default:
        fail("Unknown command '\(command)'. Run 'gitcockpit help'.", code: 64)
    }
} catch {
    fail(error.localizedDescription)
}
