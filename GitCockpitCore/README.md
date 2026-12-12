# GitCockpitCore

Shared core of Git Cockpit, used by the macOS app and by the `gitcockpit-mcp` CLI.

- **SQLite database** (system `SQLite3`, no dependencies), WAL mode so the app and the CLI can use it at the same time.
  Default location: `~/Library/Application Support/GitCockpit/cockpit.sqlite` (override with `GITCOCKPIT_DB`).
- **`CockpitStore`**: the data API (search paths, tags, projects (`RepositoryWrapper`), notes, kanban cards).
- **`IssueSyncService`**: turns cards into GitHub issues and keeps their open/closed state in sync with the "done" column.
- **`GitHubAPIClient`**: GitHub REST client and OAuth device flow.
- **`gitcockpit`**: command line interface (add and clone repositories, find duplicate clones, search).
- **`gitcockpit-mcp`**: Model Context Protocol server (stdio) on top of `CockpitStore`.

## Build & test

```sh
swift build -c release   # → .build/release/gitcockpit and .build/release/gitcockpit-mcp
swift test
```

## Command line

```sh
gitcockpit add ~/Code/my-app ~/Projects         # a repository or a folder with repositories
gitcockpit clone owner/repo --into ~/Code         # git clone, then add (also full URLs)
gitcockpit duplicates                             # repositories cloned more than once, with the state of each clone
gitcockpit duplicates --json                      # same as JSON (add --no-git to skip the git calls)
gitcockpit stats [path|project] [--history]       # languages, lines of code, TODOs (Project-Info), --json for all data
gitcockpit search coffee                          # projects, cards and notes
gitcockpit list [filter] [--json]
gitcockpit mcp                                    # MCP server, same as gitcockpit-mcp
```

A path becomes a location in the app unless an existing location already contains it.
The app picks up the change within two seconds and rescans.
Folders with build output and dependency checkouts (`SourcePackages`, Xcode derived data,
`node_modules`, `Pods`, `Carthage`, `.build`, …) are skipped.

`duplicates` groups clones by their `origin` remote (`https`, `ssh` and `git@host:` URLs are treated alike)
and shows branch, HEAD commit, last commit, ahead/behind of the tracking branch and uncommitted changes.

## Register the MCP server

Claude Code:

```sh
claude mcp add gitcockpit -- "$PWD/.build/release/gitcockpit-mcp"
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "gitcockpit": { "command": "/absolute/path/to/gitcockpit-mcp" }
  }
}
```

### Tools

| Tool | Purpose |
| --- | --- |
| `list_projects` | All projects with card counts (optional `query` filter) |
| `get_project` | Notes and cards of a project, grouped by column |
| `add_card` | New card (`backlog`, `todo`, `in_progress`, `done`) |
| `update_card` | Change title/body/column/position. Moving a linked card into or out of `done` closes or reopens the issue |
| `delete_card` | Delete a card (the issue stays) |
| `set_project_notes` | Replace or append project notes |
| `create_issue_from_card` | Create a GitHub issue from a card and link it |
| `sync_issue_status` | Pull the issue state from GitHub: closed issues move the card to `done`, reopened issues move it to `todo` |
| `search` | Search project names, paths, GitHub names, cards and notes |
| `find_duplicates` | Repositories cloned more than once, with branch/commit/ahead/behind/uncommitted state per clone and a `diverged` flag |
| `add_repository` | Register a local repository or a folder with repositories |
| `project_stats` | Language shares, lines per language (code/comment/blank), largest files, TODOs, git summary and optional growth history (via Project-Info, `~/Code/Project-Info`) |

Projects can be referenced by id, `owner/repo`, local path or name.

### GitHub token

The CLI uses `$GITHUB_TOKEN` if set, otherwise the token the app stored in the keychain
(service `com.CodebyCR.GitCockpit.github`). On first access macOS may ask whether
`gitcockpit-mcp` may read that keychain item.
