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
    public static let serverVersion = "0.2.0"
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
        case "prompts/list":
            result = .success(["prompts": Self.prompts.map(\.definition)])
        case "prompts/get":
            result = getPrompt(params)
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
            "capabilities": ["tools": ["listChanged": false], "prompts": ["listChanged": false]],
            "serverInfo": ["name": Self.serverName, "version": Self.serverVersion],
            "instructions": """
            Git Cockpit manages the user's git repositories as projects. Each project has free-form notes \
            and a kanban board (columns: backlog, todo, in_progress, done). Cards can be turned into GitHub \
            issues; moving a linked card to "done" closes the issue. Reference projects by id, owner/repo, \
            local path or name (use list_projects first).

            Agents column: every board also has a column for agents. When you start working on a project, \
            call get_project: it returns the latest handoff a previous session left. While working, keep a \
            'status' or 'plan' entry up to date with write_agent_entry; before you stop, write a 'handoff' entry \
            (what was done, what is open, next steps, pitfalls) and link it to the card you worked on. \
            Pass your session id or link as 'session' so a human can jump back in.

            Duplicate clones: find_duplicates says which clone to keep (recommended_keep) and, per clone, \
            whether deleting it loses anything (safe_to_remove, blockers). Never delete a clone whose \
            safe_to_remove is not true, and ask the user before deleting anything.

            The prompts start_work, handoff and clean_up_duplicates describe these workflows step by step.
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
            let favoriteIDs = try favoriteProjectIDs()
            let favoritesOnly = arguments.bool("favorites_only") ?? false
            let projects = try store.repositories().filter { project in
                if favoritesOnly, !favoriteIDs.contains(project.id) { return false }
                guard let query, !query.isEmpty else { return true }
                return [project.name, project.localPath, project.githubFullName]
                    .compactMap { $0?.lowercased() }
                    .contains { $0.contains(query) }
            }
            return try encode(projects.map {
                ProjectSummary($0, counts: counts[$0.id] ?? [:], favorite: favoriteIDs.contains($0.id))
            })

        case "get_project":
            let project = try store.findRepository(try arguments.requiredString("project"))
            return try encode(ProjectBoard(
                project,
                cards: try store.cards(repositoryID: project.id),
                agentEntries: try store.agentEntries(repositoryID: project.id, limit: 20),
                latestHandoff: try store.latestHandoff(repositoryID: project.id),
                favorite: try isFavorite(project.id)
            ))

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
            let projectID = try arguments.string("project").map { try store.findRepository($0).id }
            let reports = try DuplicateReport.make(
                store: store, includeGitState: arguments.bool("include_git_state") ?? true, projectID: projectID
            )
            if reports.isEmpty {
                return projectID == nil ? "No repository is cloned more than once." : "This project has no other clone."
            }
            return try encode(reports)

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

        case "write_agent_entry":
            return try encode(try writeAgentEntry(arguments))

        case "list_agent_entries":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let entries = try store.agentEntries(
                repositoryID: project.id,
                kind: try arguments.agentKind("kind"),
                cardID: arguments.int("card_id"),
                limit: Int(arguments.int("limit") ?? 50)
            )
            if arguments.bool("include_content") ?? false { return try encode(entries) }
            return try encode(entries.map(AgentEntrySummary.init))

        case "read_agent_entry":
            return try encode(try store.agentEntry(id: try arguments.requiredInt("entry_id")))

        case "delete_agent_entry":
            let id = try arguments.requiredInt("entry_id")
            try store.deleteAgentEntry(id: id)
            return "Deleted agent entry #\(id)."

        case "set_favorite":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let favorite = arguments.bool("favorite") ?? true
            try store.setFavorite(favorite, forRepository: project.id)
            let tag = try store.favoriteTag()
            return favorite ? "\(project.name) is tagged '\(tag.name)'." : "\(project.name) is no longer tagged '\(tag.name)'."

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
        let result = try store.moveLocalRepository(
            at: path,
            into: try arguments.requiredString("folder"),
            name: arguments.string("name")
        )
        let counts = try store.cardCounts()
        return try encode(MoveOutput(
            oldPath: result.oldPath,
            newPath: result.newPath,
            addedLocation: result.addedSearchPath,
            project: ProjectSummary(result.repository, counts: counts[result.repository.id] ?? [:])
        ))
    }

    /// `write_agent_entry`: creates an entry, or updates it when `entry_id` is given.
    private func writeAgentEntry(_ arguments: Arguments) throws -> AgentEntry {
        let format = try arguments.agentFormat("format")
        if let id = arguments.int("entry_id") {
            let cardID: Int64?? = arguments.has("card_id") ? .some(arguments.int("card_id")) : .none
            return try store.updateAgentEntry(
                id: id,
                kind: try arguments.agentKind("kind"),
                title: arguments.string("title"),
                content: arguments.string("content"),
                format: format,
                cardID: cardID,
                agent: arguments.string("agent"),
                session: arguments.string("session")
            )
        }
        let project = try store.findRepository(try arguments.requiredString("project"))
        return try store.addAgentEntry(
            repositoryID: project.id,
            kind: try arguments.agentKind("kind") ?? .handoff,
            title: try arguments.requiredString("title"),
            content: arguments.string("content") ?? "",
            format: format ?? .markdown,
            cardID: arguments.int("card_id"),
            agent: arguments.string("agent"),
            session: arguments.string("session")
        )
    }

    private func favoriteProjectIDs() throws -> Set<Int64> {
        let favorite = try store.favoriteTag().id
        return Set(try store.repositoryTagIDs().filter { $0.value.contains(favorite) }.keys)
    }

    private func isFavorite(_ projectID: Int64) throws -> Bool {
        try favoriteProjectIDs().contains(projectID)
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

    /// True if the key is present, even with a null value.
    func has(_ key: String) -> Bool { values[key] != nil }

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

    func agentKind(_ key: String) throws -> AgentEntryKind? {
        guard let raw = string(key) else { return nil }
        guard let kind = AgentEntryKind(rawValue: raw) else {
            let allowed = AgentEntryKind.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid kind '\(raw)'. Allowed: \(allowed).")
        }
        return kind
    }

    func agentFormat(_ key: String) throws -> AgentEntryFormat? {
        guard let raw = string(key) else { return nil }
        guard let format = AgentEntryFormat(rawValue: raw) else {
            let allowed = AgentEntryFormat.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid format '\(raw)'. Allowed: \(allowed).")
        }
        return format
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
    let favorite: Bool?

    init(_ project: RepositoryWrapper, counts: [CardStatus: Int], favorite: Bool? = nil) {
        id = project.id
        name = project.name
        localPath = project.localPath
        githubFullName = project.githubFullName
        cardCounts = Dictionary(uniqueKeysWithValues: CardStatus.allCases.map { ($0.rawValue, counts[$0] ?? 0) })
        self.favorite = favorite
    }
}

struct ProjectBoard: Encodable {
    let project: ProjectSummary
    let notes: String
    let columns: [String: [Card]]
    /// The agents column, newest first, without content (use read_agent_entry).
    let agents: [AgentEntrySummary]
    /// Full text of the newest handoff: where the last session left off.
    let latestHandoff: AgentEntry?

    init(_ project: RepositoryWrapper, cards: [Card], agentEntries: [AgentEntry], latestHandoff: AgentEntry?, favorite: Bool) {
        let grouped = Dictionary(grouping: cards, by: \.status)
        self.project = ProjectSummary(project, counts: grouped.mapValues(\.count), favorite: favorite)
        notes = project.notes
        columns = Dictionary(uniqueKeysWithValues: CardStatus.allCases.map { ($0.rawValue, grouped[$0] ?? []) })
        agents = agentEntries.map(AgentEntrySummary.init)
        self.latestHandoff = latestHandoff
    }
}

/// An agent entry without its content.
struct AgentEntrySummary: Encodable {
    let id: Int64
    let kind: AgentEntryKind
    let title: String
    let format: AgentEntryFormat
    let cardId: Int64?
    let agent: String?
    let session: String?
    let updatedAt: Date
    let length: Int

    init(_ entry: AgentEntry) {
        id = entry.id
        kind = entry.kind
        title = entry.title
        format = entry.format
        cardId = entry.cardID
        agent = entry.agent
        session = entry.session
        updatedAt = entry.updatedAt
        length = entry.content.count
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
            properties: [
                "query": ["type": "string", "description": "Optional case-insensitive filter on name, path or owner/repo."],
                "favorites_only": ["type": "boolean", "description": "Only projects tagged as favorite."]
            ],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "get_project",
            title: "Get project board",
            description: """
                Returns a project's notes, all kanban cards grouped by column, the agents column (entries without \
                content) and the full latest handoff. Call this first when you start working on a project.
                """,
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
                'diverged' is true when the clones are on different commits. 'recommended_keep' is the project id of \
                the clone to keep; per clone, 'safe_to_remove' says whether deleting it loses nothing and 'blockers' \
                lists what would be lost (uncommitted/unpushed work, cards, notes, agent entries). 'advice' sums it up.
                """,
            properties: [
                "project": ["type": "string", "description": "Only the clones of this project (id, owner/repo, path or name)."],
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
                Moves a local clone on disk into another folder and/or renames it. The project's board, \
                notes and tags follow it, and its GitHub repository is read again from origin. If no location \
                covers the new place, the repository becomes a location. Fails if the destination already exists.
                """,
            properties: [
                "project": ["type": "string", "description": "Project id, name or local path (~ allowed)."],
                "folder": ["type": "string", "description": "Destination folder (~ allowed). Must exist. Pass the current parent folder to only rename."],
                "name": ["type": "string", "description": "New folder name for the clone. Omit to keep the current name."]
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
        ),
        Tool(
            name: "write_agent_entry",
            title: "Write agent entry",
            description: """
                Stores a file in the project's agents column: a handoff (where the work stands and what comes next), \
                plan, status (intermediate state), report or note. Pass 'entry_id' to update an existing entry \
                instead of creating one (e.g. keep one status entry current). Link it to the card you work on.
                """,
            properties: [
                "project": projectProperty,
                "entry_id": ["type": "integer", "description": "Update this entry instead of creating a new one."],
                "kind": agentKindProperty,
                "title": ["type": "string"],
                "content": ["type": "string", "description": "The file content (Markdown by default)."],
                "format": ["type": "string", "enum": AgentEntryFormat.allCases.map(\.rawValue), "description": "Defaults to 'markdown'. 'json' is validated."],
                "card_id": ["type": ["integer", "null"], "description": "Card the work belongs to. null unlinks (on update)."],
                "agent": ["type": "string", "description": "Who writes, e.g. 'Claude Code'."],
                "session": ["type": "string", "description": "Session id or link, so a human can jump back in."]
            ],
            required: []
        ),
        Tool(
            name: "list_agent_entries",
            title: "List agent entries",
            description: "Lists the agents column of a project, newest first. Without include_content only titles and metadata.",
            properties: [
                "project": projectProperty,
                "kind": agentKindProperty,
                "card_id": ["type": "integer", "description": "Only entries linked to this card."],
                "include_content": ["type": "boolean", "description": "Defaults to false."],
                "limit": ["type": "integer", "description": "Defaults to 50."]
            ],
            required: ["project"],
            readOnly: true
        ),
        Tool(
            name: "read_agent_entry",
            title: "Read agent entry",
            description: "Returns one agent entry with its full content.",
            properties: ["entry_id": ["type": "integer"]],
            required: ["entry_id"],
            readOnly: true
        ),
        Tool(
            name: "delete_agent_entry",
            title: "Delete agent entry",
            description: "Deletes an entry from the agents column.",
            properties: ["entry_id": ["type": "integer"]],
            required: ["entry_id"],
            destructive: true
        ),
        Tool(
            name: "set_favorite",
            title: "Set favorite",
            description: "Adds a project to the favorites (built-in tag) or removes it.",
            properties: [
                "project": projectProperty,
                "favorite": ["type": "boolean", "description": "Defaults to true."]
            ],
            required: ["project"]
        )
    ] }

    private static var agentKindProperty: [String: Any] { [
        "type": "string",
        "enum": AgentEntryKind.allCases.map(\.rawValue),
        "description": "handoff (default on create), plan, status, report or note."
    ] }
}
