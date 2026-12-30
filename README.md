<p align="center">
  <img src="git_cockpit_icon.svg" alt="Git Cockpit icon" width="96" height="96">
</p>

<h1 align="center">Git Cockpit</h1>

<p align="center"><em>A dashboard for all your git repos.</em></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6-FA7343?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-blue.svg" alt="Apache 2.0 license"></a>
  <img src="https://img.shields.io/github/stars/CodebyCR/Git-Cockpit.svg" alt="GitHub stars">
</p>

Git Cockpit is a native macOS app that finds the git repositories on your Mac and gives each one a
kanban board, notes and statistics. A command line tool and an MCP server work on the same data, so
coding agents such as Claude Code can pick up cards and leave their handoffs on the board.

![The library with all repositories](docs/library.png)

![The kanban board of a project](docs/board.png)

## Features

- **Library:** scans the folders you choose and shows every repository with branch, remote, tags and
  open cards. Also lists your GitHub repositories, cloned or not.
- **Boards:** one kanban board per project. Columns can be added, renamed, recolored and moved.
- **GitHub issues:** load open issues as cards, or turn cards into issues. Moving a card to "Done"
  closes its issue, moving it out reopens it.
- **Agents column:** handoffs, plans, status and reports that agents store through the MCP server.
- **Remove projects:** keep the folder (it is ignored from then on, see Settings → Projects) or move it to the Trash.
  An ignored folder that you move in Finder shows up again at its new place.
- **DerivedData:** finds Xcode's build folders, also those of projects that are long gone, and moves them to the Trash.
- **References:** the forum posts, issues of other repositories and pages a project waits for or builds on,
  with a note and a status. Linked GitHub issues update theirs on their own.
- **Shared notes:** what applies to every project, e.g. test devices, services or conventions, in one place.
- **Graph:** the open work as a network in 3D: projects, open cards and tags, joined by mentions,
  package dependencies and links between cards. For all projects, or for one and its surroundings.
- **Insights:** languages, lines of code, growth, largest files, hotspots (large files that change often), contributors and TODOs of a clone.
- **Search and tags:** search across projects, cards and notes, or by `#tag`. Write `#word` in a card to
  tag it and its project. Favorites and activity
  tags such as "Latest" and "Stale" are built in.
- **Tidying up:** find duplicate clones and which of them can be deleted safely, delete merged
  branches (locally, and on origin if you want), sort repositories into one folder per language.
- **Languages:** English and German, in Settings › General.

## Getting started

There is no prebuilt download yet. You need macOS 15 and Xcode 27 or later.

1. Clone the repository and open `Git Cockpit.xcodeproj`.
2. Select your own team under *Signing & Capabilities* of the "Git Cockpit" target.
3. Run the "Git Cockpit" scheme and add the folders where your projects live.

To see your GitHub repositories and work with issues, sign in with a personal access token. It is
stored in the macOS keychain.

### Command line and MCP server

```sh
GitCockpitCore/scripts/install-claude.sh
```

builds `gitcockpit` and `gitcockpit-mcp`, installs them to `~/.local/bin`, and registers the server
and a skill with Claude Code. Use `--no-claude` for the binaries only, and run it again after pulling
changes. All commands and tools are described in the
[GitCockpitCore README](GitCockpitCore/README.md).

## Your data

Boards, notes and tags live in a SQLite database on your Mac, not in this repository or in your
projects: `~/Library/Application Support/GitCockpit/cockpit.sqlite`. The app creates it on first
launch and does not sync it between computers.

- **Another database:** set the environment variable `GITCOCKPIT_DB` to a different path, for example
  to try out a branch without touching your own boards.
- **Backup:** quit the app and copy `cockpit.sqlite` together with its `-wal` and `-shm` files if they
  exist. Recent changes may only be in the `-wal` file.

## Development

| Folder | Content |
| --- | --- |
| `GitCockpit/` | The SwiftUI app |
| `GitCockpitCore/` | Swift package: database, git and GitHub access, command line tool, MCP server |
| `GitCockpitTests/` | Tests of the app |

Run the app's tests with ⌘U in Xcode; they use a database of their own. The package has its own tests:

```sh
cd GitCockpitCore && swift test
```

Compiler warnings fail the build. New texts in the app need a German translation in
`Localizable.xcstrings`; a test checks that.

## Contributing

Contributors are welcome ❤️ Open an [issue](https://github.com/CodebyCR/Git-Cockpit/issues) or send a
pull request.

## License

[Apache License 2.0](LICENSE)
