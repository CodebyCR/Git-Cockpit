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
                SelectTagPopupView(selectedTags: $assigned)
            }
        }
    }
}
