//
//  ProjectGraph.swift
//  GitCockpitCore
//
//  The open work of all projects as a network: projects, their open cards and their tags, joined by
//  membership, tags, mentions in text, package dependencies and explicit card links. Built by
//  `CockpitStore.projectGraph(options:)`; shown by the app's graph view and returned by the MCP tool
//  `get_graph`.
//

import Foundation

public struct ProjectGraph: Codable, Hashable, Sendable {
    public enum NodeKind: String, Codable, Sendable, CaseIterable {
        case repository, card, tag, reference
    }

    public struct Color: Codable, Hashable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double
    }

    public struct Node: Codable, Hashable, Sendable, Identifiable {
        /// `repository:<id>`, `card:<id>`, `tag:<id>` or `reference:<id>`.
        public var id: String
        public var kind: NodeKind
        /// Project name, card title, tag name or title of the reference.
        public var title: String
        /// The project itself, or the project a card belongs to.
        public var repositoryID: Int64?
        public var cardID: Int64?
        public var tagID: Int64?
        /// Projects: owner/repo on GitHub.
        public var githubFullName: String?
        /// Cards: the column key, e.g. `backlog`.
        public var status: CardStatus?
        /// Cards: the linked GitHub issue.
        public var issueURL: URL?
        /// Tags: their color.
        public var color: Color?
        /// Tags: assigned by Git Cockpit from the commit activity (Latest, Stale, …).
        public var automatic: Bool?
        /// References: the page.
        public var url: URL?
    }

    public enum EdgeKind: String, Codable, Sendable, CaseIterable {
        /// card → its project
        case belongsTo = "belongs_to"
        /// project or card → tag. A project also has the tags of its cards.
        case tagged
        /// card or project (notes) → the card or project its text names
        case mentions
        /// project → project its Swift package depends on
        case dependsOn = "depends_on"
        /// card → card or project, an explicit `CardLink`
        case linked
        /// project or card → an external page (`ProjectReference`)
        case references
    }

    public struct Edge: Codable, Hashable, Sendable, Identifiable {
        public var source: String
        public var target: String
        public var kind: EdgeKind
        /// `linked`: how the cards relate.
        public var linkKind: CardLinkKind?
        /// `linked`: the link's id, to remove it again (`deleteCardLink`).
        public var linkID: Int64?
        /// `mentions`: the text that matched, e.g. `#179`; `depends_on`: the file it came from.
        public var evidence: String?

        public var id: String {
            "\(kind.rawValue):\(source)>\(target)" + (linkKind.map { ":\($0.rawValue)" } ?? "")
        }
    }

    public var nodes: [Node]
    public var edges: [Edge]

    public init(nodes: [Node] = [], edges: [Edge] = []) {
        self.nodes = nodes
        self.edges = edges
    }

    public static func repositoryNodeID(_ id: Int64) -> String { "repository:\(id)" }
    public static func cardNodeID(_ id: Int64) -> String { "card:\(id)" }
    public static func tagNodeID(_ id: Int64) -> String { "tag:\(id)" }

    public static func referenceNodeID(_ id: Int64) -> String { "reference:\(id)" }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// The part of the graph within `depth` steps of `nodeID`, edges followed in both directions.
    /// Depth 2 from a project reaches its cards and tags, and what those cards name or the tags join.
    public func neighborhood(of nodeID: String, depth: Int) -> ProjectGraph {
        var adjacent: [String: Set<String>] = [:]
        for edge in edges {
            adjacent[edge.source, default: []].insert(edge.target)
            adjacent[edge.target, default: []].insert(edge.source)
        }
        var reached: Set<String> = nodes.contains { $0.id == nodeID } ? [nodeID] : []
        var frontier = reached
        for _ in 0..<max(depth, 0) where !frontier.isEmpty {
            let next = Set(frontier.flatMap { adjacent[$0] ?? [] }).subtracting(reached)
            reached.formUnion(next)
            frontier = next
        }
        return ProjectGraph(
            nodes: nodes.filter { reached.contains($0.id) },
            edges: edges.filter { reached.contains($0.source) && reached.contains($0.target) }
        )
    }
}

/// What `CockpitStore.projectGraph(options:)` puts in.
public struct ProjectGraphOptions: Sendable, Hashable {
    /// Tags Git Cockpit assigns itself (Latest, Today's/Week's Favorite, Stale). They join many
    /// projects for reasons that say little about the work, so they are left out by default.
    public var includeAutomaticTags = false
    /// Projects without open cards that nothing names, links or depends on (joined only by tags).
    public var includeIdleRepositories = false
    /// Reads `Package.swift` / `Package.resolved` of the local clones for `depends_on` edges.
    public var readDependencies = true

    public init(includeAutomaticTags: Bool = false, includeIdleRepositories: Bool = false, readDependencies: Bool = true) {
        self.includeAutomaticTags = includeAutomaticTags
        self.includeIdleRepositories = includeIdleRepositories
        self.readDependencies = readDependencies
    }
}
