//
//  BoardColumnView.swift
//  Git Cockpit
//
//  One column of a project's board with its cards, and the button that adds a column.
//

import GitCockpitCore
import SwiftUI

// MARK: - Column

/// What a column's header menu can do; nil hides the entry (no neighbor, a built-in column).
struct ColumnActions {
    let rename: () -> Void
    let recolor: (ColumnColor) -> Void
    let moveLeft: (() -> Void)?
    let moveRight: (() -> Void)?
    let delete: (() -> Void)?
}

struct BoardColumnView: View {
    let column: BoardColumn
    let cards: [Card]
    var cardTags: [Int64: [TagModel]] = [:]
    var width: CGFloat = 260
    var selectedCardID: Int64?
    var addField: FocusState<CardStatus?>.Binding
    var isLoadingIssues = false
    /// Only used by the "GitHub Issues" column.
    var onLoadIssues: () -> Void = {}
    let onAdd: (String) -> Void
    /// Dropped card id and the card it was dropped onto (nil = end of column).
    let onDrop: (Int64, Int64?) -> Void
    let onOpen: (Card) -> Void
    let columnActions: ColumnActions

    @State private var newTitle = ""

    private var status: CardStatus { column.key }
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(column.color.swiftUIColor)
                    .frame(width: 8, height: 8)
                Text(column.title)
                    .font(.headline)
                Text("\(cards.count)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
                if status == .issues {
                    loadIssuesButton
                }
                columnMenu
            }
            .contextMenu { columnMenuItems }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(cards) { card in
                            CardView(card: card, tags: cardTags[card.id] ?? [], isSelected: card.id == selectedCardID)
                                .onTapGesture { onOpen(card) }
                                .draggable(String(card.id)) {
                                    CardView(card: card, tags: cardTags[card.id] ?? []).frame(width: 240).opacity(0.9)
                                }
                                .dropDestination(for: String.self) { items, _ in
                                    guard let id = items.first.flatMap(Int64.init) else { return false }
                                    onDrop(id, card.id)
                                    return true
                                }
                        }

                        if cards.isEmpty, status == .issues {
                            Text("Load the open issues of the GitHub repository and sort them into the board.")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .padding(.horizontal, 8)
                        } else if cards.isEmpty {
                            Text("Drop cards here")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                                        .foregroundStyle(.quaternary)
                                )
                        }
                    }
                    .padding(.vertical, 2)
                }
                // Keeps the card picked with the arrow keys in view.
                .onChange(of: selectedCardID) { _, id in
                    guard let id, cards.contains(where: { $0.id == id }) else { return }
                    withAnimation(CockpitTheme.Motion.fast) { proxy.scrollTo(id) }
                }
            }

            // Cards of the issues column come from GitHub; new ones are added in the other columns.
            if status != .issues {
                addCardField
            }
        }
        .padding(10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: CockpitTheme.Metrics.cardRadius, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CockpitTheme.Metrics.cardRadius, style: .continuous)
                .strokeBorder(isTargeted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.05))
        )
        .animation(CockpitTheme.Motion.fast, value: isTargeted)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first.flatMap(Int64.init) else { return false }
            onDrop(id, nil)
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var columnMenu: some View {
        Menu {
            columnMenuItems
        } label: {
            Label("Column", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Rename, recolor, move or delete this column")
    }

    @ViewBuilder
    private var columnMenuItems: some View {
        Button("Rename…", systemImage: "pencil", action: columnActions.rename)
        Menu("Color") {
            ForEach(ColumnColor.allCases) { color in
                Button {
                    columnActions.recolor(color)
                } label: {
                    Label {
                        Text(color.title)
                    } icon: {
                        Image(systemName: color == column.color ? "checkmark.circle.fill" : "circle.fill")
                            .foregroundStyle(color.swiftUIColor)
                    }
                }
            }
        }
        Divider()
        Button("Move Left", systemImage: "arrow.left") { columnActions.moveLeft?() }
            .disabled(columnActions.moveLeft == nil)
        Button("Move Right", systemImage: "arrow.right") { columnActions.moveRight?() }
            .disabled(columnActions.moveRight == nil)
        Divider()
        Button("Delete Column", systemImage: "trash", role: .destructive) { columnActions.delete?() }
            .disabled(columnActions.delete == nil || !cards.isEmpty)
            .help(columnActions.delete == nil ? "Built-in column" : "Only empty columns can be deleted")
    }

    private var loadIssuesButton: some View {
        Button(action: onLoadIssues) {
            if isLoadingIssues {
                ProgressView().controlSize(.small)
            } else {
                Label("Load Issues", systemImage: "arrow.down.circle")
                    .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.borderless)
        .disabled(isLoadingIssues)
        .help("Load the open GitHub issues that have no card yet (⌥⌘L)")
    }

    private var addCardField: some View {
        TextField("Add card…", text: $newTitle)
            .focused(addField, equals: status)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .frame(height: CockpitTheme.Metrics.controlHeight)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .onSubmit {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                onAdd(title)
                newTitle = ""
            }
    }
}

// MARK: - Card

private struct CardView: View {
    let card: Card
    var tags: [TagModel] = []
    var isSelected = false

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.title)
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)

            if !card.body.isEmpty {
                Text(card.body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            if let number = card.issueNumber {
                IssueBadge(number: number, state: card.issueState, url: card.issueURL)
            }

            if !tags.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(tags) { TagSearchButton(tag: $0, size: .small) }
                }
            }
        }
        .padding(12)
        .glassSurface(radius: 12, isHighlighted: isHovered, isSelected: isSelected)
        .scaleEffect(isHovered ? 1.015 : 1)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
    }
}

// MARK: - Add column

/// The narrow column after the last one that adds a column to every board.
struct AddColumnButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Add Column", systemImage: "plus")
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help("Add a column to every project's board")
        .padding(.top, 10)
    }
}

// MARK: - Column prompts

/// Asks for the title of a new column, or a new title for an existing one.
struct ColumnPrompts: ViewModifier {
    @Binding var isAdding: Bool
    @Binding var isRenaming: Bool
    @Binding var title: String
    let onAdd: () -> Void
    let onRename: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("New Column", isPresented: $isAdding) {
                TextField("Title", text: $title)
                Button("Add", action: onAdd)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The column appears on every project's board.")
            }
            .alert("Rename Column", isPresented: $isRenaming) {
                TextField("Title", text: $title)
                Button("Rename", action: onRename)
                Button("Cancel", role: .cancel) {}
            }
    }
}
