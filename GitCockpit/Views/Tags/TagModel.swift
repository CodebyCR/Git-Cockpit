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

struct ColorComponents: Codable, Hashable {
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

extension Tag {
    var color: ColorComponents {
        ColorComponents(red: red, green: green, blue: blue)
    }
}

// MARK: - Readability

extension ColorComponents {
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

/// Distinct, saturated colors for new tags (Apple system hues).
enum TagPalette {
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
