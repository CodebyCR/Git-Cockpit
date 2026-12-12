import GitCockpitCore
import SwiftUI

/// Tags of a repository plus a button to change them.
struct MultiTagView: View {
    @Binding
    var tags: [TagModel]

    @State private var showingPopover = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tags) { tag in
                TagSearchButton(tag: tag)
            }

            Button {
                showingPopover = true
            } label: {
                Label(tags.isEmpty ? "Add Tag" : "Edit", systemImage: tags.isEmpty ? "plus" : "pencil")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
                SelectTagPopupView(selectedTags: $tags)
            }
        }
    }
}
