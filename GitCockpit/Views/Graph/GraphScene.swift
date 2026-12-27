//
//  GraphScene.swift
//  Git Cockpit
//
//  The RealityKit entities of the graph view: projects and cards as spheres, tags as rings, edges as
//  rods with an arrowhead where the direction matters.
//

import AppKit
import GitCockpitCore
import RealityKit
import SwiftUI

final class GraphScene {
    /// Everything the look of the entities depends on; a change rebuilds them.
    struct Content: Equatable {
        var nodes: [ProjectGraph.Node]
        var edges: [ProjectGraph.Edge]
        var layout: GraphLayout
        var cardColor: GraphCardColor
        var columns: [BoardColumn]
    }

    let root = Entity()
    let camera = PerspectiveCamera()

    private struct EdgeEntity {
        let entity: Entity
        let rod: Entity
        let edge: ProjectGraph.Edge
        let middle: SIMD3<Float>
    }

    private var content: Content?
    private var nodeEntities: [String: Entity] = [:]
    private var edgeEntities: [EdgeEntity] = []

    // One mesh each, scaled per entity.
    private let sphere = MeshResource.generateSphere(radius: 1)
    private let rod = MeshResource.generateCylinder(height: 1, radius: 1)
    private let cone = MeshResource.generateCone(height: 1, radius: 1)
    private let ring = GraphScene.makeRing(radius: 1, thickness: 0.24)

    init() {
        camera.camera.fieldOfViewInDegrees = GraphCamera.fieldOfViewInDegrees
        camera.camera.fieldOfViewOrientation = .vertical
        camera.camera.near = GraphCamera.near

        // The key light travels with the camera, up and to the left, so spheres are always shaded
        // from the same side.
        let light = DirectionalLight()
        light.light.intensity = 2_600
        light.look(at: .zero, from: SIMD3(-1.2, 1.6, 2), relativeTo: nil)
        camera.addChild(light)
        root.addChild(camera)
    }

    func update(
        _ content: Content, camera view: GraphCamera, highlighted: Set<String>?,
        radius: (ProjectGraph.Node) -> Float
    ) {
        if content != self.content {
            build(content, radius: radius)
            self.content = content
        }
        camera.position = view.position
        camera.orientation = view.orientation

        // Fog: the farther away, the fainter. What is not connected to the node in focus steps back.
        let forward = view.orientation.act(SIMD3<Float>(0, 0, -1))
        func opacity(_ point: SIMD3<Float>, isDimmed: Bool) -> Float {
            let depth = simd_dot(point - view.position, forward)
            return view.clarity(atDepth: depth, sceneRadius: content.layout.radius) * (isDimmed ? 0.16 : 1)
        }
        for (id, entity) in nodeEntities {
            let isDimmed = highlighted.map { !$0.contains(id) } ?? false
            entity.components.set(OpacityComponent(opacity: opacity(entity.position, isDimmed: isDimmed)))
            if entity.name == Self.ringName { entity.orientation = view.orientation }
        }
        for item in edgeEntities {
            let isDimmed = highlighted.map {
                !($0.contains(item.edge.source) && $0.contains(item.edge.target))
            } ?? false
            let strength: Float = item.edge.kind.isDirected ? 0.95 : 0.6
            // Rods get thinner up close, or they would look like beams.
            let depth = simd_dot(item.middle - view.position, forward)
            let thickness = (item.edge.kind.isDirected ? 0.016 : 0.009) * min(max(depth / 12, 0.3), 1.6)
            item.rod.scale = SIMD3(thickness, item.rod.scale.y, thickness)
            item.entity.components.set(OpacityComponent(opacity: opacity(item.middle, isDimmed: isDimmed) * strength))
        }
    }

    // MARK: Building

    private static let ringName = "ring"

