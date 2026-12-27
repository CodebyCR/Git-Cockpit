//
//  GraphCamera.swift
//  GitCockpitCore
//
//  The camera of the graph view: it orbits a target point. The 3D scene uses its position and
//  orientation; labels and clicks use its projection, so both always agree.
//

import CoreGraphics
import simd

public struct GraphCamera: Sendable, Equatable {
    /// A node as the camera sees it.
    public struct Projection: Sendable, Equatable {
        /// Position in the view, origin top left.
        public var point: CGPoint
        /// Distance along the viewing direction.
        public var depth: Float
        /// Points per unit of length at this depth.
        public var scale: CGFloat
    }

    /// Turn around the vertical axis, in radians.
    public var yaw: Float
    /// Tilt, in radians; kept short of the poles, where left and right would flip.
    public var pitch: Float { didSet { pitch = Self.clampPitch(pitch) } }
    public var distance: Float { didSet { distance = Self.clampDistance(distance) } }
    /// The point the camera looks at and turns around.
    public var target: SIMD3<Float>

    /// Vertical field of view.
    public static let fieldOfViewInDegrees: Float = 45
    /// Closer than this, a node counts as behind the camera.
    public static let near: Float = 0.05

    public init(yaw: Float = 0.5, pitch: Float = -0.3, distance: Float = 10, target: SIMD3<Float> = .zero) {
        self.yaw = yaw
        self.pitch = Self.clampPitch(pitch)
        self.distance = Self.clampDistance(distance)
        self.target = target
    }

    public var orientation: simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
    }

    public var position: SIMD3<Float> { target + orientation.act(SIMD3(0, 0, distance)) }

    /// Where `point` appears in a view of `size`; nil if it is behind the camera.
    public func project(_ point: SIMD3<Float>, in size: CGSize) -> Projection? {
        let local = orientation.inverse.act(point - position)
        let depth = -local.z
        guard depth > Self.near, size.height > 0 else { return nil }
        let scale = size.height / 2 / CGFloat(tan(Self.fieldOfViewInDegrees * .pi / 360)) / CGFloat(depth)
        return Projection(
            point: CGPoint(x: size.width / 2 + CGFloat(local.x) * scale, y: size.height / 2 - CGFloat(local.y) * scale),
            depth: depth,
            scale: scale
        )
    }

    /// How clearly something at `depth` shows, from 1 (in front) to 0.18 (at the back of a scene with
    /// `radius`): what lies behind the target fades like in fog, which makes the depth readable.
    public func clarity(atDepth depth: Float, sceneRadius radius: Float) -> Float {
        let front = distance + 0.1
        let back = distance + max(radius, 0.5)
        let progress = min(max((depth - front) / max(back - front, 0.001), 0), 1)
        return 1 - 0.82 * progress
    }

    /// This camera moved so that all `points` just fit into a view of `size`, in the same direction.
    /// - Parameters:
    ///   - margin: Room around each point for the size of the nodes and their labels.
    ///   - keepsTarget: Only changes the distance; otherwise it also centers the points.
    public func fitting(
        _ points: [SIMD3<Float>], in size: CGSize, margin: SIMD2<Float> = SIMD2(0.6, 0.6), keepsTarget: Bool = false
    ) -> GraphCamera {
        guard !points.isEmpty, size.width > 0, size.height > 0 else { return self }
        var result = self
        let toView = orientation.inverse
        if !keepsTarget {
            let seen = points.map { toView.act($0) }
            let low = seen.dropFirst().reduce(seen[0]) { simd_min($0, $1) }
            let high = seen.dropFirst().reduce(seen[0]) { simd_max($0, $1) }
            result.target = orientation.act((low + high) / 2)
        }
        let vertical = tan(Self.fieldOfViewInDegrees * .pi / 360)
        let horizontal = vertical * Float(size.width / size.height)
        result.distance = points.map { point in
            let offset = toView.act(point - result.target)
            return offset.z + max((abs(offset.x) + margin.x) / horizontal, (abs(offset.y) + margin.y) / vertical)
        }.max() ?? distance
        return result
    }

    /// The camera `progress` (0…1) of the way to `other`, turning the short way round.
    public func interpolated(to other: GraphCamera, progress: Float) -> GraphCamera {
        let turn = (other.yaw - yaw).remainder(dividingBy: 2 * .pi)
        return GraphCamera(
            yaw: yaw + turn * progress,
            pitch: pitch + (other.pitch - pitch) * progress,
            distance: distance + (other.distance - distance) * progress,
            target: target + (other.target - target) * progress
        )
    }

    private static func clampPitch(_ value: Float) -> Float { min(max(value, -1.45), 1.45) }
    private static func clampDistance(_ value: Float) -> Float { min(max(value, 1.5), 200) }
}
