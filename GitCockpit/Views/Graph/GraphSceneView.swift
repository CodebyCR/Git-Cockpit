//
//  GraphSceneView.swift
//  Git Cockpit
//
//  The 3D scene with its labels, and everything that moves the camera: drag to turn, ⇧ drag to move,
//  scroll or pinch to zoom, click to select, double-click to open; the same with the keyboard.
//

import AppKit
import GitCockpitCore
import SwiftUI

struct GraphSceneView: View {
    let model: GraphModel
    let cardColor: GraphCardColor
    let onOpen: (ProjectGraph.Node) -> Void

    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.colorScheme)
    private var colorScheme

    @State private var lastDrag: CGSize?
    @State private var pinchStart: Float?
    @State private var isPointerInside = false
    @FocusState private var isFocused: Bool

    var body: some View {
        // Read here, so a change of any of them redraws the scene.
        let camera = model.camera
        let highlighted = model.highlighted
        let content = GraphScene.Content(
            nodes: model.visibleNodes, edges: model.visibleEdges, layout: model.layout,
            cardColor: cardColor, columns: dataStore.columns,
            openCards: model.openCardCounts, colorScheme: colorScheme
        )

        GeometryReader { proxy in
            GraphRenderView(content: content, camera: camera, highlighted: highlighted, model: model)
            .overlay {
                // The accessibility elements belong here and not on the scene: accessibilityChildren
                // creates its view a second time.
                GraphLabels(model: model)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Project graph")
                    .accessibilityChildren { accessibleNodes }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(pinchGesture)
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                isFocused = true
                model.selectedID = model.node(at: tap.location, in: proxy.size)?.id
            })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                if let node = model.node(at: tap.location, in: proxy.size) { onOpen(node) }
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    isPointerInside = true
                    let id = lastDrag == nil ? model.node(at: point, in: proxy.size)?.id : nil
                    if model.hoveredID != id { model.hoveredID = id }
                case .ended:
                    isPointerInside = false
                    model.hoveredID = nil
                }
            }
            .onScrollWheel(isActive: isPointerInside) { delta in
                model.stopFlight()
                model.camera.distance *= exp(-Float(delta) * 0.008)
            }
            .onChange(of: proxy.size, initial: true) { _, size in model.viewSize = size }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat], action: handleKey)
    }

    /// The scene is a picture; VoiceOver gets its nodes as buttons with their number of connections.
    private var accessibleNodes: some View {
        ForEach(model.visibleNodes) { node in
            Button(node.title) { model.focus(on: node.id, animated: false) }
                .accessibilityValue("Connections: \(model.edges(at: node.id).count)")
        }
    }

    // MARK: Input

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { drag in
                model.stopFlight()
                model.hoveredID = nil
                let previous = lastDrag ?? .zero
                let step = CGSize(
                    width: drag.translation.width - previous.width, height: drag.translation.height - previous.height
                )
                lastDrag = drag.translation
                if NSEvent.modifierFlags.contains(.shift) {
                    model.pan(by: step)
                } else {
                    model.rotate(yaw: -Float(step.width) * 0.008, pitch: -Float(step.height) * 0.008)
                }
            }
            .onEnded { _ in lastDrag = nil }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { pinch in
                model.stopFlight()
                let start = pinchStart ?? model.camera.distance
                pinchStart = start
                model.camera.distance = start / Float(max(pinch.magnification, 0.01))
            }
            .onEnded { _ in pinchStart = nil }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let step: Float = 0.08
        switch press.key {
        case .leftArrow: model.rotate(yaw: -step, pitch: 0)
        case .rightArrow: model.rotate(yaw: step, pitch: 0)
        case .upArrow: model.rotate(yaw: 0, pitch: -step)
        case .downArrow: model.rotate(yaw: 0, pitch: step)
        case .escape:
            guard model.selectedID != nil else { return .ignored }
            model.selectedID = nil
        case .return:
            guard let node = model.selectedID.flatMap(model.node) else { return .ignored }
            onOpen(node)
        default:
            switch press.characters {
            case "+", "=": model.camera.distance *= 0.9
            case "-": model.camera.distance *= 1.1
            case "0": model.showAll(animated: !reduceMotion)
            default: return .ignored
            }
        }
        return .handled
    }
}

// MARK: - Labels

/// Names of the cards and tags, drawn over the scene with the camera's projection, so the text stays
/// sharp. Projects have theirs on their card.
/// Where names would overlap, the more important one stays.
private struct GraphLabels: View {
    let model: GraphModel

