# GitCockpitCore

Shared core of Git Cockpit, used by the macOS app and by the `gitcockpit-mcp` CLI.

- **SQLite database** (system `SQLite3`, no dependencies), WAL mode so the app and the CLI can use it at the same time.
  Default location: `~/Library/Application Support/GitCockpit/cockpit.sqlite` (override with `GITCOCKPIT_DB`).
- **`CockpitStore`**: the data API (search paths, tags incl. the built-in favorites tag, projects (`RepositoryWrapper`),
  notes, kanban cards and the agents column).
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
gitcockpit move <project> <folder> [--name <new>] # move and/or rename a clone; board, notes and tags follow
gitcockpit duplicates [project]                   # clones of the same upstream: state, which to keep, which can go
gitcockpit duplicates --json                      # same as JSON (add --no-git to skip the git calls)
gitcockpit prune-branches [project]               # local branches already merged; --remote adds origin, --delete removes them
gitcockpit sort-by-language <root>                # plan for one folder per language; --apply moves the clones
gitcockpit auto-tags                              # update the automatic tags (Latest, Stale, …)
gitcockpit agents <project>                       # the agents column: handoffs, plans, status, reports
gitcockpit agents show <id>                       # one entry with its content
gitcockpit remove <project> --keep-files|--trash  # remove a project; a kept folder is ignored by scans
gitcockpit ignored [--remove <path>]              # clones that scans skip
gitcockpit locations [add|remove|move …]          # folders that are scanned
gitcockpit derived-data [--delete <path>...]      # DerivedData folders with size; --delete moves them to the Trash
gitcockpit references <project>                   # external pages: forum posts, issues elsewhere, docs
gitcockpit notes [show <id>]                      # notes shared by all projects
gitcockpit favorite <project> [--off]             # add to / remove from the favorites
gitcockpit stats [path|project] [--history]       # languages, lines of code, TODOs (Project-Info), --json for all data
gitcockpit search coffee                          # projects, cards and notes
gitcockpit graph [project] [--depth 2] [--json]   # open work as a graph: mentions, package dependencies, card links
gitcockpit list [filter] [--json]
gitcockpit mcp                                    # MCP server, same as gitcockpit-mcp
```

A path becomes a location in the app unless an existing location already contains it.
The app notices the change and rescans.
Folders with build output and dependency checkouts (`SourcePackages`, Xcode derived data,
`node_modules`, `Pods`, `Carthage`, `.build`, …) are skipped.

`duplicates` groups clones by their `origin` remote (`https`, `ssh` and `git@host:` URLs are treated alike)
and shows branch, HEAD commit, last commit, ahead/behind of the tracking branch and uncommitted changes.
It recommends the clone to keep (board data first, then local work, then the newest commit) and marks
clones as safe to remove only if deleting them loses nothing: no uncommitted changes, no unpushed commits
on any branch, no branch whose remote branch is missing or deleted, no stashes, no cards, notes or
agent entries.

## Agents column

Every board has a column for agents next to the card columns. Agents store files there through the
MCP server, e.g. a **handoff** at the end of a session (done / open / next steps / pitfalls), a **plan**,
a **status** they keep current, or a **report**. Entries are Markdown, JSON or text, can be linked
to a card and carry the agent's name and session link. `get_project` returns the latest handoff in
full, so the next session (or a human in the app) continues where the last one stopped.

## Tags

A project has tags assigned to it and shows those of its cards as well. A card gets its tags from the
`#words` in its title and body when it is saved, in the app as well as through `add_card` and `update_card`:
`#performance` creates the tag if there is none, `#game-boy` finds the tag "Game Boy". Take the word out
and the tag leaves the card, and the project once no other card names it. Numbers (`#12`), headings, code,
URLs and color values are no tags, and imported GitHub issues are not read.

## Register the MCP server

Claude Code, in one step:

```sh
scripts/install-claude.sh
```

