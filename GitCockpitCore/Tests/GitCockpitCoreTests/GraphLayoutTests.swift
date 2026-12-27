import CoreGraphics
import Foundation
import simd
import Testing
@testable import GitCockpitCore

@Suite("Graph layout")
struct GraphLayoutTests {
    /// Two projects with three cards each and no connection between them.
    private let graph: ProjectGraph = {
        var graph = ProjectGraph()
        for project in ["repository:1", "repository:2"] {
            graph.nodes.append(.init(id: project, kind: .repository, title: project))
            for number in 1...3 {
                let card = "card:\(project.last!)\(number)"
                graph.nodes.append(.init(id: card, kind: .card, title: card))
                graph.edges.append(.init(source: card, target: project, kind: .belongsTo))
            }
        }
        return graph
    }()

    @Test func isDeterministicAndIndependentOfOrder() {
        var shuffled = graph
        shuffled.nodes.reverse()
        shuffled.edges.reverse()
        #expect(GraphLayout.compute(graph) == GraphLayout.compute(graph))
        #expect(GraphLayout.compute(graph) == GraphLayout.compute(shuffled))
    }

    @Test func connectedNodesEndUpCloserAndNothingOverlaps() throws {
        let layout = GraphLayout.compute(graph)
        func distance(_ first: String, _ second: String) throws -> Float {
            simd_distance(try #require(layout.positions[first]), try #require(layout.positions[second]))
        }
        #expect(try distance("card:11", "repository:1") < distance("card:11", "repository:2"))
        #expect(try distance("card:21", "repository:2") < distance("card:21", "repository:1"))
        let ids = graph.nodes.map(\.id)
        for (offset, first) in ids.enumerated() {
            for second in ids.dropFirst(offset + 1) { #expect(try distance(first, second) > 0.5) }
        }
        // It uses all three dimensions.
        #expect(layout.positions.values.map { abs($0.z) }.max()! > 0.5)
    }

    @Test func aNewCardBarelyMovesTheOthers() throws {
        let before = GraphLayout.compute(graph)
        var larger = graph
        larger.nodes.append(.init(id: "card:14", kind: .card, title: "new"))
        larger.edges.append(.init(source: "card:14", target: "repository:1", kind: .belongsTo))
        let after = GraphLayout.compute(larger, previous: before)
        for id in graph.nodes.map(\.id) {
            #expect(simd_distance(try #require(before.positions[id]), try #require(after.positions[id])) < 1.5)
        }
    }

    @Test func emptyAndSingleNodeGraphs() {
        #expect(GraphLayout.compute(ProjectGraph()).positions.isEmpty)
        let single = ProjectGraph(nodes: [.init(id: "repository:1", kind: .repository, title: "One")])
        #expect(GraphLayout.compute(single).positions == ["repository:1": .zero])
    }
}

@Suite("Graph camera")
struct GraphCameraTests {
    private let size = CGSize(width: 800, height: 600)

    @Test func theTargetIsInTheMiddleOfTheView() throws {
        let camera = GraphCamera(yaw: 1.2, pitch: 0.4, distance: 7, target: SIMD3(1, 2, 3))
        let projection = try #require(camera.project(SIMD3(1, 2, 3), in: size))
        #expect(abs(projection.point.x - 400) < 0.01)
        #expect(abs(projection.point.y - 300) < 0.01)
        #expect(abs(projection.depth - 7) < 0.001)
    }

    @Test func upIsUpNearIsLargerAndBehindIsHidden() throws {
        let camera = GraphCamera(yaw: 0, pitch: 0, distance: 5)
        let up = try #require(camera.project(SIMD3(1, 1, 0), in: size))
        #expect(up.point.x > 400)
        #expect(up.point.y < 300)
        let near = try #require(camera.project(SIMD3(0, 0, 2), in: size))
        let far = try #require(camera.project(SIMD3(0, 0, -2), in: size))
        #expect(near.scale > far.scale)
        #expect(camera.clarity(atDepth: near.depth, sceneRadius: 3) > camera.clarity(atDepth: far.depth, sceneRadius: 3))
        #expect(camera.project(SIMD3(0, 0, 6), in: size) == nil)
    }

    @Test func fittingShowsEveryPoint() throws {
        let points = [SIMD3<Float>(9, 0, 1), SIMD3(-4, 2, 0), SIMD3(0, 4, 5), SIMD3(0, -4, -3)]
        for size in [size, CGSize(width: 300, height: 900)] {
            let start = GraphCamera(yaw: 0.7, pitch: -0.4)
            let camera = start.fitting(points, in: size)
            #expect(camera.yaw == start.yaw)
            #expect(start.fitting(points, in: size, keepsTarget: true).target == start.target)
            for point in points {
                let projection = try #require(camera.project(point, in: size))
                #expect(CGRect(origin: .zero, size: size).contains(projection.point))
            }
        }
    }

    @Test func pitchIsLimitedAndTurnsGoTheShortWay() {
        var camera = GraphCamera()
        camera.pitch = 9
        #expect(camera.pitch < .pi / 2)
        let half = GraphCamera(yaw: 3).interpolated(to: GraphCamera(yaw: -3), progress: 0.5)
        #expect(abs(abs(half.yaw) - .pi) < 0.01)
    }
}
