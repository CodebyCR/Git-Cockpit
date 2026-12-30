//
//  GraphScene.swift
//  Git Cockpit
//
//  The RealityKit entities of the graph view: projects as cards that face the viewer, their open cards
//  as spheres, tags as rings, edges as rods with an arrowhead where the direction matters.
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
        var openCards: [String: Int]
        var colorScheme: ColorScheme
    }

    let root = Entity()
    let camera = PerspectiveCamera()

    private struct EdgeEntity {
        let entity: Entity
        let rod: Entity
        let arrow: Entity?
        let edge: ProjectGraph.Edge
        let source: SIMD3<Float>
        let target: SIMD3<Float>
        /// Radius of the nodes at the ends; nil for a project's card.
        let radii: (source: Float?, target: Float?)
    }

    /// What a project's card shows; its picture is only drawn again when this changes.
    private struct CardFace: Hashable {
        let name: String
        let openCards: Int
        let color: Color
        let colorScheme: ColorScheme
    }

    private var content: Content?
    private var nodeEntities: [String: Entity] = [:]
    private var edgeEntities: [EdgeEntity] = []
    private var faces: [CardFace: TextureResource] = [:]

    // One mesh each, scaled per entity.
    private let sphere = MeshResource.generateSphere(radius: 1)
    private let rod = MeshResource.generateCylinder(height: 1, radius: 1)
    private let cone = MeshResource.generateCone(height: 1, radius: 1)
    private let ring = GraphScene.makeRing(radius: 1, thickness: 0.24)
    private let card = MeshResource.generatePlane(
        width: 1, height: Float(GraphProjectCard.size.height / GraphProjectCard.size.width),
        cornerRadius: Float(GraphProjectCard.cornerRadius / GraphProjectCard.size.width)
    )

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
        radius: (ProjectGraph.Node) -> Float, cardSize: (Float) -> SIMD2<Float>
    ) {
        if content != self.content {
            build(content, radius: radius)
            self.content = content
        }
        camera.position = view.position
        camera.orientation = view.orientation

        // Fog: the farther away, the fainter. What is not connected to the node in focus steps back.
        let forward = view.orientation.act(SIMD3<Float>(0, 0, -1))
        func depth(_ point: SIMD3<Float>) -> Float { simd_dot(point - view.position, forward) }
        func opacity(_ point: SIMD3<Float>, isDimmed: Bool) -> Float {
            view.clarity(atDepth: depth(point), sceneRadius: content.layout.radius) * (isDimmed ? 0.16 : 1)
        }
        for (id, entity) in nodeEntities {
            let isDimmed = highlighted.map { !$0.contains(id) } ?? false
            var visibility = opacity(entity.position, isDimmed: isDimmed)
            if entity.name != Self.sphereName { entity.orientation = view.orientation }
            if entity.name == Self.cardName {
                entity.scale = SIMD3(repeating: cardSize(depth(entity.position)).x)
                // Cards stay opaque, or those behind would show through; a veil in the color of the
                // background fades them instead.
                let veil = isDimmed ? 0.75 : 0.6 * (1 - visibility)
                entity.children.first?.components.set(OpacityComponent(opacity: veil))
                visibility = 1
            }
            entity.components.set(OpacityComponent(opacity: visibility))
        }
        let toView = view.orientation.inverse
        for item in edgeEntities {
            let isDimmed = highlighted.map {
                !($0.contains(item.edge.source) && $0.contains(item.edge.target))
            } ?? false
            let strength: Float = item.edge.kind.isDirected ? 0.95 : 0.6
            let middle = (item.source + item.target) / 2
            // Rods get thinner up close, or they would look like beams.
            let thickness = (item.edge.kind.isDirected ? 0.016 : 0.009) * min(max(depth(middle) / 12, 0.3), 1.6)
            let distance = simd_distance(item.source, item.target)
            let seen = toView.act((item.target - item.source) / distance)
            // Edges end where they leave the card on screen, so none runs across the card it belongs to.
            func gap(_ radius: Float?, at point: SIMD3<Float>) -> Float {
                if let radius { return radius }
                let half = cardSize(depth(point)) / 2
                return min(half.x / max(abs(seen.x), 0.001), half.y / max(abs(seen.y), 0.001))
            }
            let start = min(gap(item.radii.source, at: item.source), distance * 0.42)
            let end = min(gap(item.radii.target, at: item.target), distance * 0.42)
            let head = item.arrow == nil ? 0 : min(0.16, (distance - start - end) * 0.6)
            let length = distance - start - end - head
            item.rod.scale = SIMD3(thickness, length, thickness)
            item.rod.position.y = start + length / 2
            item.arrow?.scale = SIMD3(0.055, head, 0.055)
            item.arrow?.position.y = start + length + head / 2
            item.entity.components.set(OpacityComponent(opacity: opacity(middle, isDimmed: isDimmed) * strength))
        }
    }

    // MARK: Building

    private static let sphereName = "sphere"
    private static let ringName = "ring"
    private static let cardName = "card"

    private func build(_ content: Content, radius: (ProjectGraph.Node) -> Float) {
        nodeEntities.values.forEach { $0.removeFromParent() }
        edgeEntities.forEach { $0.entity.removeFromParent() }
        nodeEntities = [:]
        edgeEntities = []

        var colors: [String: NSColor] = [:]
        var radii: [String: Float] = [:]
        var usedFaces: [CardFace: TextureResource] = [:]
        for node in content.nodes {
            guard let position = content.layout.positions[node.id] else { continue }
            let color = NSColor(GraphStyle.color(of: node, cards: content.cardColor, columns: content.columns))
            colors[node.id] = color

            let entity: ModelEntity
            if node.kind == .repository {
                let face = CardFace(
                    name: node.title, openCards: content.openCards[node.id] ?? 0,
                    color: Color(nsColor: color), colorScheme: content.colorScheme
                )
                let texture = faces[face] ?? Self.texture(of: face)
                usedFaces[face] = texture
                // The picture as it is, without tone mapping.
                var material = UnlitMaterial(applyPostProcessToneMap: false)
                material.color = .init(tint: texture == nil ? color : .white, texture: texture.map { .init($0) })
                entity = ModelEntity(mesh: card, materials: [material])
                entity.name = Self.cardName
                let veil = ModelEntity(mesh: card, materials: [Self.veil(for: content.colorScheme)])
                veil.position.z = 0.004
                entity.addChild(veil)
            } else {
                let size = radius(node)
                radii[node.id] = size
                entity = ModelEntity(mesh: node.kind == .tag ? ring : sphere, materials: [Self.material(color)])
                entity.name = node.kind == .tag ? Self.ringName : Self.sphereName
                entity.scale = SIMD3(repeating: size)
            }
            entity.position = position
            root.addChild(entity)
            nodeEntities[node.id] = entity
        }
        faces = usedFaces
        for edge in content.edges {
            guard let source = content.layout.positions[edge.source],
                  let target = content.layout.positions[edge.target],
                  colors[edge.source] != nil, colors[edge.target] != nil,
                  simd_distance(source, target) > 0.01
            else { continue }
            let color: NSColor = switch edge.kind {
            // The color says which project or tag it belongs to.
            case .belongsTo, .tagged: colors[edge.target] ?? .gray
            case .mentions, .dependsOn, .linked, .references: NSColor(edge.kind.color)
            }
            let parts = makeEdge(from: source, to: target, color: color, isDirected: edge.kind.isDirected)
            root.addChild(parts.entity)
            edgeEntities.append(EdgeEntity(
                entity: parts.entity, rod: parts.rod, arrow: parts.arrow, edge: edge,
                source: source, target: target, radii: (radii[edge.source], radii[edge.target])
            ))
        }
    }

    /// A rod between two nodes; directed ones end in an arrowhead. `update` sets the lengths.
    private func makeEdge(
        from source: SIMD3<Float>, to target: SIMD3<Float>, color: NSColor, isDirected: Bool
    ) -> (entity: Entity, rod: Entity, arrow: Entity?) {
        let direction = simd_normalize(target - source)
        let vertical = SIMD3<Float>(0, 1, 0)
        let material = UnlitMaterial(color: color)
        // Its y axis runs along the edge.
        let entity = Entity()
        entity.position = source
        entity.orientation = simd_dot(vertical, direction) < -0.9999
            ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
            : simd_quatf(from: vertical, to: direction)

        let body = ModelEntity(mesh: rod, materials: [material])
        entity.addChild(body)
        guard isDirected else { return (entity, body, nil) }
        let arrow = ModelEntity(mesh: cone, materials: [material])
        entity.addChild(arrow)
        return (entity, body, arrow)
    }

    private static func veil(for colorScheme: ColorScheme) -> UnlitMaterial {
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: NSColor(white: colorScheme == .dark ? 0.13 : 0.95, alpha: 1))
        return material
    }

    private static func texture(of face: CardFace) -> TextureResource? {
        let view = GraphProjectCard(name: face.name, openCards: face.openCards, color: face.color)
            .environment(\.colorScheme, face.colorScheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        guard let image = renderer.cgImage else { return nil }
        let options = TextureResource.CreateOptions(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        return try? TextureResource(image: image, options: options)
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
