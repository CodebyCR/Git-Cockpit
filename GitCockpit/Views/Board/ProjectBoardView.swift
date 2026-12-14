//
//  ProjectBoardView.swift
//  Git Cockpit
//
//  One project (RepositoryWrapper) in the main window's detail column: kanban board, notes and
//  Project-Info insights as tabs.
//

import GitCockpitCore
import SwiftUI

struct ProjectDetailView: View {
    let repositoryID: Int64

    @Environment(\.openURL)
    private var openURL
    @Environment(AppDataStore.self)
    private var dataStore

    @State private var cards: [Card] = []
    @State private var agentEntries: [AgentEntry] = []
    @State private var editingCard: Card?
    @State private var viewingEntry: AgentEntry?
    @State private var isSyncing = false
    @State private var errorMessage: String?

    private var wrapper: RepositoryWrapper? {
        dataStore.wrapper(id: repositoryID)
    }

    var body: some View {
        Group {
            if let wrapper {
                VStack(spacing: 0) {
                    PageHeader(title: wrapper.name, subtitle: subtitle(for: wrapper))
                    if let errorMessage {
                        errorBanner(errorMessage)
                    }

                    switch dataStore.projectTab {
                    case .board:
                        board
                    case .notes:
                        ProjectNotesView(wrapper: wrapper)
                    case .insights:
                        if let path = wrapper.localPath {
                            ProjectInsightsView(path: path)
                        } else {
                            ContentUnavailableView(
                                "No local clone",
                                systemImage: "chart.bar.xaxis",
                                description: Text("Insights are computed from the files of a local clone.")
                            )
                        }
                    }
                }
                .contentWell()
                .navigationTitle(wrapper.name)
                .hiddenToolbarTitle()
                .toolbar { toolbar(wrapper) }
            } else {
                ContentUnavailableView("Project not found", systemImage: "questionmark.folder")
            }
        }
        .onAppear(perform: loadCards)
        .onChange(of: repositoryID) { loadCards() }
        .onChange(of: dataStore.revision) { loadCards() }
        .task(id: repositoryID) { await syncIssues(silently: true) }
        .sheet(item: $editingCard) { card in
            CardEditorView(card: card, wrapper: wrapper) { message in
                errorMessage = message
                loadCards()
            }
        }
        .sheet(item: $viewingEntry) { entry in
            AgentEntryDetailView(
                entry: entry,
                cardTitle: entry.cardID.flatMap { cardTitles[$0] },
                baseDirectory: wrapper?.localPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                onDelete: { deleteAgentEntry(entry) }
            )
        }
    }

    // MARK: Board

