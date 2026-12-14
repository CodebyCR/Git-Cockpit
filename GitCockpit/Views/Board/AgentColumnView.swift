//
//  AgentColumnView.swift
//  Git Cockpit
//
//  The agents column of a project's board: handoffs, plans, intermediate states and reports that
//  agents (Claude Code via the MCP server) store, so a later session or a human can continue.
//

import GitCockpitCore
import SwiftUI

struct AgentColumnView: View {
    let entries: [AgentEntry]
    /// Card titles by id, to show what an entry belongs to.
    let cardTitles: [Int64: String]
    var width: CGFloat = 260
    let onOpen: (AgentEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.purple)
                Text("Agents")
                    .font(.headline)
                Text("\(entries.count)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
            }
            .help("Handoffs, plans and reports agents left via the Git Cockpit MCP server")

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(entries) { entry in
                        AgentEntryCard(entry: entry, cardTitle: entry.cardID.flatMap { cardTitles[$0] })
                            .onTapGesture { onOpen(entry) }
                    }

                    if entries.isEmpty {
                        Text("Agents such as Claude Code leave handoffs, plans and reports here via MCP.")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(10)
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
        }
        .padding(10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: CockpitTheme.Metrics.cardRadius, style: .continuous)
                .fill(Color.purple.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CockpitTheme.Metrics.cardRadius, style: .continuous)
                .strokeBorder(Color.purple.opacity(0.12))
        )
    }
}

// MARK: - Entry card

private struct AgentEntryCard: View {
    let entry: AgentEntry
    let cardTitle: String?

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AgentKindBadge(kind: entry.kind)
                Spacer(minLength: 0)
                Text(entry.updatedAt, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(entry.title)
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)

            if !entry.content.isEmpty {
                Text(entry.content)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            if entry.agent != nil || cardTitle != nil {
                HStack(spacing: 8) {
                    if let agent = entry.agent {
                        Label(agent, systemImage: "cpu")
                            .lineLimit(1)
                    }
                    if let cardTitle {
                        Label(cardTitle, systemImage: "rectangle.portrait")
                            .lineLimit(1)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .glassSurface(radius: 12, isHighlighted: isHovered)
        .scaleEffect(isHovered ? 1.015 : 1)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
    }
}

struct AgentKindBadge: View {
    let kind: AgentEntryKind

    var body: some View {
        Label(LocalizedStringKey(kind.title), systemImage: kind.systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(kind.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(kind.tint.opacity(0.14), in: Capsule())
    }
}

extension AgentEntryKind {
    var systemImage: String {
        switch self {
        case .handoff: "arrow.right.arrow.left"
        case .plan: "list.bullet.clipboard"
        case .status: "gauge.with.dots.needle.50percent"
        case .report: "doc.text.magnifyingglass"
        case .note: "note.text"
        }
    }

    var tint: Color {
        switch self {
        case .handoff: .purple
        case .plan: .blue
        case .status: .orange
        case .report: .green
        case .note: .gray
        }
    }
}

// MARK: - Detail

/// One agent entry: Markdown rendered like a README, JSON and text as monospaced text.
struct AgentEntryDetailView: View {
    let entry: AgentEntry
    let cardTitle: String?
    /// Folder relative links and images resolve against (the project's clone).
    let baseDirectory: URL?
    let onDelete: () -> Void

    @Environment(\.dismiss)
    private var dismiss
    @Environment(\.openURL)
    private var openURL

    @State private var isConfirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(20)
            Divider()
            ScrollView {
                content
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
                .padding(16)
        }
        .frame(minWidth: 560, idealWidth: 680, minHeight: 420, idealHeight: 620)
        .confirmationDialog("Delete “\(entry.title)”?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                onDelete()
                dismiss()
            }
        } message: {
            Text("The entry is removed from the agents column.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            AgentKindBadge(kind: entry.kind)
            Text(entry.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            HStack(spacing: 12) {
                Label {
                    Text(entry.updatedAt, format: .dateTime.day().month().year().hour().minute())
                } icon: {
                    Image(systemName: "clock")
                }
                if let agent = entry.agent {
                    Label(agent, systemImage: "cpu")
                }
                if let cardTitle {
                    Label(cardTitle, systemImage: "rectangle.portrait")
                        .lineLimit(1)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if let session = entry.session {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                    Text(session)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if entry.content.isEmpty {
            Text("No content.")
                .foregroundStyle(.secondary)
        } else if entry.format == .markdown {
            ReadmeWebView(
                markdown: entry.content,
                baseDirectory: baseDirectory ?? FileManager.default.temporaryDirectory
            )
        } else {
            Text(entry.format == .json ? Self.prettyJSON(entry.content) : entry.content)
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        HStack {
            Button("Delete…", role: .destructive) { isConfirmingDelete = true }
            Spacer()
            Button("Copy", systemImage: "doc.on.doc") { copyToPasteboard(entry.content) }
            if let url = entry.sessionURL {
                Button("Open Session", systemImage: "arrow.up.forward.app") { openURL(url) }
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private static func prettyJSON(_ text: String) -> String {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: options)
        else { return text }
        return String(bytes: data, encoding: .utf8) ?? text
    }
}
