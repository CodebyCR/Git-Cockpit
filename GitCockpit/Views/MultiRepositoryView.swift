//
//  MultiRepositoryView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 23.03.24.
//

import GitCockpitCore
import SwiftUI

/// Which repositories the library shows.
enum RepositoryScope: Hashable {
    case all
    case searchPath(String)
    case tag(Int64)
}

enum LibraryLayout: String, CaseIterable, Identifiable {
    case grid, list
    var id: Self { self }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case name, lastModified
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .name: "Name"
        case .lastModified: "Last Updated"
        }
    }
}

struct RepositoryLibraryView: View {
    let scope: RepositoryScope

    @Environment(AppDataStore.self)
    private var dataStore

    @AppStorage("library.layout") private var layout: LibraryLayout = .grid
    @AppStorage("library.sort") private var sort: LibrarySort = .name
    @AppStorage("library.inspector") private var showInspector = true

    @State private var selection: RepositoryModel.ID?
    @State private var isScrolling = false
    @State private var gridWidth: CGFloat = 0
    @FocusState private var isGridFocused: Bool

    private static let minCardWidth: CGFloat = 260
    private static let cardSpacing: CGFloat = 14
    private static let gridPadding: CGFloat = 20
    private let columns = [GridItem(.adaptive(minimum: minCardWidth, maximum: 400), spacing: cardSpacing)]

    /// Cards per row, computed the way the adaptive grid fits them.
    private var columnCount: Int {
        let available = gridWidth - 2 * Self.gridPadding
        return max(1, Int((available + Self.cardSpacing) / (Self.minCardWidth + Self.cardSpacing)))
    }

    // MARK: Data

    private var title: String {
        switch scope {
        case .all:
            String(localized: "All Repositories")
        case .searchPath(let path):
            URL(fileURLWithPath: path).lastPathComponent
        case .tag(let id):
            dataStore.tags.first { $0.id == id }?.name ?? String(localized: "Tag")
        }
    }

    private var scopedRepositories: [RepositoryModel] {
        switch scope {
        case .all:
            dataStore.repositories
        case .searchPath(let path):
            dataStore.repositories(inSearchPath: path)
        case .tag(let id):
            dataStore.tags.first { $0.id == id }.map(dataStore.repositories(withTag:)) ?? []
        }
    }

    /// Clones of the same upstream are shown as one entry.
    private var groups: [RepositoryGroup] {
        let groups = RepositoryGroup.make(from: scopedRepositories)
        switch sort {
        case .name:
            return groups.sorted { $0.primary.displayName.localizedStandardCompare($1.primary.displayName) == .orderedAscending }
        case .lastModified:
            return groups.sorted { ($0.primary.lastModified ?? .distantPast) > ($1.primary.lastModified ?? .distantPast) }
        }
    }

    /// Groups by the location of their newest clone.
    /// Only used for "All Repositories" sorted by name with more than one location.
    private func sections(of groups: [RepositoryGroup]) -> [LibrarySection] {
        guard case .all = scope, sort == .name, dataStore.searchPaths.count > 1 else {
            return [LibrarySection(id: "", title: nil, groups: groups)]
        }
        let paths = dataStore.searchPaths.map(\.path).sorted { $0.count > $1.count }
        let grouped = Dictionary(grouping: groups) { group in
            let path = group.primary.pathToRoot
            return paths.first { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } ?? ""
        }
        return grouped
            .map { path, groups in
                LibrarySection(
                    id: path,
                    title: path.isEmpty ? String(localized: "Other") : URL(fileURLWithPath: path).lastPathComponent,
                    subtitle: (path as NSString).abbreviatingWithTildeInPath,
                    groups: groups
                )
            }
            // Two locations can share a name (~/Code and /Volumes/Code). Without the path as a tie-breaker
            // their order came from the dictionary and changed on every render: the sections swapped
            // places ("flickered") whenever the store changed.
            .sorted { lhs, rhs in
                switch (lhs.title ?? "").localizedStandardCompare(rhs.title ?? "") {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: lhs.id < rhs.id
                }
            }
    }

    private var selectedRepository: RepositoryModel? {
        selection.flatMap { id in dataStore.repositories.first { $0.id == id } }
    }

    // MARK: Body

