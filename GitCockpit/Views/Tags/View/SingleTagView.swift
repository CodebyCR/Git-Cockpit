import GitCockpitCore
import SwiftUI

struct SingleTagView: View {
    enum Size { case small, regular }

    var tag: TagModel
    var size: Size = .regular

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(tag.name)
            .lineLimit(1)
            .font(.system(size: size == .small ? 10.5 : 12, weight: .semibold, design: .rounded))
            .foregroundStyle(tag.color.readableText)
            .padding(.horizontal, size == .small ? 7 : 9)
            .padding(.vertical, size == .small ? 2 : 3.5)
            .background {
                // Filled with the tag color, so the text contrast does not depend on the surface below.
                Capsule()
                    .fill(tag.color.color)
                    .overlay(Capsule().fill(LinearGradient(
                        colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .bottom
                    )))
            }
            .overlay(
                Capsule().strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.2) : Color.black.opacity(0.1),
                    lineWidth: 0.5
                )
            )
            .fixedSize()
            .help(tag.name)
            .accessibilityLabel(Text("Tag \(tag.name)"))
    }
}

/// A tag chip that searches for the tag when clicked.
struct TagSearchButton: View {
    let tag: TagModel
    var size: SingleTagView.Size = .regular

    @Environment(AppDataStore.self)
    private var dataStore
    @State private var isHovered = false

    var body: some View {
        Button {
            dataStore.search(for: tag)
        } label: {
            SingleTagView(tag: tag, size: size)
                .brightness(isHovered ? 0.06 : 0)
                .scaleEffect(isHovered ? 1.06 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
        .help("Search for “\(tag.name)”")
        .accessibilityHint(Text("Searches for repositories with this tag"))
    }
}

#Preview("Single Tag") {
    HStack {
        SingleTagView(tag: TagModel(id: 1, name: "Bugfix", red: 0.9, green: 0.3, blue: 0.2))
        SingleTagView(tag: TagModel(id: 2, name: "Swift", red: 0.95, green: 0.5, blue: 0.2), size: .small)
    }
    .padding()
}
