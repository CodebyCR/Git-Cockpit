//
//  MCPServer.swift
//  GitCockpitMCP
//
//  Model Context Protocol server exposing Git Cockpit projects, notes and kanban cards as tools.
//  The protocol (JSON-RPC, version negotiation, stdio framing) comes from the official Swift SDK
//  (modelcontextprotocol/swift-sdk); this file only describes the tools and runs them.
//

import Foundation
import GitCockpitCore
import MCP

public final class MCPServer: Sendable {
    public static let serverName = "gitcockpit"
    public static let serverVersion = "0.3.0"

    let store: CockpitStore
    let issues: IssueSyncService
    private let encoder = CockpitJSON.makeEncoder()

    public init(store: CockpitStore, issues: IssueSyncService) {
        self.store = store
        self.issues = issues
    }

    /// Serves MCP over stdio until stdin closes. Throws when reading or writing fails.
    public func run() async throws {
        let server = await makeServer()
        try await server.start(transport: StdioTransport())
        try await server.waitUntilFinished()
    }

    /// An SDK server with all tools and prompts registered, ready to start on any transport.
    public func makeServer() async -> Server {
        let server = Server(
            name: Self.serverName,
            version: Self.serverVersion,
            instructions: Self.instructions,
            capabilities: Server.Capabilities(prompts: .init(listChanged: false), tools: .init(listChanged: false))
        )
        for tool in Self.tools {
            let name = tool.name
            await server.addTool(tool.sdkTool) { [self] arguments, _ in
                await callTool(name, Arguments(arguments))
            }
        }
        for prompt in Self.prompts {
            await server.addPrompt(prompt.sdkPrompt) { values, _ in
                // The SDK only checks that required arguments are present; an empty one is missing too.
                if let missing = prompt.arguments.first(where: { $0.required && (values[$0.name] ?? "").isEmpty }) {
                    throw MCPError.invalidParams("Missing argument '\(missing.name)'")
                }
                return GetPrompt.Result(
                    messages: [.user(.text(prompt.text(values)))],
                    description: prompt.description
                )
            }
        }
        return server
    }

    // MARK: - Lifecycle

    static let instructions = """
    Git Cockpit manages the user's git repositories as projects. Each project has free-form notes \
    and a kanban board. The board's columns are shared by all projects and can be listed, added, renamed, \
    recolored, reordered and deleted (list_columns, add_column, update_column, delete_column); built in are \
    issues, backlog, todo, in_progress, publishing (release work outside the code: store listings, \
    screenshots, review forms) and done. Cards can be turned into GitHub \
    issues; moving a linked card to "done" closes the issue. import_issues loads a project's open GitHub \
    issues into the "issues" column, from where they are sorted into the board. Reference projects by id, owner/repo, \
    local path or name (use list_projects first).

    Agents column: every board also has a column for agents. When you start working on a project, \
    call get_project: it returns the latest handoff a previous session left. While working, keep a \
    'status' or 'plan' entry up to date with write_agent_entry; before you stop, write a 'handoff' entry \
    (what was done, what is open, next steps, pitfalls) and link it to the card you worked on. \
    Pass your session id or link as 'session' so a human can jump back in.

    Duplicate clones: find_duplicates says which clone to keep (recommended_keep) and, per clone, \
    whether deleting it loses anything (safe_to_remove, blockers). Never delete a clone whose \
    safe_to_remove is not true, and ask the user before deleting anything.

    Project graph: get_graph returns the open work as a network (projects, open cards, tags) with edges \
    for card membership, tags, mentions in text (#123, "card 123", owner/repo, issue URLs, project names), \
    Swift package dependencies and explicit card links. Call it with 'project' to see what a project's \
    issues and cards are connected to before you work on them. link_cards records a connection the text \
    does not show (relates, blocks, part_of); unlink_cards removes it.

    Tags: '#word' in a card's title or body tags the card, and its project shows the tag too. tag_project \
    and untag_project change a project's own tags; list_tags shows which exist, so reuse one before \
    inventing another.

    A project with 'missing: true' has lost its folder; offer to remove it with remove_project. Locations are the \
    folders that are scanned for repositories (list_locations, add_location, remove_location, move_location).

    Shared notes apply to every project (test devices, shared services, CI limits, conventions). get_project \
    lists their titles; read the ones that matter with read_shared_note, and record facts of that kind with \
    write_shared_note instead of repeating them per project. Never store credentials.

    References are the external pages of a project: forum posts, issues of other repositories, reference \
    projects, documentation. Add one with add_reference when the work waits for it or builds on it.

    The prompts start_work, handoff and clean_up_duplicates describe these workflows step by step.
    """