    var body: some View {
        let groups = groups
        VStack(spacing: 0) {
            // Its own frosted panel above the content well, right below the toolbar.
            if case .all = scope, !groups.isEmpty, !dataStore.searchPaths.isEmpty {
                RecentRepositoriesPanel(
                    groups: groups,
                    selection: selection,
                    onSelect: select,
                    onOpen: openBoard
                )
                .padding(.horizontal, CockpitTheme.Metrics.wellInset)
                .padding(.top, CockpitTheme.Metrics.wellInset)
            }
            VStack(spacing: 0) {
                PageHeader(title: title, subtitle: subtitle(groups))
                content(groups)
            }
            .contentWell()
        }
        .navigationTitle(title)
        .hiddenToolbarTitle()
        .toolbar { toolbar }
        // The menu bar's repository commands (⌘O, ⌘D, ⇧⌘R, …) act on this.
        .focusedSceneValue(\.selectedRepository, selectedRepository)
            .inspector(isPresented: inspectorBinding) {
                RepoInspectorView(
                    repository: selectedRepository,
                    clones: groups.first { $0.contains(selection) }?.clones ?? [],
                    onSelectClone: { selection = $0.id }
                )
                .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
            }
    }

    /// The inspector only appears while a repository is selected.
    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { showInspector && selectedRepository != nil },
            set: { showInspector = $0 }
        )
    }

    private func subtitle(_ groups: [RepositoryGroup]) -> String {
        let count = scopedRepositories.count
        var text = count == 1
            ? String(localized: "1 repository")
            : String(localized: "\(count) repositories")
        let duplicates = groups.filter(\.hasDuplicates).count
        if duplicates > 0 {
            text += " · " + String(localized: "\(duplicates) cloned more than once")
        }
        return text
    }

    @ViewBuilder
    private func content(_ groups: [RepositoryGroup]) -> some View {
        if dataStore.searchPaths.isEmpty {
            WelcomeView()
        } else if groups.isEmpty {
            if dataStore.isScanning {
                ProgressView("Scanning folders…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyScope
            }
        } else {
            switch layout {
            case .grid: grid(groups)
            case .list: table(groups)
            }
        }
    }

    @ViewBuilder
    private var emptyScope: some View {
        switch scope {
        case .tag:
            ContentUnavailableView(
                "No Tagged Repositories",
                systemImage: "tag",
                description: Text("Assign this tag to repositories in the inspector.")
            )
        default:
            ContentUnavailableView(
                "No Repositories Found",
                systemImage: "folder.badge.questionmark",
                description: Text("No git repositories were found in this folder.")
            )
        }
    }

    private func grid(_ groups: [RepositoryGroup]) -> some View {
        let sections = sections(of: groups)
        return ScrollViewReader { proxy in
            gridScrollView(sections)
                // Arrow keys move the selection, Return opens the board, Space toggles the inspector.
                .focusable()
                .focusEffectDisabled()
                .focused($isGridFocused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space, .escape]) { press in
                    handleKey(press.key, in: sections, proxy: proxy)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        }
    }

    private func gridScrollView(_ sections: [LibrarySection]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(sections) { section in
                    Section {
                        ForEach(Array(section.groups.enumerated()), id: \.element.id) { index, group in
                            card(for: group)
                                // Only the first screenful fades in. The lazy grid recreates cards while
                                // scrolling, and animating each of them again made scrolling feel sluggish.
                                .appearEffect(delay: Double(index) * 0.02, isEnabled: section.id == sections.first?.id && index < 12)
                        }
                    } header: {
                        if let title = section.title {
                            SectionHeader(
                                title: title,
                                subtitle: section.subtitle,
                                count: section.groups.count
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, Self.gridPadding)
            .padding(.bottom, 20)
            .padding(.top, 4)
            // No hover tests and hover animations for every card and chip on each scroll step.
            .allowsHitTesting(!isScrolling)
        }
        .onScrollPhaseChange { _, phase in
            if isScrolling != phase.isScrolling { isScrolling = phase.isScrolling }
        }
        .scrollContentBackground(.hidden)
        .background {
            // Clicking empty space clears the selection.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { selection = nil }
        }
    }

    private func card(for group: RepositoryGroup) -> some View {
        // A selected clone of the group is shown on the card; otherwise the newest one.
        let repository = group.clones.first { $0.id == selection } ?? group.primary
        return SingleRepositoryView(
            repository: repository,
            tags: dataStore.tags(for: repository),
            openCards: dataStore.openCardCount(for: repository),
            cloneCount: group.clones.count,
            isSelected: group.contains(selection)
        )
        // Drag onto a tag in the sidebar to tag the repository.
        .draggable(repository.pathToRoot) {
            Label(repository.displayName, systemImage: "folder")
                .padding(8)
                .background(.regularMaterial, in: Capsule())
        }
        .onTapGesture(count: 2) { openBoard(for: repository) }
        .onTapGesture { select(repository) }
        .accessibilityAction { select(repository) }
        .accessibilityAction(named: "Open Notes & Board") { openBoard(for: repository) }
        .contextMenu { RepositoryActions(repository: repository) }
    }

    private func table(_ groups: [RepositoryGroup]) -> some View {
        Table(groups.map(RepositoryRow.init), children: \.children, selection: $selection) {
            TableColumn("Name") { row in
                HStack(spacing: 8) {
                    RepositoryIcon(name: row.repository.displayName, size: 22)
                    Text(row.repository.displayName)
                        .fontWeight(row.isClone ? .regular : .medium)
                    if let count = row.cloneCount {
                        CloneBadge(count: count)
                    }
                }
            }
            .width(min: 160, ideal: 230)

            TableColumn("Branch") { row in
                Text(row.repository.currentBranch ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 120)

            TableColumn("Remote") { row in
                Text(row.repository.gitHubFullName ?? row.repository.remoteHost ?? "—")
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
            }
            .width(min: 90, ideal: 170)

            TableColumn("Tags") { row in
                TagStrip(tags: dataStore.tags(for: row.repository), limit: 2)
                    // Table reuses row views while scrolling and can lose environment objects on the
                    // way (crash: "No Observable object of type AppDataStore found"). The tag chips
                    // read the store from the environment, so the cell sets it itself.
                    .environment(dataStore)
            }
            .width(min: 80, ideal: 140)

            TableColumn("Location") { row in
                Text(row.repository.abbreviatedPath)
                    .foregroundStyle(.secondary)
                    .truncationMode(.head)
                    .help(row.repository.pathToRoot)
            }

            TableColumn("Updated") { row in
                if let date = row.repository.lastModified {
                    Text(date, format: .relative(presentation: .named))
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 110)
        }
        .contextMenu(forSelectionType: RepositoryModel.ID.self) { ids in
            if let id = ids.first, let repository = dataStore.repositories.first(where: { $0.id == id }) {
                RepositoryActions(repository: repository)
                    .environment(dataStore)
            }
        } primaryAction: { ids in
            // Double click / Return opens the board.
            if let id = ids.first, let repository = dataStore.repositories.first(where: { $0.id == id }) {
                openBoard(for: repository)
            }
        }
        .scrollContentBackground(.hidden)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Layout", selection: $layout) {
                Label("Grid", systemImage: "square.grid.2x2").tag(LibraryLayout.grid)
                Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
            }
            .pickerStyle(.segmented)
            .help("Choose layout")

            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort repositories")

            Button {
                Task { await dataStore.refreshRepositories() }
            } label: {
                if dataStore.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
            }
            .disabled(dataStore.isScanning)
            .help("Rescan folders (⌥⌘R)")

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .disabled(selectedRepository == nil)
            .help(showInspector ? "Hide inspector" : "Show inspector")
        }

        // Next to the inspector toggle: open the selected repository right away.
        if let repository = selectedRepository {
            ToolbarItemGroup {
                Button {
                    dataStore.openProject(for: repository, tab: .board)
                } label: {
                    Label("Board", systemImage: ProjectTab.board.systemImage)
                }
                .labelStyle(.titleAndIcon)
                .help("Open the board of \(repository.displayName)")

                Button {
                    dataStore.openProject(for: repository, tab: .insights)
                } label: {
                    Label("Insights", systemImage: ProjectTab.insights.systemImage)
                }
                .labelStyle(.titleAndIcon)
                .help("Show insights for \(repository.displayName)")
            }
        }
    }

    private func openBoard(for repository: RepositoryModel) {
        selection = repository.id
        if let wrapper = dataStore.ensureWrapper(for: repository) {
            dataStore.openProject(wrapper.id)
        }
    }

    private func select(_ repository: RepositoryModel) {
        selection = selection == repository.id ? nil : repository.id
        if selection != nil { showInspector = true }
        // From here on the arrow keys move through the grid.
        isGridFocused = true
    }
}

// MARK: - Keyboard

extension RepositoryLibraryView {
    fileprivate func handleKey(
        _ key: KeyEquivalent, in sections: [LibrarySection], proxy: ScrollViewProxy
    ) -> KeyPress.Result {
        switch key {
        case .return:
            guard let repository = selectedRepository else { return .ignored }
            openBoard(for: repository)
        case .space:
            guard selectedRepository != nil else { return .ignored }
            showInspector.toggle()
        case .escape:
            guard selection != nil else { return .ignored }
            selection = nil
        default:
            guard let direction = GridNavigation.Direction(key) else { return .ignored }
            // Groups are addressed by their id; the selection may be any clone of a group.
            let current = sections.lazy.flatMap(\.groups).first { $0.contains(selection) }?.id
            guard let target = GridNavigation.target(
                direction, from: current, sections: sections.map { $0.groups.map(\.id) }, columns: columnCount
            ), let group = sections.lazy.flatMap(\.groups).first(where: { $0.id == target })
            else { return .handled }
            selection = group.primary.id
            withAnimation(CockpitTheme.Motion.fast) { proxy.scrollTo(target) }
        }
        return .handled
    }
}

extension GridNavigation.Direction {
    /// The direction of an arrow key; nil for any other key.
    init?(_ key: KeyEquivalent) {
        switch key {
        case .upArrow: self = .up
        case .downArrow: self = .down
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        default: return nil
        }
    }
}

/// Table row: the newest clone of a group, with the other clones as children.
private struct RepositoryRow: Identifiable {
    let repository: RepositoryModel
    var children: [RepositoryRow]?
    var isClone = false
    var cloneCount: Int?

    var id: RepositoryModel.ID { repository.id }

    init(_ group: RepositoryGroup) {
        repository = group.primary
        if group.hasDuplicates {
            cloneCount = group.clones.count
            children = group.clones.dropFirst().map { RepositoryRow(clone: $0) }
        }
    }

    private init(clone: RepositoryModel) {
        repository = clone
        isClone = true
    }
}

// MARK: - Recently active

/// Frosted strip above the library: the repositories worked on most recently, newest first,
/// in a single row with as many tiles as fit the width.
private struct RecentRepositoriesPanel: View {
    let groups: [RepositoryGroup]
    let selection: RepositoryModel.ID?
    let onSelect: (RepositoryModel) -> Void
    let onOpen: (RepositoryModel) -> Void

    @State private var width: CGFloat = 0

    private static let minTileWidth: CGFloat = 170
    private static let spacing: CGFloat = 10
    private static let padding: CGFloat = 12

    private var recent: [RepositoryModel] {
        groups
            .map(\.primary)
            .filter { $0.lastModified != nil }
            .sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
    }

    /// Tiles that fit next to each other at the minimum width.
    private var visibleCount: Int {
        let available = width - 2 * Self.padding
        guard available > 0 else { return 0 }
        return max(1, Int((available + Self.spacing) / (Self.minTileWidth + Self.spacing)))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CockpitTheme.Metrics.wellRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Label("Recently Active", systemImage: "clock.arrow.circlepath")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: Self.spacing) {
                ForEach(recent.prefix(visibleCount)) { repository in
                    RecentRepositoryTile(repository: repository, isSelected: repository.id == selection)
                        .frame(maxWidth: .infinity)
                        .draggable(repository.pathToRoot) {
                            Label(repository.displayName, systemImage: "folder")
                                .padding(8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .onTapGesture(count: 2) { onOpen(repository) }
                        .onTapGesture { onSelect(repository) }
                        .contextMenu { RepositoryActions(repository: repository) }
                }
                // Keeps the tiles at their width when there are fewer repositories than slots.
                ForEach(0..<max(0, visibleCount - recent.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { width = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newWidth in width = newWidth }
            }
        }
        .animation(CockpitTheme.Motion.fast, value: visibleCount)
    }
}

/// Compact card in the recently active strip: icon, name, branch and when it was last touched.
private struct RecentRepositoryTile: View {
    let repository: RepositoryModel
    let isSelected: Bool

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            RepositoryIcon(name: repository.displayName, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(repository.displayName)
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let lastModified = repository.lastModified {
                        Text(lastModified, format: .relative(presentation: .named))
                            .fixedSize()
                    }
                    if let branch = repository.currentBranch {
                        Text("·")
                        Text(branch)
                            .truncationMode(.middle)
                    }
                }
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.55))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .glassSurface(radius: 12, isHighlighted: isHovered, isSelected: isSelected)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
        .help(repository.abbreviatedPath)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

// MARK: - Sections

struct LibrarySection: Identifiable {
    let id: String
    var title: String?
    var subtitle: String?
    var groups: [RepositoryGroup]
}

/// Pinned header above each location group in the grid.
private struct SectionHeader: View {
    let title: String
    var subtitle: String?
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.semibold))
            Text("\(count)")
                .font(CockpitTheme.Fonts.captionMono)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.top, 14)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Welcome

/// First-run state: no folders configured yet.
struct WelcomeView: View {
    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Welcome to Git Cockpit")
            } icon: {
                RepositoryIcon(name: "Git Cockpit", size: 64)
            }
        } description: {
            Text("Add the folders where your projects live. Git Cockpit finds every repository inside and keeps an overview of branches, tags, notes and boards.")
        } actions: {
            AddPathButtonView()
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

#Preview {
    RepositoryLibraryView(scope: .all)
        .environment(AppDataStore.preview)
        .frame(width: 900, height: 600)
}
