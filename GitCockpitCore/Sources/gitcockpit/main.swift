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
  move <path|project> <folder>        Move a repository into a folder; board, notes and tags follow
  duplicates [--json] [--no-git]      Repositories cloned more than once and the state of each clone
  search <query> [--json]             Search projects, tags, cards and notes (#tag: tags only)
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

@MainActor func move(_ reference: String, into folder: String) throws {
    let expanded = (reference as NSString).expandingTildeInPath
    let path = FileManager.default.fileExists(atPath: expanded)
        ? expanded
        : try store.findRepository(reference).localPath
    guard let path else { fail("'\(reference)' has no local clone") }

    let result = try store.moveLocalRepository(at: path, into: folder)
    print("Moved \(tildePath(result.oldPath)) → \(tildePath(result.newPath))")
    if let location = result.addedSearchPath {
        print("Added location \(tildePath(location))")
    }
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

@MainActor func duplicates(json: Bool, readGit: Bool) throws {
    let reports = try DuplicateReport.make(store: store, includeGitState: readGit)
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
            print("  \(tildePath(clone.localPath))")
            guard let git = clone.git else { continue }
            var parts = ["\(git.branch ?? "detached") @ \(git.head ?? "?")", "last commit \(relative(git.lastCommitDate))"]
            if let ahead = git.ahead, let behind = git.behind, ahead + behind > 0 {
                parts.append("↑\(ahead) ↓\(behind) vs \(git.upstream ?? "upstream")")
            }
            if git.uncommittedChanges > 0 { parts.append("\(git.uncommittedChanges) uncommitted") }
            print("    " + parts.joined(separator: " · "))
        }
    }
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
        results.cards.forEach { print("  #\($0.id) [\($0.status.title)] \($0.title)  — \(names[$0.repositoryID] ?? "?")") }
    }
    if !results.notes.isEmpty {
        print("Notes")
        results.notes.forEach { print("  \($0.name)") }
    }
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
    let shares = report.shares(by: .bytes).prefix(6).map { "\($0.language) \(String(format: "%.1f", $0.share * 100))%" }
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
        guard arguments.count == 2 else { fail("move needs a repository and a destination folder", code: 64) }
        try move(arguments[0], into: arguments[1])
    case "duplicates", "dupes":
        let json = takeFlag("--json")
        let readGit = !takeFlag("--no-git")
        try duplicates(json: json, readGit: readGit)
    case "search":
        let json = takeFlag("--json")
        guard !arguments.isEmpty else { fail("search needs a query", code: 64) }
        try search(arguments.joined(separator: " "), json: json)
    case "stats":
        let json = takeFlag("--json")
        let history = takeFlag("--history")
        try await stats(arguments.first, json: json, history: history)
    case "mcp":
        await MCPServer(store: store, issues: IssueSyncService(store: store)).run()
    default:
        fail("Unknown command '\(command)'. Run 'gitcockpit help'.", code: 64)
    }
} catch {
    fail(error.localizedDescription)
}
