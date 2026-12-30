//
//  GraphLayout.swift
//  GitCockpitCore
//
//  Places the nodes of a project graph in space: connected nodes attract each other, all nodes repel
//  each other, and a weak pull to the center keeps unconnected parts together. The same graph always
//  gets the same layout.
//

import Foundation
import simd

public struct GraphLayout: Sendable, Equatable {
    /// Node id → position, centered on the origin.
    public var positions: [String: SIMD3<Float>]
    /// Distance of the farthest node from the origin.
    public var radius: Float

    public init(positions: [String: SIMD3<Float>] = [:]) {
        self.positions = positions
        radius = positions.values.map { simd_length($0) }.max() ?? 0
    }

    /// Computes the layout. Runs in O(iterations · n²); call it off the main actor.
    /// - Parameter previous: Nodes it knows start where they were, so a small change of the graph
    ///   moves the picture only a little.
    public static func compute(
        _ graph: ProjectGraph, previous: GraphLayout? = nil, iterations: Int = 300
    ) -> GraphLayout {
        // Sorted, so neither the order of the nodes nor hashing changes the result.
        let ids = graph.nodes.map(\.id).sorted()
        guard !ids.isEmpty else { return GraphLayout() }
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let projects = Set(graph.nodes.filter { $0.kind == .repository }.map(\.id))
        let isProject = ids.map(projects.contains)
        let springs = graph.edges.sorted { $0.id < $1.id }.compactMap { edge -> Spring? in
            guard let source = index[edge.source], let target = index[edge.target], source != target else { return nil }
            return Spring(source: source, target: target, length: length(of: edge.kind))
        }

        let start = pow(Float(ids.count), 1 / 3) * 1.4
        var points = ids.enumerated().map { offset, id in
            previous?.positions[id] ?? spherePoint(offset, of: ids.count) * start
        }
        let isWarm = previous.map { known in ids.contains { known.positions[$0] != nil } } ?? false
        // The largest step per iteration; it shrinks to zero, which settles the layout.
        let heat: Float = isWarm ? 0.12 : 0.6

        for iteration in 0..<max(iterations, 0) {
            var forces = [SIMD3<Float>](repeating: .zero, count: points.count)
            for first in points.indices {
                for second in points.indices.dropFirst(first + 1) {
                    var delta = points[first] - points[second]
                    var squared = simd_length_squared(delta)
                    if squared < 0.0001 {
                        // Two nodes in the same place: push them apart in a fixed direction.
                        delta = spherePoint(first + second, of: points.count * 2) * 0.01
                        squared = 0.0001
                    }
                    // Falls off with the third power: neighbors keep apart, distant groups don't drift away.
                    // Projects are drawn as cards and need more room between them.
                    let isWide = isProject[first] && isProject[second]
                    let push = delta / squared * min(1, (isWide ? 4 : 2.2) / squared.squareRoot()) * (isWide ? 5 : 1)
                    forces[first] += push
                    forces[second] -= push
                }
            }
            for spring in springs {
                let delta = points[spring.target] - points[spring.source]
                let distance = max(simd_length(delta), 0.001)
                let pull = delta / distance * (distance - spring.length) * 1.4
                forces[spring.source] += pull
                forces[spring.target] -= pull
            }
            let limit = heat * (1 - Float(iteration) / Float(iterations))
            for point in points.indices {
                let force = forces[point] - points[point] * 0.3
                let strength = simd_length(force)
                guard strength > 0 else { continue }
                points[point] += force / strength * min(strength * 0.1, limit)
            }
        }

        let center = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
        return GraphLayout(positions: Dictionary(uniqueKeysWithValues: zip(ids, points.map { $0 - center })))
    }

    private struct Spring {
        let source: Int
        let target: Int
        let length: Float
    }

    /// Cards sit close to their project; tags and other projects keep their distance.
    private static func length(of kind: ProjectGraph.EdgeKind) -> Float {
        switch kind {
        case .belongsTo: 0.9
        case .linked, .mentions, .references: 1.8
        case .dependsOn: 2.0
        case .tagged: 2.4
        }
    }

    /// Point `index` of `count` spread evenly over the unit sphere (Fibonacci lattice).
    private static func spherePoint(_ index: Int, of count: Int) -> SIMD3<Float> {
        let y = 1 - 2 * (Float(index) + 0.5) / Float(max(count, 1))
        let ring = (max(0, 1 - y * y)).squareRoot()
        let angle = Float(index) * .pi * (3 - Float(5).squareRoot())
        return SIMD3(cos(angle) * ring, y, sin(angle) * ring)
    }
}