    private var board: some View {
        GeometryReader { proxy in
            // Columns share the window width and only scroll once they would get narrower than 240 pt.
            // The agents column comes after the card columns.
            let statuses = CardStatus.allCases
            let columnCount = statuses.count + 1
            let spacing: CGFloat = 12
            let available = proxy.size.width - 32 - spacing * CGFloat(columnCount - 1)
            let columnWidth = max(240, available / CGFloat(columnCount))

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(statuses) { status in
                        BoardColumnView(
                            status: status,
                            cards: cards.filter { $0.status == status },
                            width: columnWidth,
                            onAdd: { title in addCard(title, status: status) },
                            onDrop: { cardID, targetID in move(cardID, to: status, before: targetID) },
                            onOpen: { editingCard = $0 }
                        )
                    }

                    AgentColumnView(
                        entries: agentEntries,
                        cardTitles: cardTitles,
                        width: columnWidth,
                        onOpen: { viewingEntry = $0 }
                    )
                }
                .padding()
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
        }
    }

    private func subtitle(for wrapper: RepositoryWrapper) -> String {
        wrapper.githubFullName ?? wrapper.localPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
    }

    private func availableTabs(for wrapper: RepositoryWrapper) -> [ProjectTab] {
        wrapper.localPath == nil ? [.board, .notes] : ProjectTab.allCases
    }

    @ToolbarContentBuilder
    private func toolbar(_ wrapper: RepositoryWrapper) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                dataStore.closeProject()
            } label: {
                Label("Back to Library", systemImage: "chevron.left")
            }
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to the library (⌘[)")
        }

        ToolbarItem(placement: .principal) {
            @Bindable var dataStore = dataStore
            Picker("View", selection: $dataStore.projectTab) {
                ForEach(availableTabs(for: wrapper)) { tab in
                    Label(tab.title, systemImage: tab.systemImage).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
        }

        ToolbarItemGroup {
            if dataStore.projectTab == .insights, let path = wrapper.localPath {
                Button {
                    Task { await dataStore.loadInsights(for: path, force: true) }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(dataStore.insightsInProgress.contains(path))
                .help("Count the lines again")
            }

            if wrapper.githubFullName != nil {
                Button {
                    Task { await syncIssues(silently: false) }
                } label: {
                    Label("Sync issues", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSyncing)
                .help("Fetch the state of linked GitHub issues")
            }

            if let url = wrapper.githubURL {
                // A Link renders as a tiny clipped glyph in the toolbar; a Button matches the other items.
                Button {
                    openURL(url)
                } label: {
                    Label("Open on GitHub", systemImage: "safari")
                }
                .help("Open on GitHub")
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") { errorMessage = nil }
                .buttonStyle(.borderless)
        }
        .padding(8)
        .foregroundStyle(.white)
        .background(.red.opacity(0.85))
    }

    // MARK: Actions

    private var cardTitles: [Int64: String] {
        Dictionary(cards.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    /// Cards and the agents column; MCP writes arrive through `dataStore.revision`.
    private func loadCards() {
        cards = (try? dataStore.store.cards(repositoryID: repositoryID)) ?? []
        agentEntries = (try? dataStore.store.agentEntries(repositoryID: repositoryID)) ?? []
    }

    private func deleteAgentEntry(_ entry: AgentEntry) {
        do {
            try dataStore.store.deleteAgentEntry(id: entry.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        dataStore.reload()
    }

    private func addCard(_ title: String, status: CardStatus) {
        do {
            try dataStore.store.addCard(repositoryID: repositoryID, title: title, status: status)
            dataStore.reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Moves a card into `status`, in front of `targetID` (or to the end of the column).
    private func move(_ cardID: Int64, to status: CardStatus, before targetID: Int64?) {
        guard cardID != targetID else { return }
        // The store removes the moving card before inserting, so compute the index without it.
        let column = cards.filter { $0.status == status && $0.id != cardID }
        let index = targetID.flatMap { id in column.firstIndex { $0.id == id } }

        Task {
            do {
                try await dataStore.issues.moveCard(cardID, to: status, index: index)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            dataStore.reload()
        }
    }

    private func syncIssues(silently: Bool) async {
        guard wrapper?.githubFullName != nil,
              cards.contains(where: \.hasIssue)
        else { return }

        isSyncing = true
        defer { isSyncing = false }
        do {
            try await dataStore.issues.syncIssueStates(repositoryID: repositoryID)
        } catch {
            if !silently { errorMessage = error.localizedDescription }
        }
        dataStore.reload()
    }
}

// MARK: - Column

private struct BoardColumnView: View {
    let status: CardStatus
    let cards: [Card]
    var width: CGFloat = 260
    let onAdd: (String) -> Void
    /// Dropped card id and the card it was dropped onto (nil = end of column).
    let onDrop: (Int64, Int64?) -> Void
    let onOpen: (Card) -> Void

    @State private var newTitle = ""
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(status.tint)
                    .frame(width: 8, height: 8)
                Text(LocalizedStringKey(status.title))
                    .font(.headline)
                Text("\(cards.count)")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(cards) { card in
                        CardView(card: card)
                            .onTapGesture { onOpen(card) }
                            .draggable(String(card.id)) {
                                CardView(card: card).frame(width: 240).opacity(0.9)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first.flatMap(Int64.init) else { return false }
                                onDrop(id, card.id)
                                return true
                            }
                    }

                    if cards.isEmpty {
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

            TextField("Add card…", text: $newTitle)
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
}

// MARK: - Card

private struct CardView: View {
    let card: Card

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
