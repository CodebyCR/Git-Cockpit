---
name: gitcockpit
description: Work with Git Cockpit, the user's repository manager with a kanban board per project. Use when the user mentions Git Cockpit, its board, backlog, cards, handoffs or agents column, asks to pick up or continue work on a project ("take the first cards from the backlog", "continue where the last session stopped"), wants a handoff written for the next session, asks how projects, issues and cards are connected (graph, dependencies, background of an issue), or wants duplicate clones of a repository found or cleaned up.
---

# Git Cockpit

Git Cockpit keeps every local clone and GitHub repository as a **project** with notes, a kanban
board and an **agents column** for files agents leave behind (handoffs, plans, status, reports).
The board's columns are shared by all projects and are data, not fixed: built in are `issues`,
`backlog`, `todo`, `in_progress`, `publishing` and `done`, and `list_columns`, `add_column`,
`update_column` and `delete_column` manage them. Put release work that happens outside the code —
store listings, screenshots, review forms, store settings — into `publishing`. `issues`, `todo` and
`done` carry behavior and cannot be deleted; a column with cards cannot be deleted either. The app, the `gitcockpit` CLI and the MCP server share one
SQLite database, so anything written here shows up in the app right away.

Use the MCP server `gitcockpit` (tools `mcp__gitcockpit__*`). If it is not connected, the same data is
reachable via the CLI: `gitcockpit list | agents <project> | agents show <id> | duplicates [<project>] | search`.
Run `gitcockpit help` for everything else.

Projects are referenced by id, `owner/repo`, local path or name. For the current repository, the
working directory path works.

## Start of a session: pick up where the last one stopped

1. `get_project` with the repository path. Read `latest_handoff` first. It is the previous session's
   note on what is done, what is open and what comes next. Open older entries in `agents` with
   `read_agent_entry` only when they matter.
2. Take the requested cards. "The first N from the backlog" means the lowest `position` values in
   `backlog`. Move a card to `in_progress` with `update_card` when you start on it.
3. Card bodies are written by the user, often in German and in note form. Read them as intent, not as
   a spec, and ask when a card is genuinely ambiguous.

## While working

- Before larger changes, write a `plan` entry with `write_agent_entry` (`card_id`, `agent`, `session`).
- Keep **one** `status` entry current: create it once, then update it with `entry_id` instead of
  adding new ones.
- When a card is finished, move it to `done` (this closes a linked GitHub issue). Don't move cards to
  `done` that are only partly finished; say what is missing in the handoff.
- New findings that are out of scope become new `backlog` cards (`add_card`), not silent extra work.

## End of a session: handoff

Always write a `handoff` entry before stopping (`write_agent_entry`, kind `handoff`, Markdown):

```markdown
## Done
What changed: files, commits, branch, PR.
## Open
What is unfinished or failing, with the exact error.
## Next steps
Ordered list the next session can start with.
## Pitfalls
What cost time; decisions that must not be undone.
```

Set `agent` (e.g. "Claude Code") and `session` (session id or link), and link `card_id` if the work
belongs to one card. For several cards, write one handoff for the session and name the cards in it.

## Duplicate clones

`find_duplicates` (optionally with `project`) groups clones of the same upstream and decides for you:

- `recommended_keep`: project id of the clone to keep (board data first, then local work, then the
  newest commit).
- per clone, `safe_to_remove` is true only if deleting the folder loses nothing: no uncommitted changes,
  no unpushed commits on any branch, no stashes, no cards, notes or agent entries. `blockers` lists
  what would be lost.
- `advice`: one-line summary.

Never delete a clone whose `safe_to_remove` is not true, and never delete anything without the
user's explicit OK. Show a table first (path, branch, last commit, safe, blockers). Move the
trash-bound folder to the Trash rather than `rm -rf`. Git Cockpit drops the empty project on its next
scan.

## Favorites

Every database has a built-in favorites tag (it can be renamed, not deleted). `set_favorite` adds or
removes a project, and `list_projects` with `favorites_only` lists them.

## Removing projects and managing locations

