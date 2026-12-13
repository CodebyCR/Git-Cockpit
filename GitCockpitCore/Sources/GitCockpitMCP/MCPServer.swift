//
//  MCPServer.swift
//  GitCockpitMCP
//
//  Minimal Model Context Protocol server (JSON-RPC 2.0, newline-delimited over stdio)
//  exposing Git Cockpit projects, notes and kanban cards as tools.
//

import Foundation
import GitCockpitCore

public final class MCPServer {
    public static let serverName = "gitcockpit"
    public static let serverVersion = "0.1.0"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let store: CockpitStore
    private let issues: IssueSyncService
    private let encoder = CockpitJSON.makeEncoder()

    public init(store: CockpitStore, issues: IssueSyncService) {
        self.store = store
        self.issues = issues
    }

    /// Reads requests from stdin and writes responses to stdout until EOF.
    public func run() async {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = await handle(line: line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }

    /// Handles one JSON-RPC message. Returns the serialized response, or nil for notifications.
    public func handle(line: String) async -> String? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return serialize(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }

        guard let method = message["method"] as? String else {
            // A response from the client (we never send requests) — ignore.
            return nil
        }

        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        let isNotification = id == nil

        let result: Result<[String: Any], RPCError>
        switch method {
        case "initialize":
            result = .success(initialize(params))
        case "ping":
            result = .success([:])
        case "tools/list":
            result = .success(["tools": Self.tools.map(\.definition)])
        case "tools/call":
            result = await callTool(params)
        case let notification where notification.hasPrefix("notifications/"):
            return nil
        default:
            result = .failure(RPCError(code: -32601, message: "Method not found: \(method)"))
        }

        if isNotification { return nil }

        switch result {
        case .success(let value):
            return serialize(["jsonrpc": "2.0", "id": id!, "result": value])
        case .failure(let error):
            return serialize(errorResponse(id: id!, code: error.code, message: error.message))
        }
    }

    // MARK: - Lifecycle

    private func initialize(_ params: [String: Any]) -> [String: Any] {
        let requested = params["protocolVersion"] as? String
        let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
            ?? Self.supportedProtocolVersions[0]

        return [
            "protocolVersion": version,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": Self.serverName, "version": Self.serverVersion],
            "instructions": """
            Git Cockpit manages the user's git repositories as projects. Each project has free-form notes \
            and a kanban board (columns: backlog, todo, in_progress, done). Cards can be turned into GitHub \
            issues; moving a linked card to "done" closes the issue. Reference projects by id, owner/repo, \
            local path or name (use list_projects first).
            """
        ]
    }

    // MARK: - Tools

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    struct Tool {
        let name: String
        let title: String
        let description: String
        let properties: [String: Any]
        let required: [String]
        var readOnly = false
        var destructive = false

        var definition: [String: Any] {
            [
                "name": name,
                "title": title,
                "description": description,
                "inputSchema": [
                    "type": "object",
                    "properties": properties,
                    "required": required,
                    "additionalProperties": false
                ],
                "annotations": [
                    "title": title,
                    "readOnlyHint": readOnly,
                    "destructiveHint": destructive,
                    "openWorldHint": name.contains("issue")
                ]
            ]
        }
    }

    private static var projectProperty: [String: Any] { [
        "type": "string",
        "description": "Project id, GitHub 'owner/repo', local path or project name."
    ] }
    private static var statusProperty: [String: Any] { [
        "type": "string",
        "enum": CardStatus.allCases.map(\.rawValue),
        "description": "Kanban column."
    ] }


    private func callTool(_ params: [String: Any]) async -> Result<[String: Any], RPCError> {
        guard let name = params["name"] as? String else {
            return .failure(RPCError(code: -32602, message: "Missing tool name"))
        }
        guard Self.tools.contains(where: { $0.name == name }) else {
            return .failure(RPCError(code: -32602, message: "Unknown tool: \(name)"))
        }
        let arguments = Arguments(params["arguments"] as? [String: Any] ?? [:])

        // Tool failures are reported as results with isError, so the model can react to them.
        do {
            let text = try await runTool(name, arguments)
            return .success(["content": [["type": "text", "text": text]], "isError": false])
        } catch {
            return .success([
                "content": [["type": "text", "text": error.localizedDescription]],
                "isError": true
            ])
        }
    }

