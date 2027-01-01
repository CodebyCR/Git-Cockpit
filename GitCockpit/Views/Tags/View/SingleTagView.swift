import GitCockpitCore
import SwiftUI

struct SingleTagView: View {
    enum Size { case small, regular }

    var tag: TagModel
    var size: Size = .regular

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let colors = tag.color.chipColors(dark: colorScheme == .dark)
        Text(tag.name)
            .lineLimit(1)
            .font(.system(size: size == .small ? 10.5 : 12, weight: .semibold, design: .rounded))
            .foregroundStyle(colors.text)
            .padding(.horizontal, size == .small ? 7 : 9)
            .padding(.vertical, size == .small ? 2 : 3.5)
            .background(colors.fill, in: Capsule())
            .overlay(Capsule().strokeBorder(colors.rim, lineWidth: 1))
            // Only a tag wider than its container is cut off.
            .fixedSize(horizontal: false, vertical: true)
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