    private struct Item {
        let node: ProjectGraph.Node
        let projection: GraphCamera.Projection
        let clarity: Float
        let priority: Float
    }

    var body: some View {
        let highlighted = model.highlighted
        let focus = model.hoveredID ?? model.selectedID

        Canvas { context, size in
            var taken = projectCards(in: size)
            for item in items(in: size, highlighted: highlighted, focus: focus) {
                let isFocus = item.node.id == focus
                let text = context.resolve(
                    Text(verbatim: Self.title(of: item.node, isFull: isFocus))
                        .font(Self.font(of: item.node, isFocus: isFocus))
                        .foregroundStyle(.primary)
                )
                let measured = text.measure(in: CGSize(width: 260, height: 40))
                let below = CGFloat(model.radius(of: item.node)) * item.projection.scale + 4
                let frame = CGRect(
                    x: item.projection.point.x - measured.width / 2, y: item.projection.point.y + below,
                    width: measured.width, height: measured.height
                )
                guard frame.intersects(CGRect(origin: .zero, size: size)),
                      isFocus || !taken.contains(where: { $0.intersects(frame) })
                else { continue }
                taken.append(frame.insetBy(dx: -3, dy: -1))

                var layer = context
                layer.opacity = isFocus ? 1 : Double(max(item.clarity, 0.3))
                layer.fill(
                    Path(roundedRect: frame.insetBy(dx: -4, dy: -1), cornerRadius: 5),
                    with: .color(Color(nsColor: .windowBackgroundColor).opacity(isFocus ? 0.85 : 0.45))
                )
                layer.draw(text, in: frame)
            }
        }
    }

    /// Where the projects' cards are; no name covers them.
    private func projectCards(in size: CGSize) -> [CGRect] {
        model.visibleNodes.compactMap { node in
            guard node.kind == .repository, let position = model.layout.positions[node.id],
                  let projection = model.camera.project(position, in: size)
            else { return nil }
            let card = model.cardSize(atDepth: projection.depth)
            let width = CGFloat(card.x) * projection.scale
            let height = CGFloat(card.y) * projection.scale
            return CGRect(
                x: projection.point.x - width / 2, y: projection.point.y - height / 2, width: width, height: height
            )
        }
    }

    /// The nodes to label, most important first: the one in focus, its neighbors, tags, and
    /// cards only when they are in front.
    private func items(in size: CGSize, highlighted: Set<String>?, focus: String?) -> [Item] {
        model.visibleNodes.compactMap { node -> Item? in
            guard node.kind != .repository, let position = model.layout.positions[node.id],
                  let projection = model.camera.project(position, in: size)
            else { return nil }
            let isRelated = highlighted?.contains(node.id) ?? false
            if highlighted != nil, !isRelated { return nil }
            let clarity = model.camera.clarity(atDepth: projection.depth, sceneRadius: model.layout.radius)
            if node.kind == .card, !isRelated, projection.scale < 70 { return nil }
            let base: Float = node.kind == .tag ? 1 : 0
            return Item(
                node: node, projection: projection, clarity: clarity,
                priority: base + clarity + (node.id == focus ? 10 : 0)
            )
        }
        .sorted { ($0.priority, $0.node.id) > ($1.priority, $1.node.id) }
    }

    private static func title(of node: ProjectGraph.Node, isFull: Bool) -> String {
        let limit = isFull ? 70 : 30
        let title = node.title.count > limit
            ? node.title.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
            : node.title
        return node.kind == .tag ? "#" + title : title
    }

    private static func font(of node: ProjectGraph.Node, isFocus: Bool) -> Font {
        .system(size: 11, weight: node.kind == .tag || isFocus ? .medium : .regular)
    }
}

// MARK: - Scroll wheel

extension View {
    /// Calls `action` with the vertical scroll distance while `isActive`; SwiftUI has no scroll
    /// gesture outside of scroll views.
    fileprivate func onScrollWheel(isActive: Bool, action: @escaping (CGFloat) -> Void) -> some View {
        modifier(ScrollWheelModifier(isActive: isActive, action: action))
    }
}

private struct ScrollWheelModifier: ViewModifier {
    let isActive: Bool
    let action: (CGFloat) -> Void

    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: isActive, initial: true) { _, isActive in
                remove()
                guard isActive else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    // A mouse wheel reports lines, a trackpad points.
                    action(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10)
                    return nil
                }
            }
            .onDisappear(perform: remove)
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