    private func runTool(_ name: String, _ arguments: Arguments) async throws -> String {
        switch name {
        case "list_projects":
            let query = arguments.string("query")?.lowercased()
            let counts = try store.cardCounts()
            let projects = try store.repositories().filter { project in
                guard let query, !query.isEmpty else { return true }
                return [project.name, project.localPath, project.githubFullName]
                    .compactMap { $0?.lowercased() }
                    .contains { $0.contains(query) }
            }
            return try encode(projects.map { ProjectSummary($0, counts: counts[$0.id] ?? [:]) })

        case "get_project":
            let project = try store.findRepository(try arguments.requiredString("project"))
            return try encode(ProjectBoard(project, cards: try store.cards(repositoryID: project.id)))

        case "add_card":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let card = try store.addCard(
                repositoryID: project.id,
                title: try arguments.requiredString("title"),
                body: arguments.string("body") ?? "",
                status: try arguments.status("status") ?? .todo
            )
            return try encode(card)

        case "update_card":
            let id = try arguments.requiredInt("card_id")
            var card = try store.card(id: id)
            if arguments.string("title") != nil || arguments.string("body") != nil {
                card = try store.updateCard(id: id, title: arguments.string("title"), body: arguments.string("body"))
            }
            if let status = try arguments.status("status") {
                card = try await issues.moveCard(id, to: status, index: arguments.int("index").map(Int.init))
            } else if let index = arguments.int("index") {
                card = try store.moveCard(id: id, to: card.status, index: Int(index))
            }
            return try encode(card)

        case "delete_card":
            let id = try arguments.requiredInt("card_id")
            try store.deleteCard(id: id)
            return "Deleted card #\(id)."

        case "set_project_notes":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let notes = try arguments.requiredString("notes")
            let combined = arguments.string("mode") == "replace" || project.notes.isEmpty
                ? notes
                : project.notes + "\n\n" + notes
            try store.setNotes(combined, forRepository: project.id)
            return combined

        case "create_issue_from_card":
            let card = try await issues.createIssue(
                fromCard: try arguments.requiredInt("card_id"),
                labels: arguments.stringArray("labels")
            )
            return try encode(card)

        case "sync_issue_status":
            let projectID = try arguments.string("project").map { try store.findRepository($0).id }
            let changed = try await issues.syncIssueStates(repositoryID: projectID)
            return changed.isEmpty ? "All cards are in sync with their GitHub issues." : try encode(changed)

        case "search":
            let results = try store.search(try arguments.requiredString("query"))
            let counts = try store.cardCounts()
            return try encode(SearchOutput(
                projects: results.projects.map { ProjectSummary($0, counts: counts[$0.id] ?? [:]) },
                cards: results.cards,
                notes: results.notes.map { NoteMatch(projectID: $0.id, project: $0.name, notes: $0.notes) },
                tags: results.tags.map(\.name)
            ))

        case "find_duplicates":
            let reports = try DuplicateReport.make(store: store, includeGitState: arguments.bool("include_git_state") ?? true)
            return reports.isEmpty ? "No repository is cloned more than once." : try encode(reports)

        case "project_stats":
            let path: String
            if let project = arguments.string("project") {
                guard let local = try store.findRepository(project).localPath else {
                    throw CockpitError.invalidInput("Project \(project) has no local clone")
                }
                path = local
            } else {
                path = (try arguments.requiredString("path") as NSString).expandingTildeInPath
            }
            return try encode(try await ProjectInsights.report(
                at: path, includeHistory: arguments.bool("include_history") ?? false
            ))

        case "add_repository":
            let result = try store.addLocalRepositories(at: try arguments.requiredString("path"))
            let counts = try store.cardCounts()
            return try encode(AddOutput(
                addedLocation: result.addedSearchPath,
                projects: result.repositories.map { ProjectSummary($0, counts: counts[$0.id] ?? [:]) }
            ))

        case "move_repository":
            return try moveRepository(arguments)

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }

    /// `move_repository`: `project` is an id, a name or a local path.
    private func moveRepository(_ arguments: Arguments) throws -> String {
        let reference = try arguments.requiredString("project")
        let expanded = (reference as NSString).expandingTildeInPath
        let path = FileManager.default.fileExists(atPath: expanded)
            ? expanded
            : try store.findRepository(reference).localPath
        guard let path else { throw CockpitError.invalidInput("Project '\(reference)' has no local clone.") }
        let result = try store.moveLocalRepository(at: path, into: try arguments.requiredString("folder"))
        let counts = try store.cardCounts()
        return try encode(MoveOutput(
            oldPath: result.oldPath,
            newPath: result.newPath,
            addedLocation: result.addedSearchPath,
            project: ProjectSummary(result.repository, counts: counts[result.repository.id] ?? [:])
        ))
    }

    // MARK: - Helpers

    private func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func serialize(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Argument parsing

struct Arguments {
    private let values: [String: Any]

    init(_ values: [String: Any]) { self.values = values }

    func string(_ key: String) -> String? { values[key] as? String }

    func int(_ key: String) -> Int64? {
        if let number = values[key] as? NSNumber { return number.int64Value }
        if let text = values[key] as? String { return Int64(text) }
        return nil
    }

    func stringArray(_ key: String) -> [String] { values[key] as? [String] ?? [] }

    func bool(_ key: String) -> Bool? {
        if let value = values[key] as? Bool { return value }
        if let text = values[key] as? String { return Bool(text.lowercased()) }
        return nil
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = string(key), !value.isEmpty else { throw CockpitError.invalidInput("Missing argument '\(key)'.") }
        return value
    }

    func requiredInt(_ key: String) throws -> Int64 {
        guard let value = int(key) else { throw CockpitError.invalidInput("Missing integer argument '\(key)'.") }
        return value
    }

    func status(_ key: String) throws -> CardStatus? {
        guard let raw = string(key) else { return nil }
        guard let status = CardStatus(rawValue: raw) else {
            let allowed = CardStatus.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid status '\(raw)'. Allowed: \(allowed).")
        }
        return status
    }
}

// MARK: - Output shapes

struct ProjectSummary: Encodable {
    let id: Int64
    let name: String
    let localPath: String?
    let githubFullName: String?
    let cardCounts: [String: Int]

    init(_ project: RepositoryWrapper, counts: [CardStatus: Int]) {
        id = project.id
        name = project.name
        localPath = project.localPath
        githubFullName = project.githubFullName
        cardCounts = Dictionary(uniqueKeysWithValues: CardStatus.allCases.map { ($0.rawValue, counts[$0] ?? 0) })
    }
}

struct ProjectBoard: Encodable {
    let project: ProjectSummary
    let notes: String
    let columns: [String: [Card]]

    init(_ project: RepositoryWrapper, cards: [Card]) {
        let grouped = Dictionary(grouping: cards, by: \.status)
        self.project = ProjectSummary(project, counts: grouped.mapValues(\.count))
        notes = project.notes
        columns = Dictionary(uniqueKeysWithValues: CardStatus.allCases.map { ($0.rawValue, grouped[$0] ?? []) })
    }
}

struct SearchOutput: Encodable {
    let projects: [ProjectSummary]
    let cards: [Card]
    let notes: [NoteMatch]
    /// Matching tag names; projects carrying them are included in `projects`.
    let tags: [String]
}

struct NoteMatch: Encodable {
    let projectID: Int64
    let project: String
    let notes: String
}

struct AddOutput: Encodable {
    let addedLocation: String?
    let projects: [ProjectSummary]
}

struct MoveOutput: Encodable {
    let oldPath: String
    let newPath: String
    let addedLocation: String?
    let project: ProjectSummary
}


// MARK: - Tool catalog

extension MCPServer {
    static var tools: [Tool] { [
        Tool(
            name: "list_projects",
            title: "List projects",
            description: "Lists all projects (local clones and/or GitHub repositories) with their card counts.",
            properties: ["query": ["type": "string", "description": "Optional case-insensitive filter on name, path or owner/repo."]],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "get_project",
            title: "Get project board",
            description: "Returns a project's notes and all kanban cards grouped by column.",
            properties: ["project": projectProperty],
            required: ["project"],
            readOnly: true
        ),
        Tool(
            name: "add_card",
            title: "Add card",
            description: "Adds a card to a project's kanban board.",
            properties: [
                "project": projectProperty,
                "title": ["type": "string"],
                "body": ["type": "string", "description": "Markdown description."],
                "status": statusProperty
            ],
            required: ["project", "title"]
        ),
        Tool(
            name: "update_card",
            title: "Update card",
            description: "Changes a card's title, body and/or column. Moving a card that is linked to a GitHub issue into or out of 'done' closes or reopens the issue.",
            properties: [
                "card_id": ["type": "integer"],
                "title": ["type": "string"],
                "body": ["type": "string"],
                "status": statusProperty,
                "index": ["type": "integer", "description": "Position within the column (0 = top). Defaults to the end."]
            ],
            required: ["card_id"]
        ),
        Tool(
            name: "delete_card",
            title: "Delete card",
            description: "Deletes a card. A linked GitHub issue is left untouched.",
            properties: ["card_id": ["type": "integer"]],
            required: ["card_id"],
            destructive: true
        ),
        Tool(
            name: "set_project_notes",
            title: "Set project notes",
            description: "Replaces or appends to a project's free-form markdown notes.",
            properties: [
                "project": projectProperty,
                "notes": ["type": "string"],
                "mode": ["type": "string", "enum": ["replace", "append"], "description": "Defaults to 'append'."]
            ],
            required: ["project", "notes"]
        ),
        Tool(
            name: "create_issue_from_card",
            title: "Create GitHub issue from card",
            description: "Creates a GitHub issue from a card (title and body) in the project's GitHub repository and links it to the card.",
            properties: [
                "card_id": ["type": "integer"],
                "labels": ["type": "array", "items": ["type": "string"]]
            ],
            required: ["card_id"]
        ),
        Tool(
            name: "sync_issue_status",
            title: "Sync issue status",
            description: "Fetches the state of linked GitHub issues and moves cards: closed issues go to 'done', reopened issues back to 'todo'.",
            properties: ["project": projectProperty],
            required: []
        ),
        Tool(
            name: "search",
            title: "Search",
            description: """
                Searches project names, paths, GitHub names, tags, card titles and bodies, and project notes. \
                Start the query with '#' to search tags only (e.g. '#swift').
                """,
            properties: ["query": ["type": "string"]],
            required: ["query"],
            readOnly: true
        ),
        Tool(
            name: "find_duplicates",
            title: "Find duplicate clones",
            description: """
                Lists repositories that are cloned more than once (same origin remote) with the state of every \
                clone: branch, HEAD commit, last commit, ahead/behind its tracking branch and uncommitted changes. \
                'diverged' is true when the clones are on different commits.
                """,
            properties: [
                "include_git_state": ["type": "boolean", "description": "Read branch/commit state via git. Defaults to true."]
            ],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "add_repository",
            title: "Add repository",
            description: """
                Registers a local git repository, or every repository inside a folder, so Git Cockpit shows it. \
                The folder becomes a location unless an existing location already contains it.
                """,
            properties: ["path": ["type": "string", "description": "Absolute path (~ allowed)."]],
            required: ["path"]
        ),
        Tool(
            name: "move_repository",
            title: "Move repository",
            description: """
                Moves a local clone on disk into another folder (keeping its folder name). The project's board, \
                notes and tags follow it. If no location covers the new place, the repository becomes a location. \
                Fails if the destination already exists.
                """,
            properties: [
                "project": ["type": "string", "description": "Project id, name or local path (~ allowed)."],
                "folder": ["type": "string", "description": "Destination folder (~ allowed). Must exist."]
            ],
            required: ["project", "folder"]
        ),
        Tool(
            name: "project_stats",
            title: "Project statistics",
            description: """
                Code statistics of a local repository: language shares (by bytes, like GitHub), lines of code per \
                language split into code/comment/blank, largest files, TODO/FIXME/HACK comments, git summary \
                (commits, contributors, uncommitted changes) and optionally the line count over the git history.
                """,
            properties: [
                "project": ["type": "string", "description": "Project id or name. Alternatively pass 'path'."],
                "path": ["type": "string", "description": "Folder to analyse (~ allowed), if it is not a project."],
                "include_history": ["type": "boolean", "description": "Walk the git history for growth data. Defaults to false."]
            ],
            required: [],
            readOnly: true
        )
    ] }
}
