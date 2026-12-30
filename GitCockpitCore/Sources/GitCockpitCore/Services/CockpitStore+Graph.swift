//
//  CockpitStore+Graph.swift
//  GitCockpitCore
//
//  Builds the project graph (`ProjectGraph`) from the database and the local clones.
//

import Foundation

extension CockpitStore {
    /// The open work of every project as a graph. Cards in `done` are left out; so are projects
    /// that have no open cards and that nothing names, links or depends on, unless
    /// `options.includeIdleRepositories` is set.
    public func projectGraph(options: ProjectGraphOptions = ProjectGraphOptions()) throws -> ProjectGraph {
        let (repositories, cards, tags, repositoryTags, cardTags, links, references) = try database.read {
            (
                try self.repositories(),
                try database.query("SELECT * FROM card ORDER BY repository_id, position, id;").map(Self.card),
                try self.tags(),
                try repositoryTagIDs(),
                try cardTagIDs(),
                try cardLinks(),
                try self.references()
            )
        }
        let openCards = cards.filter { $0.status != .done }
        let openCardIDs = Set(openCards.map(\.id))
        let repositoryIDs = Set(repositories.map(\.id))

        var graph = GraphBuilder()
        for project in repositories {
            graph.add(ProjectGraph.Node(
                id: ProjectGraph.repositoryNodeID(project.id), kind: .repository, title: project.name,
                repositoryID: project.id, githubFullName: project.githubFullName
            ))
        }
        for card in openCards {
            let id = ProjectGraph.cardNodeID(card.id)
            graph.add(ProjectGraph.Node(
                id: id, kind: .card, title: card.title, repositoryID: card.repositoryID, cardID: card.id,
                status: card.status, issueURL: card.issueURL
            ))
            graph.add(edge: id, ProjectGraph.repositoryNodeID(card.repositoryID), .belongsTo)
        }

        // Mentions in open cards and in project notes. A mentioned card counts only while it is open.
        let index = MentionIndex(repositories: repositories, cards: cards)
        func addMentions(_ text: String, from source: MentionIndex.Source, node: String) {
            for mention in index.mentions(in: text, from: source) {
                switch mention.target {
                case .card(let id) where openCardIDs.contains(id):
                    graph.add(edge: node, ProjectGraph.cardNodeID(id), .mentions, evidence: mention.evidence)
                case .repository(let id):
                    graph.add(edge: node, ProjectGraph.repositoryNodeID(id), .mentions, evidence: mention.evidence)
                case .card:
                    break
                }
            }
        }
        for card in openCards {
            addMentions(card.title + "\n" + card.body, from: .card(card), node: ProjectGraph.cardNodeID(card.id))
        }
        for project in repositories where !project.notes.isEmpty {
            addMentions(project.notes, from: .repository(project.id), node: ProjectGraph.repositoryNodeID(project.id))
        }

        if options.readDependencies {
            addDependencies(to: &graph, repositories: repositories)
        }

        for link in links where openCardIDs.contains(link.cardID) {
            let target: String
            if let card = link.targetCardID {
                guard openCardIDs.contains(card) else { continue }
                target = ProjectGraph.cardNodeID(card)
            } else if let project = link.targetRepositoryID, repositoryIDs.contains(project) {
                target = ProjectGraph.repositoryNodeID(project)
            } else {
                continue
            }
            graph.add(edge: ProjectGraph.cardNodeID(link.cardID), target, .linked, linkKind: link.kind, linkID: link.id)
        }

        // Settled references are left out, like cards in `done`. The same page in several projects is one node.
        let openReferences = references.filter(\.isOpen).sorted { $0.id < $1.id }
        for group in Dictionary(grouping: openReferences, by: \.url).values {
            let id = ProjectGraph.referenceNodeID(group[0].id)
            graph.add(ProjectGraph.Node(id: id, kind: .reference, title: group[0].title, url: group[0].url))
            for reference in group {
                graph.add(edge: ProjectGraph.repositoryNodeID(reference.repositoryID), id, .references)
                if let card = reference.cardID, openCardIDs.contains(card) {
                    graph.add(edge: ProjectGraph.cardNodeID(card), id, .references)
                }
            }
        }

        if !options.includeIdleRepositories {
            // A project stays if it has open cards or takes part in a mention, dependency or link.
            var active = Set(openCards.map { ProjectGraph.repositoryNodeID($0.repositoryID) })
            for edge in graph.edges.values where edge.kind != .belongsTo {
                active.insert(edge.source)
                active.insert(edge.target)
            }
            graph.removeNodes { $0.kind == .repository && !active.contains($0.id) }
        }

        let tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        let tagged = repositoryTags.map { (ProjectGraph.repositoryNodeID($0.key), $0.value) }
            + cardTags.map { (ProjectGraph.cardNodeID($0.key), $0.value) }
        for (owner, tagIDs) in tagged where graph.nodes[owner] != nil {
            for tagID in tagIDs {
                guard let tag = tagsByID[tagID], options.includeAutomaticTags || !tag.isAutomatic else { continue }
                let id = ProjectGraph.tagNodeID(tag.id)
                if graph.nodes[id] == nil {
                    graph.add(ProjectGraph.Node(
                        id: id, kind: .tag, title: tag.name, tagID: tag.id,
                        color: ProjectGraph.Color(red: tag.red, green: tag.green, blue: tag.blue),
                        automatic: tag.isAutomatic
                    ))
                }
                graph.add(edge: owner, id, .tagged)
            }
        }
        return graph.build()
    }

