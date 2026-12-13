//
//  CockpitTheme.swift
//  Git Cockpit
//
//  Design system: translucent window, inset content well, glass surfaces, pill and circle
//  controls, spring motion. Liquid Glass on macOS 26+, equivalent materials before.
//

import SwiftUI

enum CockpitTheme {
    enum Metrics {
        static let controlHeight: CGFloat = 32
        static let wellRadius: CGFloat = 20
        static let wellInset: CGFloat = 8
        static let cardRadius: CGFloat = 16
        static let panelRadius: CGFloat = 18
    }

    enum Motion {
        static let spring = Animation.spring(response: 0.5, dampingFraction: 0.82)
        static let fast = Animation.spring(response: 0.28, dampingFraction: 0.86)
        static let smooth = Animation.spring(response: 0.25, dampingFraction: 1.0)
    }

    enum Fonts {
        static let captionMono = Font.system(size: 11, weight: .regular, design: .monospaced)
        static let title = Font.system(size: 24, weight: .bold, design: .rounded)
        static let metric = Font.system(size: 26, weight: .semibold, design: .rounded)
    }
}

// MARK: - Window

extension View {
    /// Window content on a translucent material with an invisible toolbar background, so the
    /// desktop shines through like in modern Mac utilities.
    func translucentWindow() -> some View {
        modifier(TranslucentWindow())
    }
}

private struct TranslucentWindow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .containerBackground(.thickMaterial, for: .window)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

// MARK: - Page header

/// Large rounded title with a monospaced detail line, at the top of the content well.
struct PageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(CockpitTheme.Fonts.title)
                .lineLimit(1)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(CockpitTheme.Fonts.captionMono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }
}

extension View {
    /// The page shows its own large header, so the toolbar keeps only its controls.
    func hiddenToolbarTitle() -> some View {
        toolbar(removing: .title)
    }
}

// MARK: - Content well

extension View {
    /// The main content sits in a rounded, slightly recessed well on the window material.
    func contentWell() -> some View {
        modifier(ContentWell())
    }
}

private struct ContentWell: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: CockpitTheme.Metrics.wellRadius, style: .continuous)
        content
            .background(shape.fill(Color.black.opacity(colorScheme == .dark ? 0.18 : 0.045)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(wellStroke, lineWidth: 1))
            .padding(CockpitTheme.Metrics.wellInset)
    }

    private var wellStroke: LinearGradient {
        colorScheme == .dark
            ? LinearGradient(colors: [.white.opacity(0.06), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom)
            : LinearGradient(colors: [.black.opacity(0.07), .white.opacity(0.5)], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Glass surface

extension View {
    /// Card or panel surface: soft fill, a light sheen from the top left and a hairline gradient rim.
    func glassSurface(
        radius: CGFloat = CockpitTheme.Metrics.cardRadius,
        isHighlighted: Bool = false,
        isSelected: Bool = false
    ) -> some View {
        modifier(GlassSurface(radius: radius, isHighlighted: isHighlighted, isSelected: isSelected))
    }
}

private struct GlassSurface: ViewModifier {
    let radius: CGFloat
    let isHighlighted: Bool
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = colorScheme == .dark
        content
            .background {
                ZStack {
                    // The shadow sits on a plain shape: SwiftUI can draw it from the outline alone.
                    shape
                        .fill(fill(dark: dark))
                        .shadow(
                            color: .black.opacity(isHighlighted ? (dark ? 0.35 : 0.12) : (dark ? 0.18 : 0.04)),
                            radius: isHighlighted ? 14 : 4,
                            y: isHighlighted ? 6 : 1
                        )
                    // Sheen and gradient rim are rendered together on the GPU. As separate gradient
                    // shapes, Core Animation rasterized them on the CPU for every card scrolled in.
                    ZStack {
                        if isSelected {
                            shape.fill(Color.accentColor.opacity(dark ? 0.16 : 0.08))
                        }
                        shape.fill(LinearGradient(
                            colors: [.white.opacity(dark ? 0.07 : 0.55), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        if isSelected {
                            shape.strokeBorder(Color.accentColor, lineWidth: 2)
                        } else {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: dark
                                        ? [.white.opacity(isHighlighted ? 0.32 : 0.18), .white.opacity(0.04)]
                                        : [.white.opacity(0.9), .black.opacity(isHighlighted ? 0.14 : 0.07)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                        }
                    }
                    .drawingGroup()
                }
            }
    }

    private func fill(dark: Bool) -> Color {
        let raised = isHighlighted || isSelected
        return dark ? Color.white.opacity(raised ? 0.1 : 0.07) : Color.white.opacity(raised ? 0.92 : 0.72)
    }
}

// MARK: - Controls

/// Capsule button, 32 pt high. Liquid Glass on macOS 26+, a tinted fill before.
struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        PillLabel(configuration: configuration, prominent: prominent)
    }

    private struct PillLabel: View {
        let configuration: Configuration
        let prominent: Bool
        @State private var isHovered = false

        var body: some View {
            let label = configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .frame(height: CockpitTheme.Metrics.controlHeight)
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(CockpitTheme.Motion.fast, value: configuration.isPressed)

            if #available(macOS 26, *) {
                label.glassEffect(
                    prominent ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                    in: Capsule()
                )
            } else {
                label
                    .background(
                        Capsule().fill(prominent
                            ? AnyShapeStyle(Color.accentColor.opacity(isHovered ? 0.9 : 1))
                            : AnyShapeStyle(Color.secondary.opacity(isHovered ? 0.2 : 0.12)))
                    )
                    .onHover { hovering in
                        withAnimation(CockpitTheme.Motion.smooth) { isHovered = hovering }
                    }
            }
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static var pillProminent: PillButtonStyle { PillButtonStyle(prominent: true) }
}

// MARK: - Motion

extension View {
    /// Fades and scales the view in the first time it appears (respects Reduce Motion).
    func appearEffect(delay: Double = 0, isEnabled: Bool = true) -> some View {
        modifier(AppearEffect(delay: delay, isEnabled: isEnabled))
    }
}

private struct AppearEffect: ViewModifier {
    let delay: Double
    var isEnabled = true
    @State private var isVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown = isVisible || reduceMotion || !isEnabled
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.95)
            .onAppear {
                guard isEnabled, !isVisible else { return }
                withAnimation(CockpitTheme.Motion.spring.delay(delay)) { isVisible = true }
            }
    }
}
