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
        """,
        // v3: the "GitHub Issues" column (status 'issues') for open issues loaded from GitHub.
        // SQLite cannot change a CHECK constraint, so the table is rebuilt (see `rebuildsTables`).
        """
        CREATE TABLE card_new (
            id             INTEGER PRIMARY KEY,
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            title          TEXT NOT NULL,
            body           TEXT NOT NULL DEFAULT '',
            status         TEXT NOT NULL CHECK (status IN ('issues', 'backlog', 'todo', 'in_progress', 'done')),
            position       REAL NOT NULL,
            issue_number   INTEGER,
            issue_url      TEXT,
            issue_state    TEXT CHECK (issue_state IN ('open', 'closed')),
            created_at     REAL NOT NULL,
            updated_at     REAL NOT NULL
        );

        INSERT INTO card_new (
            id, repository_id, title, body, status, position, issue_number, issue_url, issue_state,
            created_at, updated_at
        )
        SELECT id, repository_id, title, body, status, position, issue_number, issue_url, issue_state,
               created_at, updated_at
        FROM card;

        DROP TABLE card;
        ALTER TABLE card_new RENAME TO card;
        CREATE INDEX card_board ON card (repository_id, status, position);
        """,
        // v4: board columns become data. `board_column` holds them (shared by every board), seeded with
        // the built-in ones plus "Publishing"; `card.status` references a column's key instead of a
        // CHECK list, so adding a column never needs a migration again. Rebuilt like v3.
        """
        CREATE TABLE board_column (
            key       TEXT PRIMARY KEY,
            title     TEXT NOT NULL,
            color     TEXT NOT NULL,
            position  REAL NOT NULL
        );

        INSERT INTO board_column (key, title, color, position) VALUES
            ('issues', 'GitHub Issues', 'purple', 0),
            ('backlog', 'Backlog', 'gray', 1),
            ('todo', 'To Do', 'blue', 2),
            ('in_progress', 'In Progress', 'orange', 3),
            ('publishing', 'Publishing', 'pink', 4),
            ('done', 'Done', 'green', 5);

        CREATE TABLE card_new (
            id             INTEGER PRIMARY KEY,
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            title          TEXT NOT NULL,
            body           TEXT NOT NULL DEFAULT '',
            status         TEXT NOT NULL REFERENCES board_column(key),
            position       REAL NOT NULL,
            issue_number   INTEGER,
            issue_url      TEXT,
            issue_state    TEXT CHECK (issue_state IN ('open', 'closed')),
            created_at     REAL NOT NULL,
            updated_at     REAL NOT NULL
        );

        INSERT INTO card_new (
            id, repository_id, title, body, status, position, issue_number, issue_url, issue_state,
            created_at, updated_at
        )
        SELECT id, repository_id, title, body, status, position, issue_number, issue_url, issue_state,
               created_at, updated_at
        FROM card;

        DROP TABLE card;
        ALTER TABLE card_new RENAME TO card;
        CREATE INDEX card_board ON card (repository_id, status, position);
        """,
        // v5: explicit links from a card to another card or to a project, possibly of another project
        // ("relates to", "blocks", "part of"). They are edges of the project graph. A table rebuild of
        // `card` must keep them (see `rebuildsTables`).
        """
        CREATE TABLE card_link (
            id                    INTEGER PRIMARY KEY,
            card_id               INTEGER NOT NULL REFERENCES card(id) ON DELETE CASCADE,
            target_card_id        INTEGER REFERENCES card(id) ON DELETE CASCADE,
            target_repository_id  INTEGER REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            kind                  TEXT NOT NULL CHECK (kind IN ('relates', 'blocks', 'part_of')),
            created_at            REAL NOT NULL,
            CHECK ((target_card_id IS NULL) != (target_repository_id IS NULL)),
            CHECK (target_card_id IS NULL OR target_card_id != card_id)
        );

        CREATE UNIQUE INDEX card_link_unique
            ON card_link (card_id, IFNULL(target_card_id, 0), IFNULL(target_repository_id, 0), kind);
        CREATE INDEX card_link_target_card ON card_link (target_card_id);
        CREATE INDEX card_link_target_repository ON card_link (target_repository_id);
        """,
        // v6: tags of cards, from the `#words` in their text. `project_tag` is what a project shows: its
        // own tags and those of its cards. Only the two tables are written. A later migration that rebuilds
        // `card` has to drop the view first and create it again.
        """
        CREATE TABLE card_tag (
            card_id  INTEGER NOT NULL REFERENCES card(id) ON DELETE CASCADE,
            tag_id   INTEGER NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
            PRIMARY KEY (card_id, tag_id)
        );

        CREATE INDEX card_tag_tag ON card_tag (tag_id);

        CREATE VIEW project_tag AS
            SELECT repository_id, tag_id FROM repository_tag
            UNION
            SELECT card.repository_id, card_tag.tag_id
            FROM card_tag JOIN card ON card.id = card_tag.card_id;
        """,
        // v7: notes that apply to all projects.
        """
        CREATE TABLE shared_note (
            id          INTEGER PRIMARY KEY,
            title       TEXT NOT NULL,
            content     TEXT NOT NULL DEFAULT '',
            created_at  REAL NOT NULL,
            updated_at  REAL NOT NULL
        );
        """,
        // v8: external pages of a project (forum posts, issues of other repositories, documentation).
        """
        CREATE TABLE project_reference (
            id             INTEGER PRIMARY KEY,
            repository_id  INTEGER NOT NULL REFERENCES repository_wrapper(id) ON DELETE CASCADE,
            card_id        INTEGER REFERENCES card(id) ON DELETE SET NULL,
            url            TEXT NOT NULL,
            title          TEXT NOT NULL,
            kind           TEXT NOT NULL,
            note           TEXT NOT NULL DEFAULT '',
            is_open        INTEGER NOT NULL DEFAULT 1,
            remote_state   TEXT CHECK (remote_state IN ('open', 'closed')),
            created_at     REAL NOT NULL,
            updated_at     REAL NOT NULL,
            UNIQUE (repository_id, url)
        );

        CREATE INDEX project_reference_card ON project_reference (card_id);
        """,
        // v9: clones that scans skip (their project was removed, the folder kept).
        """
        CREATE TABLE ignored_path (
            id          INTEGER PRIMARY KEY,
            path        TEXT NOT NULL UNIQUE,
            created_at  REAL NOT NULL
        );
        """
    ]

    /// Migrations (by index) that rebuild a table other tables point at. They run with foreign keys off,
    /// the procedure SQLite documents: otherwise `DROP TABLE card` would clear `agent_entry.card_id`.
    static let rebuildsTables: Set<Int> = [2, 3]

    static func migrate(_ database: SQLiteDatabase) throws {
        let current = try database.userVersion
        for (index, sql) in migrations.enumerated() where index >= current {
            let rebuild = rebuildsTables.contains(index)
            // Only takes effect outside a transaction.
            if rebuild { try database.execute("PRAGMA foreign_keys = OFF;") }
            defer { if rebuild { try? database.execute("PRAGMA foreign_keys = ON;") } }

            try database.transaction {
                // Another process (app, CLI, MCP server) may have migrated in the meantime.
                guard try database.userVersion == index else { return }
                try database.execute(sql)
                if rebuild, !(try database.query("PRAGMA foreign_key_check;").isEmpty) {
                    throw SQLiteError.migration("Migration \(index + 1) left broken foreign keys.")
                }
                try database.execute("PRAGMA user_version = \(index + 1);")
            }
        }
    }
}
