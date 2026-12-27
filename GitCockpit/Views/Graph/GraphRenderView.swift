//
//  GraphRenderView.swift
//  Git Cockpit
//
//  Shows a `GraphScene` and draws it only when something changed. RealityView renders every frame of
//  the display, also of a scene that stands still, and cannot be paused.
//

import AppKit
import GitCockpitCore
import QuartzCore
import RealityKit
import SwiftUI

struct GraphRenderView: NSViewRepresentable {
    let content: GraphScene.Content
    let camera: GraphCamera
    let highlighted: Set<String>?
    let model: GraphModel

    func makeNSView(context: Context) -> GraphMetalView { GraphMetalView() }

    func updateNSView(_ view: GraphMetalView, context: Context) {
        view.scene.update(
            content, camera: camera, highlighted: highlighted,
            radius: model.radius(of:), cardSize: model.cardSize(atDepth:)
        )
        view.setNeedsRender()
    }
}

final class GraphMetalView: NSView {
    let scene = GraphScene()

    private let metalLayer = CAMetalLayer()
    private let renderer: RealityRenderer?
    private var displayLink: CADisplayLink?
    private var remainingFrames = 0
    /// Drawables the GPU is still working on, in order.
    private var pending: [any CAMetalDrawable] = []
    private var lastFrame: CFTimeInterval = 0

    init() {
        renderer = try? RealityRenderer()
        super.init(frame: .zero)
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.framebufferOnly = false
        // The window's material shows through.
        metalLayer.isOpaque = false
        wantsLayer = true

        renderer?.entities.append(scene.root)
        renderer?.activeCamera = scene.camera
        renderer?.cameraSettings.colorBackground = .color(CGColor(red: 0, green: 0, blue: 0, alpha: 0))
        renderer?.cameraSettings.antialiasing = .multisample4X
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { metalLayer }

    // SwiftUI handles all input.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Draws the scene with the next frames of the display. More than one, because RealityKit applies
    /// some changes, such as new meshes and textures, a frame late.
    func setNeedsRender() {
        remainingFrames = 4
        displayLink?.isPaused = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard unsafe window != nil else { return }
        let link = displayLink(target: self, selector: #selector(renderFrame))
        link.add(to: .main, forMode: .common)
        displayLink = link
        resizeLayer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeLayer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeLayer()
    }

    private func resizeLayer() {
        let scale = unsafe window?.backingScaleFactor ?? 1
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        setNeedsRender()
    }

    @objc private func renderFrame(_ link: CADisplayLink) {
        guard remainingFrames > 0 else {
            link.isPaused = true
            return
        }
        // Never wait for a drawable on the main thread.
        guard pending.count < 2, metalLayer.drawableSize.width >= 1, metalLayer.drawableSize.height >= 1,
              let renderer, let drawable = metalLayer.nextDrawable()
        else { return }
        let elapsed = min(max(link.timestamp - lastFrame, 0), 0.1)
        lastFrame = link.timestamp
        do {
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: drawable.texture))
            try renderer.updateAndRender(deltaTime: elapsed, cameraOutput: output, onComplete: { [weak self] _ in
                Task { @MainActor in self?.presentNext() }
            })
            pending.append(drawable)
            remainingFrames -= 1
        } catch {
            remainingFrames = 0
        }
    }

    private func presentNext() {
        guard !pending.isEmpty else { return }
        pending.removeFirst().present()
    }
}
