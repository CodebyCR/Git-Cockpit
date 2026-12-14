//
//  MCPServer+Prompts.swift
//  GitCockpitMCP
//
//  MCP prompts: ready-made workflows for agents (in Claude Code they show up as
//  /mcp__gitcockpit__start_work etc.). They tell the agent which tools to call in which order,
//  so sessions hand over through the board instead of memory files.
//

import Foundation
import GitCockpitCore

extension MCPServer {
    struct Prompt {
        struct Argument {
            let name: String
            let description: String
            var required = false
        }

        let name: String
        let title: String
        let description: String
        let arguments: [Argument]
        let text: ([String: String]) -> String

        var definition: [String: Any] {
            [
                "name": name,
                "title": title,
                "description": description,
                "arguments": arguments.map { ["name": $0.name, "description": $0.description, "required": $0.required] }
            ]
        }
    }

    func getPrompt(_ params: [String: Any]) -> Result<[String: Any], RPCError> {
        guard let name = params["name"] as? String else {
            return .failure(RPCError(code: -32602, message: "Missing prompt name"))
        }
        guard let prompt = Self.prompts.first(where: { $0.name == name }) else {
            return .failure(RPCError(code: -32602, message: "Unknown prompt: \(name)"))
        }
        let values = (params["arguments"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        if let missing = prompt.arguments.first(where: { $0.required && (values[$0.name] ?? "").isEmpty }) {
            return .failure(RPCError(code: -32602, message: "Missing argument '\(missing.name)'"))
        }
        return .success([
            "description": prompt.description,
            "messages": [["role": "user", "content": ["type": "text", "text": prompt.text(values)]]]
        ])
    }

    static var prompts: [Prompt] { [
        Prompt(
            name: "start_work",
            title: "Start work on a project",
            description: "Pick up a project where the last session left off: latest handoff, board, next cards.",
            arguments: [
                .init(name: "project", description: "Project id, owner/repo, local path or name.", required: true),
                .init(name: "count", description: "How many cards to take from the top of the backlog/todo (default 1).")
            ]
        ) { values in
            let project = values["project"] ?? ""
            let count = values["count"].flatMap(Int.init) ?? 1
            return """
            Work on the Git Cockpit project "\(project)".

            1. Call get_project for "\(project)". Read `latest_handoff` first: it is where the previous session \
            stopped. Read older entries in `agents` with read_agent_entry only if they matter.
            2. Take the first \(count) card(s) from `todo`, otherwise from `backlog` (lowest position first). \
            Move each one to `in_progress` with update_card when you start on it.
            3. Write a `plan` entry with write_agent_entry (link `card_id`, set `agent` and `session`) before \
            larger changes, and keep one `status` entry current by updating it via `entry_id`.
            4. When a card is done, move it to `done` (this closes a linked GitHub issue).
            5. Before you stop, run the `handoff` workflow: write a `handoff` entry for the next session.
            """
        },
        Prompt(
            name: "handoff",
            title: "Write a handoff",
            description: "Leave a handoff in the project's agents column so the next session or a human can continue.",
            arguments: [
                .init(name: "project", description: "Project id, owner/repo, local path or name.", required: true),
                .init(name: "card_id", description: "Card the work belongs to.")
            ]
        ) { values in
            let project = values["project"] ?? ""
            let card = values["card_id"].map { " Link it to card \($0) (`card_id`)." } ?? " Link it to the card you worked on, if any."
            return """
            Write a handoff for the Git Cockpit project "\(project)" with write_agent_entry \
            (kind `handoff`, format `markdown`, `agent` = your name, `session` = your session id or link).\(card)

            Use these sections, short and concrete:
            ## Done
            What changed (files, commits, branch, PR).
            ## Open
            What is unfinished or failing, with the exact error.
            ## Next steps
            Ordered list the next session can start with.
            ## Pitfalls
            Things that cost time and decisions that must not be undone.

            Then move the cards you worked on to their real state with update_card (`done` only if finished) \
            and update your `status` entry, if you kept one, to say the session ended.
            """
        },
        Prompt(
            name: "clean_up_duplicates",
            title: "Clean up duplicate clones",
            description: "Find repositories cloned more than once and propose which clones can go.",
            arguments: [
                .init(name: "project", description: "Only the clones of this project (optional).")
            ]
        ) { values in
            let scope = values["project"].map { "of \"\($0)\" (pass it as `project`)" } ?? "of all projects"
            return """
            Clean up duplicate clones \(scope) in Git Cockpit.

            1. Call find_duplicates. For each group, `recommended_keep` is the clone to keep and `advice` sums it up.
            2. A clone may only be deleted if `safe_to_remove` is true. Otherwise list its `blockers` and say how \
            to resolve them (commit, push, or move cards/notes/agent entries to the kept project with \
            update_card/set_project_notes).
            3. Show the user a table: upstream, clone path, branch, last commit, safe to remove, blockers.
            4. Delete nothing without the user's explicit OK. If they agree, delete the folder (e.g. `trash <path>` \
            or move it to the Trash); Git Cockpit drops empty projects of vanished clones on its next scan.
            """
        }
    ] }
}
