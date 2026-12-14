//
//  Schema.swift
//  GitCockpitCore
//

import Foundation

/// Ordered migrations; `PRAGMA user_version` stores how many have been applied.
enum Schema {
    static let migrations: [String] = [
        // v1
        """
        CREATE TABLE search_path (
            id          INTEGER PRIMARY KEY,
            path        TEXT NOT NULL UNIQUE,
            created_at  REAL NOT NULL
        );

        CREATE TABLE tag (
            id      INTEGER PRIMARY KEY,
            name    TEXT NOT NULL UNIQUE COLLATE NOCASE,
            red     REAL NOT NULL,
            green   REAL NOT NULL,
            blue    REAL NOT NULL
        );

        -- One "project": a local clone and/or a GitHub repository.
        -- Several clones of the same GitHub repository each get their own project,
        -- so github_full_name is indexed but not unique.
        CREATE TABLE repository_wrapper (
            id                INTEGER PRIMARY KEY,
            name              TEXT NOT NULL,
            local_path        TEXT UNIQUE,
            github_full_name  TEXT COLLATE NOCASE,
            notes             TEXT NOT NULL DEFAULT '',
            created_at        REAL NOT NULL,
            updated_at        REAL NOT NULL
        );

        CREATE TABLE repository_tag (
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            tag_id         INTEGER NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
            PRIMARY KEY (repository_id, tag_id)
        );

        CREATE TABLE card (
            id             INTEGER PRIMARY KEY,
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            title          TEXT NOT NULL,
            body           TEXT NOT NULL DEFAULT '',
            status         TEXT NOT NULL CHECK (status IN ('backlog', 'todo', 'in_progress', 'done')),
            position       REAL NOT NULL,
            issue_number   INTEGER,
            issue_url      TEXT,
            issue_state    TEXT CHECK (issue_state IN ('open', 'closed')),
            created_at     REAL NOT NULL,
            updated_at     REAL NOT NULL
        );

        CREATE INDEX card_board ON card (repository_id, status, position);
        CREATE INDEX repository_github ON repository_wrapper (github_full_name);
        """,
        // v2: built-in tags (favorites) and the agents column of the board.
        """
        -- Marks tags the app relies on (e.g. 'favorite'). Such tags can be renamed, not deleted.
        ALTER TABLE tag ADD COLUMN system_key TEXT;
        CREATE UNIQUE INDEX tag_system_key ON tag (system_key) WHERE system_key IS NOT NULL;

        -- Files agents (e.g. Claude Code via MCP) leave on a project's board: handoff notes,
        -- plans, intermediate states, reports. A later session or a human picks up from there.
        CREATE TABLE agent_entry (
            id             INTEGER PRIMARY KEY,
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            card_id        INTEGER REFERENCES card(id) ON DELETE SET NULL,
            kind           TEXT NOT NULL CHECK (kind IN ('handoff', 'plan', 'status', 'report', 'note')),
            title          TEXT NOT NULL,
            content        TEXT NOT NULL DEFAULT '',
            format         TEXT NOT NULL DEFAULT 'markdown' CHECK (format IN ('markdown', 'json', 'text')),
            agent          TEXT,
            session        TEXT,
            created_at     REAL NOT NULL,
            updated_at     REAL NOT NULL
        );

        CREATE INDEX agent_entry_project ON agent_entry (repository_id, updated_at);
        """
    ]

    static func migrate(_ database: SQLiteDatabase) throws {
        let current = try database.userVersion
        for (index, sql) in migrations.enumerated() where index >= current {
            try database.transaction {
                try database.execute(sql)
                try database.execute("PRAGMA user_version = \(index + 1);")
            }
        }
    }
}
