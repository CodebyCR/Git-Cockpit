//
//  GraphProjectCard.swift
//  Git Cockpit
//
//  The card of a project in the graph view: its icon from the library, its name and how much is open.
//  `GraphScene` draws it once into a texture.
//

import SwiftUI

struct GraphProjectCard: View {
    static let size = CGSize(width: 200, height: 60)
    static let cornerRadius: CGFloat = 13

    let name: String
    let openCards: Int
    /// The project's color in the graph; its open cards have a lighter shade of it.
    let color: Color

    @Environment(\.colorScheme)
    private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            RepositoryIcon(name: name, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .lineLimit(openCards > 0 ? 1 : 2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                if openCards > 0 {
                    Text("\(openCards) open")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.6))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(width: Self.size.width, height: Self.size.height)
        // Opaque: the texture has no transparent parts, the mesh has the rounded corners.
        .background(color.opacity(colorScheme == .dark ? 0.2 : 0.14))
        .background(colorScheme == .dark ? Color(white: 0.17) : Color.white)
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(color, lineWidth: 3)
        }
    }
}
