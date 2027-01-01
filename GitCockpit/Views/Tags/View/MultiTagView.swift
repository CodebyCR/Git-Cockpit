import GitCockpitCore
import SwiftUI

/// Tags of a repository plus a button to change the ones assigned to it. Tags that come from its
/// cards are shown, but change only with the `#word` in the card.
struct MultiTagView: View {
    let tags: [TagModel]
    @Binding
    var assigned: [TagModel]

    @State private var showingPopover = false

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags) { tag in
                TagSearchButton(tag: tag)
            }

            EditTagsButton(isEmpty: tags.isEmpty) { showingPopover = true }
                .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
                    SelectTagPopupView(selectedTags: $assigned)
                }
        }
    }
}

/// Gray chip in the shape of a tag; the icon and the missing color tell it apart from the tags next to it.
private struct EditTagsButton: View {
    let isEmpty: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isEmpty ? "plus" : "pencil")
                    .imageScale(.small)
                Text(isEmpty ? "Add Tag" : "Edit")
                    .lineLimit(1)
            }
            // Same metrics as a regular `SingleTagView`.
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.primary.opacity(0.8))
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Color.primary.opacity(isHovered ? 0.2 : 0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
        .help("Change the tags of this project")
        .accessibilityLabel(isEmpty ? Text("Add Tag") : Text("Edit Tags"))
    }
}
