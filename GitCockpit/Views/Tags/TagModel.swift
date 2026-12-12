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