`list_projects` marks projects whose folder is gone with `missing: true`. `remove_project` removes a project:
`files: "keep"` leaves the clone and ignores it in scans (`list_ignored_paths`, `unignore_path`),
`files: "trash"` moves it to the Trash. It is refused while the project has content or the clone has work that
exists nowhere else; tell the user the reasons and use `force` only after they agreed.

`list_locations`, `add_location` and `remove_location` manage the scanned folders. `move_location` moves a
whole folder on disk and keeps the boards of all projects in it; ask first.

## DerivedData

`find_derived_data` lists Xcode's build folders with size, project and `is_orphan` (the project no longer
exists). Show the user what you would delete and ask first; `delete_derived_data` then moves the given `paths`
to the Trash. Leave folders with `in_use_by` alone unless the user says otherwise.

## References

`get_project` returns the project's open `references`: forum posts, issues and pull requests in other
repositories, reference projects, documentation. When the work waits for such a page or builds on it, record it
with `add_reference` and say in `note` why it matters; link the card with `card_id`. `update_reference` with
`open: false` settles it. `sync_reference_issues` does that for GitHub issues that were closed.

## Shared notes

`get_project` also returns `shared_notes`: titles of notes that apply to every project, such as test devices,
simulators, VMs, shared containers, CI limits and conventions. Read the relevant ones with `read_shared_note`
before you ask the user about their setup. When you learn a fact of that kind, put it there with
`write_shared_note` (read the note first; `content` replaces the text). Never store passwords or tokens, only
where they are kept.

## Tags

Write `#word` in a card's title or body to tag the card; its project then shows the tag too. The tag is
created if it is new, so look at `list_tags` first and reuse one: `#game-boy` is the tag "Game Boy", and case
doesn't matter. Taking the word out removes the tag from the card. Put anything that starts with `#` but is no
tag (`#include`, `#Preview`) in backticks. `#12` is an issue or card, never a tag.

`tag_project` and `untag_project` change the tags assigned to a project itself and keep the others.
`search` with `#word` finds the projects and cards that carry a tag.

## Automatic tags

Besides favorites, every database has four built-in tags Git Cockpit assigns itself from the commit
activity of the local branches: Latest (commit in the last 7 days), Today's Favorite (top 3 by your
commits today), Week's Favorite (top 5 by your commits in 7 days) and Stale (no commit for 180 days).
They cannot be set by hand; `refresh_auto_tags` recomputes them.

## Project graph: background and connections

`get_graph` returns the open work as a graph: projects, open cards (every column but `done`) and tags.
Its edges are:

- `belongs_to`: card → its project
- `tagged`: project or card → tag
- `mentions`: card or project notes → the card or project the text names. `evidence` holds the
  matched text, e.g. `#12`, `card 179`, owner/repo, an issue URL or a project name.
- `depends_on`: project → a project its Swift package depends on. `evidence` holds the file.
- `linked`: explicit card links with `link_kind` and `link_id`.
- `references`: project or card → an open external page. Projects that refer to the same page share the node.

Before you work on a card, call it with `project` (default `depth` 2). It shows which other projects,
issues and cards the work touches, e.g. a package another app depends on, or a card that blocks this
one. `#12` counts only inside its own project; write "card 179" to point at another project's card.

`link_cards` records a connection the text does not show: `relates`, `blocks` (the target has to wait
for the card) or `part_of`. Give either `target_card_id` or `target_project`. `unlink_cards` removes a link
by its `link_id`.

## Housekeeping

- `prune_merged_branches` lists local branches already in the main branch (also squash merges).
  With `include_remote: true` it also lists merged branches on origin. It deletes only with
  `delete: true`; ask the user first and show the list, especially before deleting on the remote.
- `sort_repositories_by_language` plans moving clones into `<root>/<Language>/`; it moves only with
  `apply: true`. Show the plan and ask before applying.

## MCP prompts

The server also offers the workflows above as prompts: `start_work`, `handoff`,
`clean_up_duplicates` (in Claude Code: `/mcp__gitcockpit__start_work` etc.).
