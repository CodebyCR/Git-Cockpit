//
//  GraphModel.swift
//  Git Cockpit
//
//  State of one graph view: the graph and its layout, the camera, the selection and the filters.
//

import GitCockpitCore
import Observation
import SwiftUI

/// What a graph view shows.
enum GraphScope: Hashable {
    case allProjects
    /// A project and everything within two steps of it.
    case project(Int64)
}

@Observable
final class GraphModel {
    let scope: GraphScope

    private(set) var graph = ProjectGraph()
    private(set) var layout = GraphLayout()
    private(set) var isLoaded = false
    private(set) var errorMessage: String?

    var camera = GraphCamera()
    var selectedID: String?
    var hoveredID: String?
    var hiddenEdges: Set<ProjectGraph.EdgeKind> = []
    var showsTags = true
    /// Size of the scene, for fitting the graph into it.
    @ObservationIgnored var viewSize = CGSize(width: 800, height: 600)

    private var nodesByID: [String: ProjectGraph.Node] = [:]
    @ObservationIgnored private var flight: Task<Void, Never>?

    init(scope: GraphScope) {
        self.scope = scope
    }

    // MARK: Loading

    /// Reads the graph and places its nodes, both off the main actor.
    func load(from store: CockpitStore) async {
        let scope = scope
        let current = isLoaded ? graph : nil
        let previous = layout
        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> (ProjectGraph, GraphLayout)? in
                var graph: ProjectGraph
                switch scope {
                case .allProjects:
                    graph = try store.projectGraph()
                case .project(let id):
                    graph = try store.projectGraph(options: ProjectGraphOptions(includeIdleRepositories: true))
                    graph = graph.neighborhood(of: ProjectGraph.repositoryNodeID(id), depth: 2)
                }
                // Most database changes don't touch the graph: keep the picture as it is.
                guard graph != current else { return nil }
                return (graph, GraphLayout.compute(graph, previous: current == nil ? nil : previous))
            }.value
            guard !Task.isCancelled else { return }
            errorMessage = nil
            guard let (graph, layout) = result else { return }
            self.graph = graph
            self.layout = layout
            nodesByID = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if let selectedID, nodesByID[selectedID] == nil { self.selectedID = nil }
            hoveredID = nil
            if !isLoaded {
                isLoaded = true
                camera = overview
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.userMessage
            isLoaded = true
        }
    }

    // MARK: Reading

    func node(_ id: String) -> ProjectGraph.Node? { nodesByID[id] }

    var visibleNodes: [ProjectGraph.Node] {
        graph.nodes.filter {
            (showsTags || $0.kind != .tag) && ($0.kind != .reference || !hiddenEdges.contains(.references))
        }
    }

    var visibleEdges: [ProjectGraph.Edge] {
        graph.edges.filter { !hiddenEdges.contains($0.kind) && (showsTags || $0.kind != .tagged) }
    }

    /// The node in focus (hovered, else selected) and its direct neighbors; nil if there is none.
    var highlighted: Set<String>? {
        guard let focus = hoveredID ?? selectedID else { return nil }
        var result: Set<String> = [focus]
        for edge in visibleEdges {
            if edge.source == focus { result.insert(edge.target) }
            if edge.target == focus { result.insert(edge.source) }
        }
        return result
    }

    /// Visible edges at `id`, in the order of their kinds.
    func edges(at id: String) -> [ProjectGraph.Edge] {
        let order = Dictionary(uniqueKeysWithValues: ProjectGraph.EdgeKind.allCases.enumerated().map { ($1, $0) })
        return visibleEdges
            .filter { $0.source == id || $0.target == id }
            .sorted { (order[$0.kind] ?? 0, $0.id) < (order[$1.kind] ?? 0, $1.id) }
    }

    /// The visible nodes whose title matches `query`, projects first (the order of the graph).
    func matches(_ query: String) -> [ProjectGraph.Node] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return visibleNodes.filter { SearchKey.matches($0.title, query: query) }
    }

    /// The frontmost node at `point` of the scene. Small nodes are easier to hit than they look.
    func node(at point: CGPoint, in size: CGSize) -> ProjectGraph.Node? {
        visibleNodes
            .compactMap { node -> (node: ProjectGraph.Node, depth: Float)? in
                guard let position = layout.positions[node.id],
                      let projection = camera.project(position, in: size)
                else { return nil }
                if node.kind == .repository {
                    let half = cardSize(atDepth: projection.depth) / 2
                    let isInside = abs(projection.point.x - point.x) <= CGFloat(half.x) * projection.scale
                        && abs(projection.point.y - point.y) <= CGFloat(half.y) * projection.scale
                    return isInside ? (node, projection.depth) : nil
                }
                let reach = max(CGFloat(radius(of: node)) * projection.scale, 7) + 3
                let distance = hypot(projection.point.x - point.x, projection.point.y - point.y)
                return distance <= reach ? (node, projection.depth) : nil
            }
            .min { $0.depth < $1.depth }?.node
    }

    /// Size of a card or tag. Projects are cards with a `cardSize(atDepth:)`.
    func radius(of node: ProjectGraph.Node) -> Float {
        node.kind == .tag ? 0.15 : 0.1
    }

    /// Size of a project's card in the scene. Far away it shrinks less than the perspective asks for,
    /// so its name stays legible.
    func cardSize(atDepth depth: Float) -> SIMD2<Float> {
        let size = GraphProjectCard.size
        // Points per unit of the scene at this depth, as in `GraphCamera.project`.
        let scale = Float(viewSize.height) / 2 / tan(GraphCamera.fieldOfViewInDegrees * .pi / 360) / max(depth, 0.1)
        let width = min(max(Self.cardUnits, 104 / scale), 210 / scale)
        return SIMD2(width, width * Float(size.height / size.width))
    }

    private static let cardUnits: Float = 2.4

    /// Number of open cards per project node.
    var openCardCounts: [String: Int] {
        if let cached = countCache, cached.graph == graph.edges.count { return cached.counts }
        let counts = Dictionary(grouping: graph.edges.filter { $0.kind == .belongsTo }, by: \.target).mapValues(\.count)
        countCache = (graph.edges.count, counts)
        return counts
    }
    @ObservationIgnored private var countCache: (graph: Int, counts: [String: Int])?

    // MARK: Camera

    /// Half a project card and some air.
    private static let margin = SIMD2<Float>(1.4, 0.7)

    /// The whole graph from the current direction.
    var overview: GraphCamera {
        camera.fitting(visibleNodes.compactMap { layout.positions[$0.id] }, in: viewSize, margin: Self.margin)
    }

    /// Selects a node and flies to it, close enough to fill the view with it and its neighbors.
    func focus(on id: String, animated: Bool) {
        guard let position = layout.positions[id] else { return }
        selectedID = id
        hoveredID = nil
        var destination = camera
        destination.target = position
        let neighbors = (highlighted ?? [id]).compactMap { layout.positions[$0] }
        destination = destination.fitting(neighbors, in: viewSize, margin: Self.margin, keepsTarget: true)
        destination.distance = min(max(destination.distance, 4), max(overview.distance, 4))
        fly(to: destination, animated: animated)
    }

    func showAll(animated: Bool) {
        fly(to: overview, animated: animated)
    }

    func fly(to destination: GraphCamera, animated: Bool) {
        flight?.cancel()
        guard animated else {
            camera = destination
            return
        }
        let start = camera
        flight = Task { [weak self] in
            let clock = ContinuousClock()
            let begin = clock.now
            let duration = Duration.milliseconds(550)
            while !Task.isCancelled {
                let progress = Float(min((clock.now - begin) / duration, 1))
                let eased = progress * progress * (3 - 2 * progress)
                self?.camera = start.interpolated(to: destination, progress: eased)
                if progress >= 1 { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// The user takes over the camera.
    func stopFlight() {
        flight?.cancel()
        flight = nil
    }

    func rotate(yaw: Float, pitch: Float) {
        camera.yaw += yaw
        camera.pitch += pitch
    }

    /// Moves the view sideways, `offset` in points.
    func pan(by offset: CGSize) {
        let height = max(Float(viewSize.height), 1)
        let unit = 2 * tan(GraphCamera.fieldOfViewInDegrees * .pi / 360) * camera.distance / height
        camera.target += camera.orientation.act(SIMD3(-Float(offset.width) * unit, Float(offset.height) * unit, 0))
    }
}