    private func build(_ content: Content, radius: (ProjectGraph.Node) -> Float) {
        nodeEntities.values.forEach { $0.removeFromParent() }
        edgeEntities.forEach { $0.entity.removeFromParent() }
        nodeEntities = [:]
        edgeEntities = []

        var colors: [String: NSColor] = [:]
        var radii: [String: Float] = [:]
        for node in content.nodes {
            guard let position = content.layout.positions[node.id] else { continue }
            let color = NSColor(GraphStyle.color(of: node, cards: content.cardColor, columns: content.columns))
            let size = radius(node)
            colors[node.id] = color
            radii[node.id] = size

            let entity = ModelEntity(mesh: node.kind == .tag ? ring : sphere, materials: [Self.material(color)])
            entity.name = node.kind == .tag ? Self.ringName : ""
            entity.position = position
            entity.scale = SIMD3(repeating: size)
            root.addChild(entity)
            nodeEntities[node.id] = entity
        }
        for edge in content.edges {
            guard let source = content.layout.positions[edge.source],
                  let target = content.layout.positions[edge.target],
                  let sourceRadius = radii[edge.source], let targetRadius = radii[edge.target]
            else { continue }
            let color: NSColor = switch edge.kind {
            // The color says which project or tag it belongs to.
            case .belongsTo, .tagged: colors[edge.target] ?? .gray
            case .mentions, .dependsOn, .linked: NSColor(edge.kind.color)
            }
            guard let (entity, rod) = makeEdge(
                from: source, to: target, gaps: (sourceRadius, targetRadius),
                color: color, isDirected: edge.kind.isDirected
            ) else { continue }
            root.addChild(entity)
            edgeEntities.append(EdgeEntity(entity: entity, rod: rod, edge: edge, middle: (source + target) / 2))
        }
    }

    /// A rod between the surfaces of two nodes; directed ones end in an arrowhead.
    private func makeEdge(
        from source: SIMD3<Float>, to target: SIMD3<Float>, gaps: (start: Float, end: Float),
        color: NSColor, isDirected: Bool
    ) -> (entity: Entity, rod: Entity)? {
        let distance = simd_distance(source, target)
        let head: Float = isDirected ? 0.16 : 0
        let length = distance - gaps.start - gaps.end - head
        guard length > 0.01 else { return nil }

        let direction = (target - source) / distance
        let vertical = SIMD3<Float>(0, 1, 0)
        let material = UnlitMaterial(color: color)
        // Its y axis runs along the edge.
        let entity = Entity()
        entity.position = source
        entity.orientation = simd_dot(vertical, direction) < -0.9999
            ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
            : simd_quatf(from: vertical, to: direction)

        let body = ModelEntity(mesh: rod, materials: [material])
        // `update` sets the thickness.
        body.scale = SIMD3(0.01, length, 0.01)
        body.position.y = gaps.start + length / 2
        entity.addChild(body)
        if isDirected {
            let arrow = ModelEntity(mesh: cone, materials: [material])
            arrow.scale = SIMD3(0.055, head, 0.055)
            arrow.position.y = gaps.start + length + head / 2
            entity.addChild(arrow)
        }
        return (entity, body)
    }

    private static func material(_ color: NSColor) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.roughness = 0.45
        material.metallic = 0.0
        // A little light of its own keeps dark tag colors visible on a dark background.
        material.emissiveColor = .init(color: color)
        material.emissiveIntensity = 0.35
        return material
    }

    /// A torus around the z axis, so it faces the viewer when it has the camera's orientation.
    private static func makeRing(radius: Float, thickness: Float) -> MeshResource {
        let segments = 40
        let sides = 14
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for segment in 0...segments {
            let around = Float(segment) / Float(segments) * 2 * .pi
            let outward = SIMD3<Float>(cos(around), sin(around), 0)
            for side in 0...sides {
                let across = Float(side) / Float(sides) * 2 * .pi
                let normal = outward * cos(across) + SIMD3(0, 0, sin(across))
                normals.append(normal)
                positions.append(outward * radius + normal * thickness)
            }
        }
        let row = UInt32(sides + 1)
        for segment in 0..<UInt32(segments) {
            for side in 0..<UInt32(sides) {
                let first = segment * row + side
                indices += [first, first + row, first + 1, first + 1, first + row, first + row + 1]
            }
        }
        var descriptor = MeshDescriptor(name: "ring")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateSphere(radius: radius)
    }
}
