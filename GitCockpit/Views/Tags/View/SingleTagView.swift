import GitCockpitCore
import SwiftUI

struct SingleTagView: View {
    enum Size { case small, regular }

    var tag: TagModel
    var size: Size = .regular

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tag.color.color)
                .frame(width: size == .small ? 6 : 8, height: size == .small ? 6 : 8)
            Text(tag.name)
                .lineLimit(1)
        }
        .font(size == .small ? .caption2.weight(.medium) : .callout.weight(.medium))
        .padding(.horizontal, size == .small ? 6 : 9)
        .padding(.vertical, size == .small ? 2 : 4)
        .background(tag.color.color.opacity(0.15), in: Capsule())
        .overlay(Capsule().strokeBorder(tag.color.color.opacity(0.35), lineWidth: 1))
    }
}

#Preview("Single Tag") {
    HStack {
        SingleTagView(tag: TagModel(id: 1, name: "Bugfix", red: 0.9, green: 0.3, blue: 0.2))
        SingleTagView(tag: TagModel(id: 2, name: "Swift", red: 0.95, green: 0.5, blue: 0.2), size: .small)
    }
    .padding()
}
