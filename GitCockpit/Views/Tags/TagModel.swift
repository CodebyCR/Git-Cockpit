//
//  TagModel.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 17.03.24.
//

import GitCockpitCore
import SwiftUI

/// Tags are stored in the shared SQLite database (see `GitCockpitCore.Tag`).
typealias TagModel = Tag

nonisolated struct ColorComponents: Codable, Hashable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }

    static func fromColor(_ color: Color) -> ColorComponents {
        let resolved = color.getRGB()
        return ColorComponents(
            red: resolved.0,
            green: resolved.1,
            blue: resolved.2
        )
    }
}

nonisolated extension Tag {
    var color: ColorComponents {
        ColorComponents(red: red, green: green, blue: blue)
    }
}

// MARK: - Readability

nonisolated extension ColorComponents {
    /// Relative luminance after WCAG 2.1 (0 = black, 1 = white).
    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.212_6 * linear(red) + 0.715_2 * linear(green) + 0.072_2 * linear(blue)
    }

    /// Black or white text, whichever has the higher contrast ratio on this color. Because the chip
    /// is filled with the tag color, this holds in light and dark mode and on any window background.
    var readableText: Color {
        let contrastWithWhite = 1.05 / (luminance + 0.05)
        let contrastWithBlack = (luminance + 0.05) / 0.05
        return contrastWithBlack >= contrastWithWhite ? Color.black.opacity(0.85) : .white
    }
}

// MARK: - Tinted chip colors

nonisolated extension ColorComponents {
    static let white = ColorComponents(red: 1, green: 1, blue: 1)
    static let black = ColorComponents(red: 0, green: 0, blue: 0)
    /// Typical card surface in dark mode, used to estimate what is behind a translucent chip.
    static let darkSurface = ColorComponents(red: 0.17, green: 0.17, blue: 0.18)

    /// Linear blend: `amount` 0 keeps this color, 1 gives `other`.
    func mixed(with other: ColorComponents, amount: Double) -> ColorComponents {
        ColorComponents(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount
        )
    }

    /// WCAG contrast ratio between two colors (1…21).
    func contrast(with other: ColorComponents) -> Double {
        let (lighter, darker) = luminance > other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The same hue, darkened (light background) or lightened (dark background) just enough to reach
    /// `minimum` contrast. Saturated hues stay recognizable; only yellow-ish ones need noticeable help.
    func readable(on background: ColorComponents, minimum: Double = 4.5) -> ColorComponents {
        let target: ColorComponents = background.luminance > 0.4 ? .black : .white
        var candidate = self
        var amount = 0.0
        while candidate.contrast(with: background) < minimum, amount < 1 {
            amount += 0.05
            candidate = mixed(with: target, amount: amount)
        }
        return candidate
    }

    /// Colors of a tinted tag chip: text in the tag's hue, a rim in the hue and a lighter,
    /// translucent fill of the same hue.
    struct ChipColors {
        let text: Color
        let rim: Color
        let fill: Color
    }

    func chipColors(dark: Bool) -> ChipColors {
        // Lighter version of the hue, laid over the surface semi-transparently.
        let tint = mixed(with: .white, amount: dark ? 0.25 : 0.55)
        let fillOpacity = dark ? 0.24 : 0.5
        let surface: ColorComponents = dark ? .darkSurface : .white
        let estimatedBackground = surface.mixed(with: tint, amount: fillOpacity)
        let text = readable(on: estimatedBackground)
        return ChipColors(
            text: text.color,
            // The rim uses the readable shade too, so very dark (or light) tag colors keep a visible edge.
            rim: text.color.opacity(dark ? 0.65 : 0.55),
            fill: tint.color.opacity(fillOpacity)
        )
    }
}

/// Distinct, saturated colors for new tags (Apple system hues).
nonisolated enum TagPalette {
    static let colors: [ColorComponents] = [
        ColorComponents(red: 1.00, green: 0.23, blue: 0.19),  // red
        ColorComponents(red: 1.00, green: 0.58, blue: 0.00),  // orange
        ColorComponents(red: 1.00, green: 0.80, blue: 0.00),  // yellow
        ColorComponents(red: 0.20, green: 0.78, blue: 0.35),  // green
        ColorComponents(red: 0.00, green: 0.78, blue: 0.75),  // mint
        ColorComponents(red: 0.19, green: 0.69, blue: 0.78),  // teal
        ColorComponents(red: 0.00, green: 0.48, blue: 1.00),  // blue
        ColorComponents(red: 0.35, green: 0.34, blue: 0.84),  // indigo
        ColorComponents(red: 0.69, green: 0.32, blue: 0.87),  // purple
        ColorComponents(red: 1.00, green: 0.18, blue: 0.33),  // pink
        ColorComponents(red: 0.64, green: 0.52, blue: 0.37),  // brown
        ColorComponents(red: 0.56, green: 0.56, blue: 0.58),  // gray
    ]

    /// The first palette color no tag uses yet (or a random one once all are taken).
    static func next(avoiding tags: [TagModel]) -> ColorComponents {
        let used = Set(tags.map(\.color))
        return colors.first { !used.contains($0) } ?? colors.randomElement()!
    }
}