    /// `depends_on` edges from the Swift packages of every local clone to the projects they name.
    private func addDependencies(to graph: inout GraphBuilder, repositories: [RepositoryWrapper]) {
        let byFullName = MentionIndex.canonicalProjects(repositories)
        let clones: [(id: Int64, path: String)] = repositories.compactMap { project in
            project.localPath.map { (project.id, URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path) }
        }
        for clone in clones where FileManager.default.fileExists(atPath: clone.path) {
            for reference in PackageDependencies.references(at: clone.path) {
                let target: Int64?
                switch reference.location {
                case .github(let fullName):
                    target = byFullName[fullName.lowercased()]
                case .path(let path):
                    // The clone that contains the package, the deepest one if clones are nested.
                    target = clones
                        .filter { path == $0.path || path.hasPrefix($0.path + "/") }
                        .max { $0.path.count < $1.path.count }?.id
                }
                guard let target, target != clone.id else { continue }
                graph.add(
                    edge: ProjectGraph.repositoryNodeID(clone.id), ProjectGraph.repositoryNodeID(target), .dependsOn,
                    evidence: reference.file
                )
            }
        }
    }
}

/// Collects nodes and edges without duplicates and returns them in a stable order.
private struct GraphBuilder {
    var nodes: [String: ProjectGraph.Node] = [:]
    var edges: [String: ProjectGraph.Edge] = [:]

    mutating func add(_ node: ProjectGraph.Node) {
        nodes[node.id] = node
    }

    mutating func add(
        edge source: String, _ target: String, _ kind: ProjectGraph.EdgeKind,
        linkKind: CardLinkKind? = nil, linkID: Int64? = nil, evidence: String? = nil
    ) {
        guard source != target else { return }
        let edge = ProjectGraph.Edge(source: source, target: target, kind: kind, linkKind: linkKind, linkID: linkID, evidence: evidence)
        if edges[edge.id] == nil { edges[edge.id] = edge }
    }

    mutating func removeNodes(where condition: (ProjectGraph.Node) -> Bool) {
        let removed = Set(nodes.values.filter(condition).map(\.id))
        guard !removed.isEmpty else { return }
        nodes = nodes.filter { !removed.contains($0.key) }
        edges = edges.filter { !removed.contains($0.value.source) && !removed.contains($0.value.target) }
    }

    func build() -> ProjectGraph {
        // Edges may point at nodes that are not in the graph (e.g. a project removed as idle).
        let kept = edges.values.filter { nodes[$0.source] != nil && nodes[$0.target] != nil }
        let order: [ProjectGraph.NodeKind: Int] = [.repository: 0, .card: 1, .tag: 2, .reference: 3]
        return ProjectGraph(
            nodes: nodes.values.sorted {
                (order[$0.kind]!, $0.title.lowercased(), $0.id) < (order[$1.kind]!, $1.title.lowercased(), $1.id)
            },
            edges: kept.sorted { $0.id < $1.id }
        )
    }
}
