//
//  GraphInspector.swift
//  Git Cockpit
//
//  Details of the node selected in the graph, and everything it is connected to.
//

import GitCockpitCore
import SwiftUI

struct GraphInspector: View {
    let model: GraphModel
    let node: ProjectGraph.Node
    let onSelect: (String) -> Void
    let onOpen: () -> Void
    let onEdit: (Int64) -> Void

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var card: Card?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                actions
                if let card, !card.body.isEmpty {
                    Text(card.body)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(14)
                        .textSelection(.enabled)
                }
                connections
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Reads the card again after an edit, too.
        .task(id: "\(node.id) \(dataStore.revision)") {
            card = node.cardID.flatMap { try? dataStore.store.card(id: $0) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(node.kind == .tag ? "#" + node.title : node.title)
                    .font(.headline)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Close", systemImage: "xmark") { model.selectedID = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Clear the selection (Esc)")
            }
            if let url = node.url {
                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let fullName = node.githubFullName {
                Text(fullName).font(CockpitTheme.Fonts.captionMono).foregroundStyle(.secondary)
            }
            if let status = node.status, let column = dataStore.column(status) {
                HStack(spacing: 8) {
                    Label {
                        Text(column.title)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(column.color.swiftUIColor).imageScale(.small)
                    }
                    .font(.caption)
                    if let card, let number = card.issueNumber {
                        IssueBadge(number: number, state: card.issueState, url: card.issueURL)
                    }
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            Button(
                node.kind == .tag ? "Show Projects" : node.kind == .reference ? "Open Page" : "Open Board", action: onOpen
            )
            if let id = node.cardID {
                Button("Edit Card…") { onEdit(id) }
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private var connections: some View {
        let edges = model.edges(at: node.id)
        if !edges.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connections").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(edges) { edge in
                    let otherID = edge.source == node.id ? edge.target : edge.source
                    if let other = model.node(otherID) {
                        ConnectionRow(edge: edge, from: node.id, other: other) { onSelect(otherID) }
                    }
                }
            }
        }
    }
}

private struct ConnectionRow: View {
    let edge: ProjectGraph.Edge
    let from: String
    let other: ProjectGraph.Node
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: other.kind.systemImage)
                    .foregroundStyle(edge.kind.color)
                    .imageScale(.small)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(edge.relation(from: from)).font(.caption2).foregroundStyle(.secondary)
                    Text(other.title).font(.callout).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                .primary.opacity(isHovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        // Why there is a connection: the matched text or the file.
        .help(edge.evidence ?? "")
    }
}