    // MARK: - Tools

    struct Tool {
        let name: String
        let title: String
        let description: String
        let properties: [String: Any]
        let required: [String]
        var readOnly = false
        var destructive = false

        var inputSchema: [String: Any] {
            [
                "type": "object",
                "properties": properties,
                "required": required,
                "additionalProperties": false
            ]
        }

        var sdkTool: MCP.Tool {
            MCP.Tool(
                name: name,
                description: description,
                inputSchema: Value(json: inputSchema),
                title: title,
                annotations: MCP.Tool.Annotations(
                    title: title,
                    readOnlyHint: readOnly,
                    destructiveHint: destructive,
                    openWorldHint: name.contains("issue")
                )
            )
        }
    }

    static var projectProperty: [String: Any] { [
        "type": "string",
        "description": "Project id, GitHub 'owner/repo', local path or project name."
    ] }
    private static var statusProperty: [String: Any] { [
        "type": "string",
        "description": "Column key, e.g. backlog, todo, in_progress, publishing, done (list_columns has all of them)."
    ] }

    /// Tool failures are reported as results with isError and the error's own message, so the
    /// model can react to them (the SDK would replace messages of non-LocalizedErrors).
    private func callTool(_ name: String, _ arguments: Arguments) async -> CallTool.Result {
        do {
            return .text(try await runTool(name, arguments))
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private func runTool(_ name: String, _ arguments: Arguments) async throws -> String {
        switch name {
        case "list_projects":
            let query = arguments.string("query")
            let counts = try store.cardCounts()
            let favoriteIDs = try favoriteProjectIDs()
            let favoritesOnly = arguments.bool("favorites_only") ?? false
            let projects = try store.repositories().filter { project in
                if favoritesOnly, !favoriteIDs.contains(project.id) { return false }
                guard let query, !query.isEmpty else { return true }
                return [project.name, project.localPath, project.githubFullName]
                    .compactMap { $0 }
                    .contains { SearchKey.matches($0, query: query) }
            }
            return try encode(projects.map {
                ProjectSummary($0, counts: counts[$0.id] ?? [:], favorite: favoriteIDs.contains($0.id))
            })

        case "get_project":
            let project = try store.findRepository(try arguments.requiredString("project"))
            return try encode(ProjectBoard(
                project,
                columns: try store.columns(),
                cards: try store.cards(repositoryID: project.id),
                agentEntries: try store.agentEntries(repositoryID: project.id, limit: 20),
                latestHandoff: try store.latestHandoff(repositoryID: project.id),
                favorite: try isFavorite(project.id),
                tags: try projectTags(project.id),
                references: try store.references(repositoryID: project.id).filter(\.isOpen),
                sharedNotes: try store.sharedNotes()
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

        case "import_issues":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let imported = try await issues.importOpenIssues(repositoryID: project.id)
            return imported.isEmpty ? "No new open issues: every open issue already has a card." : try encode(imported)

        case "search":
            let results = try store.search(try arguments.requiredString("query"))
            let counts = try store.cardCounts()
            return try encode(SearchOutput(
                projects: results.projects.map { ProjectSummary($0, counts: counts[$0.id] ?? [:]) },
                cards: results.cards,
                notes: results.notes.map { NoteMatch(projectID: $0.id, project: $0.name, notes: $0.notes) },
                sharedNotes: results.sharedNotes.map(SharedNoteSummary.init),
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

        case "sort_repositories_by_language":
            let root = (try arguments.requiredString("root") as NSString).expandingTildeInPath
            var paths = try arguments.stringArray("projects").map { reference in
                guard let path = try store.findRepository(reference).localPath else {
                    throw CockpitError.invalidInput("Project '\(reference)' has no local clone.")
                }
                return path
            }
            if paths.isEmpty {
                let from = arguments.string("from").map { ($0 as NSString).expandingTildeInPath } ?? root
                paths = try store.localRepositoryPaths(inside: from)
            }
            var plan = try await store.languageSortPlan(paths: paths, into: root)
            if arguments.bool("apply") ?? false { plan = try store.applyLanguageSort(plan, root: root) }
            return try encode(plan)

        case "refresh_auto_tags":
            try await store.refreshAutoTags()
            let assigned = try store.repositoryTagIDs()
            let names = Dictionary(uniqueKeysWithValues: try store.repositories().map { ($0.id, $0.name) })
            return try encode(Dictionary(uniqueKeysWithValues: try store.tags().filter(\.isAutomatic).map { tag in
                (tag.name, assigned.filter { $0.value.contains(tag.id) }.keys.compactMap { names[$0] }.sorted())
            }))

        case "prune_merged_branches":
            return try await pruneMergedBranches(arguments)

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

        case "list_columns", "add_column", "update_column", "delete_column":
            return try runColumnTool(name, arguments)

        case "get_graph", "link_cards", "unlink_cards":
            return try runGraphTool(name, arguments)

        case "list_tags", "create_tag", "tag_project", "untag_project":
            return try runTagTool(name, arguments)

        case "list_shared_notes", "read_shared_note", "write_shared_note", "delete_shared_note":
            return try runSharedNoteTool(name, arguments)

        case "list_references", "add_reference", "update_reference", "delete_reference", "sync_reference_issues":
            return try await runReferenceTool(name, arguments)

        case "find_derived_data", "delete_derived_data":
            return try await runDerivedDataTool(name, arguments)

        case "remove_project", "list_ignored_paths", "unignore_path",
             "list_locations", "add_location", "remove_location", "move_location":
            return try runProjectTool(name, arguments)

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

    /// `prune_merged_branches`: lists merged branches, deletes them with `delete: true`.
    private func pruneMergedBranches(_ arguments: Arguments) async throws -> String {
        var reports = try await store.mergedBranchReports(
            project: arguments.string("project"),
            fetch: arguments.bool("fetch") ?? false,
            includeRemote: arguments.bool("include_remote") ?? false
        )
        if arguments.bool("delete") ?? false {
            let names = arguments.stringArray("branches")
            reports = reports.map { MergedBranches.delete($0, names: names.isEmpty ? nil : Set(names)) }
        }
        if reports.isEmpty { return "No local repository has merged branches." }
        return try encode(reports)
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
            project: result.repository.map { ProjectSummary($0, counts: counts[$0.id] ?? [:]) }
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

    func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

}

// MARK: - Argument parsing

struct Arguments {
    private let values: [String: Value]

    init(_ values: [String: Value]) { self.values = values }

    func string(_ key: String) -> String? { values[key]?.stringValue }

    /// True if the key is present, even with a null value.
    func has(_ key: String) -> Bool { values[key] != nil }

    func int(_ key: String) -> Int64? {
        switch values[key] {
        case .int(let value): Int64(value)
        case .double(let value) where value.rounded() == value: Int64(exactly: value)
        case .string(let text): Int64(text)
        default: nil
        }
    }

    func stringArray(_ key: String) -> [String] { values[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }

    func bool(_ key: String) -> Bool? {
        switch values[key] {
        case .bool(let value): value
        case .string(let text): Bool(text.lowercased())
        default: nil
        }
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

    /// A column key; whether that column exists is checked by the store, which names the known ones.
    func status(_ key: String) throws -> CardStatus? {
        string(key).map(CardStatus.init(rawValue:))
    }

    func linkKind(_ key: String) throws -> CardLinkKind? {
        guard let raw = string(key) else { return nil }
        guard let kind = CardLinkKind(rawValue: raw) else {
            let allowed = CardLinkKind.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid link kind '\(raw)'. Allowed: \(allowed).")
        }
        return kind
    }

    func color(_ key: String) throws -> ColumnColor? {
        guard let raw = string(key) else { return nil }
        guard let color = ColumnColor(rawValue: raw) else {
            let allowed = ColumnColor.allCases.map(\.rawValue).joined(separator: ", ")
            throw CockpitError.invalidInput("Invalid color '\(raw)'. Allowed: \(allowed).")
        }
        return color
    }
}

// MARK: - JSON values

extension Value {
    /// Converts the JSON-like literals of the tool catalog (dictionaries, arrays, strings,
    /// numbers, booleans) into an SDK value.
    init(json: Any) {
        switch json {
        case let value as Value: self = value
        case let value as Bool: self = .bool(value)
        case let value as Int: self = .int(value)
        case let value as Double: self = .double(value)
        case let value as String: self = .string(value)
        case let value as [Any]: self = .array(value.map(Value.init(json:)))
        case let value as [String: Any]: self = .object(value.mapValues(Value.init(json:)))
        default: self = .null
        }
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
    /// True if the folder at `localPath` no longer exists; left out otherwise.
    let missing: Bool?

    init(_ project: RepositoryWrapper, counts: [CardStatus: Int], favorite: Bool? = nil) {
        id = project.id
        name = project.name
        localPath = project.localPath
        githubFullName = project.githubFullName
        cardCounts = Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) })
        self.favorite = favorite
        missing = project.isMissing ? true : nil
    }
}

/// One column of a board with its cards, in board order.
struct ColumnCards: Encodable {
    let key: CardStatus
    let title: String
    let cards: [Card]
}

struct ProjectBoard: Encodable {
    let project: ProjectSummary
    let tags: [ProjectTag]
    let notes: String
    /// Left to right.
    let columns: [ColumnCards]
    /// The agents column, newest first, without content (use read_agent_entry).
    let agents: [AgentEntrySummary]
    /// Full text of the newest handoff: where the last session left off.
    let latestHandoff: AgentEntry?
    /// Open external references (list_references has the settled ones, too).
    let references: [ProjectReference]
    /// Titles of the notes that apply to every project (use read_shared_note).
    let sharedNotes: [SharedNoteSummary]

    init(
        _ project: RepositoryWrapper, columns: [BoardColumn], cards: [Card], agentEntries: [AgentEntry],
        latestHandoff: AgentEntry?, favorite: Bool, tags: [ProjectTag], references: [ProjectReference],
        sharedNotes: [SharedNote]
    ) {
        let grouped = Dictionary(grouping: cards, by: \.status)
        self.project = ProjectSummary(project, counts: grouped.mapValues(\.count), favorite: favorite)
        self.tags = tags
        notes = project.notes
        self.columns = columns.map { ColumnCards(key: $0.key, title: $0.title, cards: grouped[$0.key] ?? []) }
        agents = agentEntries.map(AgentEntrySummary.init)
        self.latestHandoff = latestHandoff
        self.references = references
        self.sharedNotes = sharedNotes.map(SharedNoteSummary.init)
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
    let sharedNotes: [SharedNoteSummary]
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
    /// Nil for an ignored clone.
    let project: ProjectSummary?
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
                content), the full latest handoff, the open references and the titles of the notes shared by all projects. Call this first when you start working on a project.
                """,
            properties: ["project": projectProperty],
            required: ["project"],
            readOnly: true
        ),
        Tool(
            name: "add_card",
            title: "Add card",
            description: """
                Adds a card to a project's kanban board. A '#word' in the title or body tags the card (and with it \
                the project) and creates the tag if it is new; write spaces as hyphens (#game-boy). Not read as \
                tags: numbers (#12), code, URLs and color values.
                """,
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
            description: "Changes a card's title, body and/or column. Moving a card that is linked to a GitHub issue into or out of 'done' closes or reopens the issue. '#word' in the text sets the card's tags, as in add_card.",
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
            name: "import_issues",
            title: "Import open GitHub issues",
            description: """
                Loads the open issues of the project's GitHub repository (no pull requests) as cards into the \
                'issues' column, linked to their issue. Issues that already have a card are skipped.
                """,
            properties: ["project": projectProperty],
            required: ["project"]
        ),
        Tool(
            name: "search",
            title: "Search",
            description: """
                Searches project names, paths, GitHub names, tags, card titles and bodies, project notes and shared notes. \
                Start the query with '#' to search tags only (e.g. '#swift'): the projects and cards that carry them.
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
            name: "sort_repositories_by_language",
            title: "Sort repositories by language",
            description: """
                Sorts local clones into one folder per main language: <root>/Swift/, <root>/Python/, … (main \
                language by bytes, like GitHub; an existing folder in root is reused regardless of case). Boards, \
                notes and tags follow. Without 'apply' it only returns the plan (status move, already_sorted, \
                unknown_language, conflict); with 'apply: true' it moves the repositories marked 'move'.
                """,
            properties: [
                "root": ["type": "string", "description": "Folder that gets the language folders (~ allowed). Must exist."],
                "from": ["type": "string", "description": "Sort the repositories inside this folder. Defaults to root."],
                "projects": [
                    "type": "array", "items": ["type": "string"],
                    "description": "Sort only these projects (id, owner/repo, path or name) instead of 'from'."
                ],
                "apply": ["type": "boolean", "description": "Move the repositories. Defaults to false (plan only)."]
            ],
            required: ["root"],
            destructive: true
        ),
        Tool(
            name: "refresh_auto_tags",
            title: "Refresh automatic tags",
            description: """
                Updates the automatic tags from the commit activity of the local branches: Latest (commit in the \
                last 7 days), Today's Favorite (top 3 by your commits today), Week's Favorite (top 5 by your \
                commits in 7 days), Stale (no commit for 180 days). Returns the projects per tag.
                """,
            properties: [:],
            required: []
        ),
        Tool(
            name: "prune_merged_branches",
            title: "Clean up merged branches",
            description: """
                Finds local branches that are already in the main branch (origin/HEAD, main or master): merged \
                normally or with "Squash and merge". The checked-out branch and main/master/develop are never \
                touched. Without 'delete' it only lists them; with 'delete: true' it deletes them locally. \
                With 'include_remote: true' merged branches on origin are listed and deleted too (git push \
                origin --delete): the remote twin of a local branch (as 'remote_ref', only if it is merged \
                itself) and remote-only branches (is_local false, name 'origin/<branch>'). Without 'project' \
                it checks every local repository.
                """,
            properties: [
                "project": ["type": "string", "description": "Only this project (id, owner/repo, path or name)."],
                "fetch": ["type": "boolean", "description": "git fetch --prune first, so merges on GitHub are known. Defaults to false."],
                "delete": ["type": "boolean", "description": "Delete the merged branches. Defaults to false (list only)."],
                "include_remote": [
                    "type": "boolean",
                    "description": "Also list and delete merged branches on origin. Defaults to false (local only)."
                ],
                "branches": [
                    "type": "array", "items": ["type": "string"],
                    "description": "With 'delete': only these branch names as listed ('origin/<branch>' for remote-only ones). Defaults to all merged branches."
                ]
            ],
            required: [],
            destructive: true
        ),
        Tool(
            name: "project_stats",
            title: "Project statistics",
            description: """
                Code statistics of a local repository: language shares (by bytes, like GitHub), lines of code per \
                language split into code/comment/blank, largest files, TODO/FIXME/HACK comments, git summary \
                (commits, contributors, uncommitted changes) and optionally the line count over the git history and \
                hotspots (files ranked by commits × lines of code, a hint at architecture problems).
                """,
            properties: [
                "project": ["type": "string", "description": "Project id or name. Alternatively pass 'path'."],
                "path": ["type": "string", "description": "Folder to analyse (~ allowed), if it is not a project."],
                "include_history": ["type": "boolean", "description": "Walk the git history for growth data and hotspots. Defaults to false."]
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
            name: "list_columns",
            title: "List board columns",
            description: "Lists the board's columns left to right (shared by every project): key, title, color.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "add_column",
            title: "Add board column",
            description: """
                Adds a column to every project's board. Its key is derived from the title (e.g. 'Release Notes' → \
                release_notes) and stays when the column is renamed.
                """,
            properties: [
                "title": ["type": "string"],
                "color": colorProperty,
                "index": ["type": "integer", "description": "Position from the left (0 = first). Defaults to the end."]
            ],
            required: ["title"]
        ),
        Tool(
            name: "update_column",
            title: "Update board column",
            description: "Renames, recolors and/or moves a column. Its key stays.",
            properties: [
                "column": columnProperty,
                "title": ["type": "string"],
                "color": colorProperty,
                "index": ["type": "integer", "description": "New position from the left (0 = first)."]
            ],
            required: ["column"]
        ),
        Tool(
            name: "delete_column",
            title: "Delete board column",
            description: """
                Deletes an empty column. issues, todo and done are built in and cannot be deleted; a column that \
                still holds cards in any project is refused.
                """,
            properties: ["column": columnProperty],
            required: ["column"],
            destructive: true
        ),
        Tool(
            name: "get_graph",
            title: "Get project graph",
            description: """
                The open work as a graph. Nodes: projects, open cards (every column but done), tags and open external references. Edges: \
                belongs_to (card → project), tagged (project or card → tag), mentions (card or project notes → card or \
                project they name; evidence is the matched text), depends_on (project → project its Swift \
                package depends on; evidence is the file), linked (explicit card link; link_kind, link_id), references (project or card → page). \
                With 'project' only its neighborhood within 'depth' steps. Projects that only share tags and have \
                no open cards are left out unless include_idle is true.
                """,
            properties: [
                "project": ["type": "string", "description": "Only the neighborhood of this project (id, owner/repo, path or name)."],
                "depth": ["type": "integer", "description": "With 'project': steps from it, edges followed both ways. Defaults to 2."],
                "include_automatic_tags": [
                    "type": "boolean",
                    "description": "Include Latest, Today's/Week's Favorite and Stale. Defaults to false."
                ],
                "include_idle": [
                    "type": "boolean",
                    "description": "Include projects without open cards that nothing names, links or depends on. Defaults to false."
                ]
            ],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "link_cards",
            title: "Link card",
            description: """
                Links a card to another card or to a project, also of another project, so the graph shows the \
                connection. Give either 'target_card_id' or 'target_project'. Linking the same pair with the same \
                kind again returns the existing link.
                """,
            properties: [
                "card_id": ["type": "integer", "description": "The card the link starts at."],
                "target_card_id": ["type": "integer", "description": "The card it points to."],
                "target_project": ["type": "string", "description": "The project it points to (id, owner/repo, path or name)."],
                "kind": [
                    "type": "string",
                    "enum": CardLinkKind.allCases.map(\.rawValue),
                    "description": "relates (default), blocks (the target has to wait for the card) or part_of."
                ]
            ],
            required: ["card_id"]
        ),
        Tool(
            name: "unlink_cards",
            title: "Remove card link",
            description: "Removes a link made with link_cards. get_graph lists links as 'linked' edges with their link_id.",
            properties: ["link_id": ["type": "integer"]],
            required: ["link_id"],
            destructive: true
        ),
        Tool(
            name: "list_tags",
            title: "List tags",
            description: """
                Lists all tags with color, whether Git Cockpit assigns them itself (automatic), and the number of \
                projects and cards that carry them.
                """,
            properties: [:],
            required: [],
            readOnly: true
        ),
        Tool(
            name: "create_tag",
            title: "Create tag",
            description: "Creates a tag. Fails if there is one with this name (case doesn't matter).",
            properties: [
                "name": ["type": "string"],
                "color": ["type": "string", "description": "#RRGGBB. Defaults to a color no other tag uses."]
            ],
            required: ["name"]
        ),
        Tool(
            name: "tag_project",
            title: "Tag project",
            description: """
                Assigns tags to a project and keeps its other tags. Tags that don't exist yet are created. To tag a \
                card, write '#word' into its title or body. Returns the project's tags.
                """,
            properties: ["project": projectProperty, "tags": tagNamesProperty],
            required: ["project", "tags"]
        ),
        Tool(
            name: "untag_project",
            title: "Remove tags from project",
            description: """
                Takes tags off a project and keeps the others; the tags themselves stay. A tag that comes from one of \
                its cards (from_cards) disappears only with the '#word' in the card. Returns the project's tags.
                """,
            properties: ["project": projectProperty, "tags": tagNamesProperty],
            required: ["project", "tags"]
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
    ] + sharedNoteTools + referenceTools + derivedDataTools + projectTools }

    private static var columnProperty: [String: Any] { [
        "type": "string",
        "description": "Column key as list_columns returns it, e.g. 'publishing'."
    ] }
    private static var colorProperty: [String: Any] { [
        "type": "string",
        "enum": ColumnColor.allCases.map(\.rawValue),
        "description": "Column tint."
    ] }

    private static var tagNamesProperty: [String: Any] { [
        "type": "array", "items": ["type": "string"],
        "description": "Tag names, e.g. ['Swift', 'Game Boy']."
    ] }

    private static var agentKindProperty: [String: Any] { [
        "type": "string",
        "enum": AgentEntryKind.allCases.map(\.rawValue),
        "description": "handoff (default on create), plan, status, report or note."
    ] }
}

// MARK: - Graph tools

extension MCPServer {
    /// get_graph, link_cards and unlink_cards.
    fileprivate func runGraphTool(_ name: String, _ arguments: Arguments) throws -> String {
        switch name {
        case "get_graph":
            let options = ProjectGraphOptions(
                includeAutomaticTags: arguments.bool("include_automatic_tags") ?? false,
                includeIdleRepositories: arguments.bool("include_idle") ?? false
            )
            var graph = try store.projectGraph(options: options)
            if let reference = arguments.string("project") {
                let project = try store.findRepository(reference)
                let depth = Int(arguments.int("depth") ?? 2)
                guard depth >= 0 else { throw CockpitError.invalidInput("'depth' must not be negative.") }
                let id = ProjectGraph.repositoryNodeID(project.id)
                if graph.node(id) == nil {
                    // An idle project is not in the default graph; take it from the full one.
                    var full = options
                    full.includeIdleRepositories = true
                    graph = try store.projectGraph(options: full)
                }
                graph = graph.neighborhood(of: id, depth: depth)
            }
            return try encode(graph)

        case "link_cards":
            let targetProject = try arguments.string("target_project").map { try store.findRepository($0).id }
            let link = try store.addCardLink(
                from: try arguments.requiredInt("card_id"),
                toCard: arguments.int("target_card_id"),
                toRepository: targetProject,
                kind: try arguments.linkKind("kind") ?? .relates
            )
            return try encode(link)

        case "unlink_cards":
            let id = try arguments.requiredInt("link_id")
            try store.deleteCardLink(id: id)
            return "Deleted link #\(id)."

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }
}

// MARK: - Column tools

extension MCPServer {
    /// list_columns, add_column, update_column and delete_column.
    fileprivate func runColumnTool(_ name: String, _ arguments: Arguments) throws -> String {
        switch name {
        case "list_columns":
            return try encode(try store.columns())

        case "add_column":
            return try encode(try store.addColumn(
                title: try arguments.requiredString("title"),
                color: try arguments.color("color") ?? .gray,
                at: arguments.int("index").map(Int.init)
            ))

        case "update_column":
            let key = CardStatus(rawValue: try arguments.requiredString("column"))
            var column = try store.updateColumn(key, title: arguments.string("title"), color: try arguments.color("color"))
            if let index = arguments.int("index") {
                try store.moveColumn(key, to: Int(index))
                column = try store.column(key)
            }
            return try encode(column)

        case "delete_column":
            let key = CardStatus(rawValue: try arguments.requiredString("column"))
            let title = try store.column(key).title
            try store.deleteColumn(key)
            return "Deleted column '\(title)'."

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }
}

// MARK: - Tag tools

/// A tag as a project shows it.
struct ProjectTag: Encodable {
    let name: String
    /// Assigned to the project itself.
    let assigned: Bool
    /// Named by at least one of its cards.
    let fromCards: Bool
}

private struct TagSummary: Encodable {
    let id: Int64
    let name: String
    let color: String
    let automatic: Bool
    let projects: Int
    let cards: Int
}

extension MCPServer {
    fileprivate func projectTags(_ projectID: Int64) throws -> [ProjectTag] {
        let assigned = Set(try store.assignedTagIDs()[projectID] ?? [])
        let fromCards = Set(try store.cardTagIDs(repositoryID: projectID).values.joined())
        return try store.tags().filter { assigned.contains($0.id) || fromCards.contains($0.id) }.map {
            ProjectTag(name: $0.name, assigned: assigned.contains($0.id), fromCards: fromCards.contains($0.id))
        }
    }

    /// list_tags, create_tag, tag_project and untag_project.
    fileprivate func runTagTool(_ name: String, _ arguments: Arguments) throws -> String {
        switch name {
        case "list_tags":
            let projects = try store.repositoryTagIDs().values
            let cards = try store.cardTagIDs().values
            return try encode(try store.tags().map { tag in
                TagSummary(
                    id: tag.id, name: tag.name,
                    color: TagColor(red: tag.red, green: tag.green, blue: tag.blue).hex,
                    automatic: tag.isAutomatic,
                    projects: projects.count { $0.contains(tag.id) },
                    cards: cards.count { $0.contains(tag.id) }
                )
            })

        case "create_tag":
            let name = try arguments.requiredString("name")
            if let existing = try store.tag(named: name) { throw CockpitError.duplicate("tag '\(existing.name)'") }
            guard let hex = arguments.string("color") else { return try encode(try store.createTag(name: name)) }
            guard let color = TagColor(hex: hex) else {
                throw CockpitError.invalidInput("Invalid color '\(hex)'. Use #RRGGBB.")
            }
            return try encode(try store.createTag(name: name, red: color.red, green: color.green, blue: color.blue))

        case "tag_project", "untag_project":
            let project = try store.findRepository(try arguments.requiredString("project"))
            let names = arguments.stringArray("tags")
            guard !names.isEmpty else { throw CockpitError.invalidInput("Missing argument 'tags'.") }
            if name == "tag_project" {
                try store.addTags(names, toRepository: project.id)
            } else {
                try store.removeTags(names, fromRepository: project.id)
            }
            return try encode(try projectTags(project.id))

        default:
            throw CockpitError.invalidInput("Unknown tool \(name)")
        }
    }
}
