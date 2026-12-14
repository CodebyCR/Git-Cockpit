//
//  CockpitStore+Agents.swift
//  GitCockpitCore
//
//  The agents column of a project's board: handoff notes, plans, intermediate states and reports
//  that agents (Claude Code via the MCP server) leave, so a later session or a human can continue.
//

import Foundation

extension CockpitStore {
    /// Entries of a project, newest first. `kind` and `cardID` narrow the list.
    public func agentEntries(repositoryID: Int64, kind: AgentEntryKind? = nil, cardID: Int64? = nil, limit: Int = 100) throws -> [AgentEntry] {
        var sql = "SELECT * FROM agent_entry WHERE repository_id = ?"
        var arguments: [any SQLiteConvertible] = [repositoryID]
        if let kind {
            sql += " AND kind = ?"
            arguments.append(kind.rawValue)
        }
        if let cardID {
            sql += " AND card_id = ?"
            arguments.append(cardID)
        }
        sql += " ORDER BY updated_at DESC, id DESC LIMIT ?;"
        arguments.append(limit)
        return try database.query(sql, arguments).map(Self.agentEntry)
    }

    public func agentEntry(id: Int64) throws -> AgentEntry {
        guard let entry = try database.query("SELECT * FROM agent_entry WHERE id = ?;", [id]).first.map(Self.agentEntry) else {
            throw CockpitError.notFound("agent entry #\(id)")
        }
        return entry
    }

    /// The most recent handoff of a project: where the last session left off.
    public func latestHandoff(repositoryID: Int64) throws -> AgentEntry? {
        try agentEntries(repositoryID: repositoryID, kind: .handoff, limit: 1).first
    }

    /// Number of agent entries per project id.
    public func agentEntryCounts() throws -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for row in try database.query("SELECT repository_id, COUNT(*) AS n FROM agent_entry GROUP BY repository_id;") {
            result[row.int64("repository_id")!] = Int(row.int64("n")!)
        }
        return result
    }

    @discardableResult
    public func addAgentEntry(
        repositoryID: Int64,
        kind: AgentEntryKind,
        title: String,
        content: String,
        format: AgentEntryFormat = .markdown,
        cardID: Int64? = nil,
        agent: String? = nil,
        session: String? = nil
    ) throws -> AgentEntry {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CockpitError.invalidInput("Title must not be empty.") }
        try Self.validate(content, format: format)

        return try database.transaction {
            guard try repository(id: repositoryID) != nil else { throw CockpitError.notFound("project #\(repositoryID)") }
            if let cardID {
                let card = try card(id: cardID)
                guard card.repositoryID == repositoryID else {
                    throw CockpitError.invalidInput("Card #\(cardID) belongs to another project.")
                }
            }
            let now = Date.now
            let id = try database.insert(
                """
                INSERT INTO agent_entry (repository_id, card_id, kind, title, content, format, agent, session, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                [repositoryID, cardID, kind.rawValue, title, content, format.rawValue,
                 Self.nonEmpty(agent), Self.nonEmpty(session), now, now]
            )
            return try agentEntry(id: id)
        }
    }

    /// Changes the given fields; nil leaves a field as it is. `cardID: .some(nil)` unlinks the card.
    @discardableResult
    public func updateAgentEntry(
        id: Int64,
        kind: AgentEntryKind? = nil,
        title: String? = nil,
        content: String? = nil,
        format: AgentEntryFormat? = nil,
        cardID: Int64?? = nil,
        agent: String? = nil,
        session: String? = nil
    ) throws -> AgentEntry {
        try database.transaction {
            var entry = try agentEntry(id: id)
            if let kind { entry.kind = kind }
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CockpitError.invalidInput("Title must not be empty.") }
                entry.title = trimmed
            }
            if let content { entry.content = content }
            if let format { entry.format = format }
            try Self.validate(entry.content, format: entry.format)
            if let cardID {
                if let cardID, try card(id: cardID).repositoryID != entry.repositoryID {
                    throw CockpitError.invalidInput("Card #\(cardID) belongs to another project.")
                }
                entry.cardID = cardID
            }
            if let agent { entry.agent = Self.nonEmpty(agent) }
            if let session { entry.session = Self.nonEmpty(session) }

            try database.run(
                """
                UPDATE agent_entry SET kind = ?, title = ?, content = ?, format = ?, card_id = ?, agent = ?, session = ?, updated_at = ?
                WHERE id = ?;
                """,
                [entry.kind.rawValue, entry.title, entry.content, entry.format.rawValue, entry.cardID,
                 entry.agent, entry.session, Date.now, id]
            )
            return try agentEntry(id: id)
        }
    }

    public func deleteAgentEntry(id: Int64) throws {
        let changed = try database.run("DELETE FROM agent_entry WHERE id = ?;", [id])
        guard changed > 0 else { throw CockpitError.notFound("agent entry #\(id)") }
    }

    // MARK: Private

    private static func validate(_ content: String, format: AgentEntryFormat) throws {
        guard format == .json, !content.isEmpty else { return }
        guard (try? JSONSerialization.jsonObject(with: Data(content.utf8), options: [.fragmentsAllowed])) != nil else {
            throw CockpitError.invalidInput("Content is not valid JSON (format 'json').")
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func agentEntry(_ row: SQLiteRow) -> AgentEntry {
        AgentEntry(
            id: row.int64("id")!,
            repositoryID: row.int64("repository_id")!,
            cardID: row.int64("card_id"),
            kind: row.string("kind").flatMap(AgentEntryKind.init(rawValue:)) ?? .note,
            title: row.string("title")!,
            content: row.string("content") ?? "",
            format: row.string("format").flatMap(AgentEntryFormat.init(rawValue:)) ?? .markdown,
            agent: row.string("agent"),
            session: row.string("session"),
            createdAt: row.date("created_at") ?? .distantPast,
            updatedAt: row.date("updated_at") ?? .distantPast
        )
    }
}
