//
//  ColorExtension.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 17.03.24.
//
import SwiftUI

nonisolated extension Color {

    static func random() -> Color {
        let red = Double.random(in: 0..<1)
        let green = Double.random(in: 0..<1)
        let blue = Double.random(in: 0..<1)
        return Color(red: red, green: green, blue: blue)
    }

    /// sRGB components. Works for grayscale and dynamic colors too
    /// (reading `cgColor.components` directly crashed for grayscale colors with only two components).
    func getRGB() -> (red: Double, green: Double, blue: Double) {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else {
            return (0, 0, 0)
        }
        return (Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent))
    }

    func toHex() -> String {
        let (red, green, blue) = getRGB()
        return "#" + [red, green, blue].map { component in
            let byte = String(min(max(Int(component * 255), 0), 255), radix: 16, uppercase: true)
            return byte.count == 1 ? "0" + byte : byte
        }.joined()
    }

    static func fromHex(_ hex: consuming String) -> Color {
        var hex = hex
        if hex.hasPrefix("#") {
            hex.remove(at: hex.startIndex)
        }
        if hex.count != 6 {
            return Color.white
        }
        guard let rgb = UInt64(hex, radix: 16) else {
            return Color.white
        }
        return Color(
            red: Double((rgb & 0xFF0000) >> 16) / 255.0,
            green: Double((rgb & 0x00FF00) >> 8) / 255.0,
            blue: Double(rgb & 0x0000FF) / 255.0
        )
    }
}