builds both tools in release mode, installs them to `~/.local/bin` (`PREFIX=…` to change), registers
the server for all projects (`claude mcp add --scope user gitcockpit -- ~/.local/bin/gitcockpit-mcp`)
and installs the skill `Skills/gitcockpit/SKILL.md` to `~/.claude/skills/gitcockpit`. The skill tells
agents how to pick up work from the board, keep a status, write handoffs and clean up duplicates.
Run the script again after pulling changes.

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
| `list_projects` | All projects with card counts (optional `query` filter, `favorites_only`) |
| `get_project` | Notes and cards of a project, grouped by column |
| `add_card` | New card, in any column (see `list_columns`) |
| `update_card` | Change title/body/column/position. Moving a linked card into or out of `done` closes or reopens the issue |
| `delete_card` | Delete a card (the issue stays) |
| `set_project_notes` | Replace or append project notes |
| `create_issue_from_card` | Create a GitHub issue from a card and link it |
| `sync_issue_status` | Pull the issue state from GitHub: closed issues move the card to `done`, reopened issues move it to `todo` |
| `import_issues` | Load the open GitHub issues that have no card yet into the `issues` column |
| `list_columns` | The board's columns, left to right (shared by every project) |
| `add_column` | Add a column to every board |
| `update_column` | Rename, recolor or move a column; its key stays |
| `delete_column` | Delete an empty column (`issues`, `todo` and `done` are protected) |
| `search` | Search project names, paths, GitHub names, cards and notes |
| `find_duplicates` | Repositories cloned more than once (optionally for one `project`): git state per clone, `diverged`, `recommended_keep`, `safe_to_remove` + `blockers`, `advice` |
| `add_repository` | Register a local repository or a folder with repositories |
| `move_repository` | Move a local clone into another folder and/or rename it (`name`); the project follows and its GitHub repository is read again from `origin` |
| `sort_repositories_by_language` | Plan moving clones into one folder per main language; moves them only with `apply` |
| `prune_merged_branches` | List local branches already in the main branch, with `include_remote` also merged branches on origin; deletes them only with `delete` |
| `get_graph` | The open work as a graph (projects, open cards, tags) with edges for membership, tags, mentions in text, Swift package dependencies and card links; with `project` only its neighborhood (`depth`) |
| `link_cards` | Link a card to another card or a project, also across projects (`relates`, `blocks`: the target waits for the card, `part_of`) |
| `unlink_cards` | Remove a card link (`link_id` from `get_graph`) |
| `write_agent_entry` | Store a handoff, plan, status, report or note in the agents column (or update one via `entry_id`) |
| `list_agent_entries` | The agents column of a project, optionally filtered by kind or card |
| `read_agent_entry` | One entry with its full content |
| `delete_agent_entry` | Remove an entry |
| `remove_project` | Remove a project; `files: keep` ignores the clone from now on, `trash` moves it to the Trash. Needs `force` if something would be lost |
| `list_ignored_paths` / `unignore_path` | Clones that scans skip / stop ignoring one |
| `list_locations` / `add_location` / `remove_location` | The folders that are scanned for repositories |
| `move_location` | Move a location's folder on disk with all its projects |
| `find_derived_data` | Xcode's DerivedData folders with size, project and whether that still exists |
| `delete_derived_data` | Move such folders to the Trash (`trash: false` deletes them) |
| `list_references` | External pages of a project: forum posts, issues elsewhere, documentation (`open_only`) |
| `add_reference` | Add a page with a note, optionally linked to a card; kind and title follow from the URL |
| `update_reference` | Change title, kind, note, card or status (`open`) |
| `delete_reference` | Delete a reference |
| `sync_reference_issues` | Read the state of referenced GitHub issues and pull requests; closed ones are settled |
| `list_shared_notes` | The notes that apply to all projects (titles, `include_content` for the text) |
| `read_shared_note` | One shared note with its content |
| `write_shared_note` | Create a shared note or change one (`note_id`) |
| `delete_shared_note` | Delete a shared note |
| `list_tags` | All tags with color and how many projects and cards carry them |
| `create_tag` | Create a tag (`color` as `#RRGGBB`, otherwise one no other tag uses) |
| `tag_project` / `untag_project` | Add tags to a project or take them off, without touching its other tags |
| `set_favorite` | Add a project to the favorites (built-in tag) or remove it |
| `refresh_auto_tags` | Recompute the automatic tags from the commit activity |
| `project_stats` | Language shares, lines per language (code/comment/blank), largest files, TODOs, git summary and optional growth history and hotspots (via [Project-Info](https://github.com/CodebyCR/Project-Info)) |

Projects can be referenced by id, `owner/repo`, local path or name.

### Prompts

| Prompt | Workflow |
| --- | --- |
| `start_work` | Read the latest handoff and the board, take the next card(s), keep plan/status entries |
| `handoff` | Write a handoff (done / open / next steps / pitfalls) and update the cards |
| `clean_up_duplicates` | Go through `find_duplicates` and propose which clones can be removed |

### GitHub token

The CLI uses `$GITHUB_TOKEN` if set, otherwise the token the app stored in the keychain
(service `com.CodebyCR.GitCockpit.github`). On first access macOS may ask whether
`gitcockpit-mcp` may read that keychain item.
