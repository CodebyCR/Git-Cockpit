//
//  NavigationManager.swift
//
//  Created by Christoph Rohde on 19.10.23.
//

import GitCockpitCore
import SwiftUI

enum SidebarSelection: Hashable {
    case allRepositories
    case graph
    case sharedNotes
    case gitHub
    case searchPath(String)
    case tag(Int64)
}

struct NavigationManagerView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    @Environment(GitHubSession.self)
    private var gitHub

    @State private var selection: SidebarSelection? = .allRepositories
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var searchText = ""

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                GlobalSearchView(query: searchText)
            } else if let projectID = dataStore.openedProjectID {
                // Board, notes and insights of one project, in place of the library.
                ProjectDetailView(repositoryID: projectID)
            } else {
                detail
            }
        }
        // Opening a project from the search results shows it; picking a sidebar entry leaves it.
        .onChange(of: dataStore.openedProjectID) { _, id in
            if id != nil { searchText = "" }
        }
        .onChange(of: selection) { dataStore.closeProject() }
        // A tag chip somewhere in the app searches for that tag.
        .onChange(of: dataStore.pendingSearch) { _, request in
            guard let request else { return }
            dataStore.closeProject()
            searchText = request
            dataStore.pendingSearch = nil
        }
        // A tag picked in the search results opens its library page.
        .onChange(of: dataStore.pendingSidebarSelection) { _, request in
            guard let request else { return }
            searchText = ""
            selection = request
            dataStore.pendingSidebarSelection = nil
        }
        .onChange(of: dataStore.searchPaths) { resetSelectionIfNeeded() }
        .onChange(of: dataStore.tags) { resetSelectionIfNeeded() }
        .sheet(item: Binding(get: { dataStore.branchCleanup }, set: { dataStore.branchCleanup = $0 })) { request in
            MergedBranchesSheet(request: request)
                .environment(dataStore)
        }
        .sheet(item: Binding(get: { dataStore.projectRemoval }, set: { dataStore.projectRemoval = $0 })) { request in
            RemoveProjectSheet(projectID: request.id)
                .environment(dataStore)
        }
        .sheet(isPresented: Binding(get: { dataStore.showsDerivedData }, set: { dataStore.showsDerivedData = $0 })) {
            DerivedDataSheet()
                .environment(dataStore)
        }
        .sheet(item: Binding(get: { dataStore.languageSort }, set: { dataStore.languageSort = $0 })) { request in
            LanguageSortSheet(request: request)
                .environment(dataStore)
        }
        .overlay(alignment: .bottom) {
            if let error = dataStore.errorMessage {
                ErrorToast(message: error) { dataStore.errorMessage = nil }
                    .padding()
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Library") {
                Label("All Repositories", systemImage: "square.grid.2x2")
                    .badge(dataStore.repositories.count)
                    .tag(SidebarSelection.allRepositories)

                Label("Graph", systemImage: "point.3.connected.trianglepath.dotted")
                    .tag(SidebarSelection.graph)

                Label("Shared Notes", systemImage: "note.text")
                    .badge(dataStore.sharedNotes.count)
                    .tag(SidebarSelection.sharedNotes)
                    .help("Notes that apply to all projects")

                // The built-in favorites tag, always at hand; it is left out of the tag list below.
                if let favorite = dataStore.favoriteTag {
                    Label(favorite.name, systemImage: "star")
                        .badge(dataStore.usageCount(of: favorite))
                        .tag(SidebarSelection.tag(favorite.id))
                        .dropDestination(for: String.self) { paths, _ in
                            // Every path is tagged (no short-circuit), the drop succeeds if any of them was.
                            let results = paths.map { dataStore.addTag(favorite, toRepositoryAt: $0) }
                            return results.contains(true)
                        }
                        .help("Drop repositories here to add them to the favorites")
                }

                // Automatic tags (Latest, Today's/Week's Favorite, Stale): assigned from the commit activity.
                ForEach(dataStore.autoTags) { tag in
                    Label(tag.name, systemImage: tag.autoTag?.systemImage ?? "tag")
                        .badge(dataStore.usageCount(of: tag))
                        .tag(SidebarSelection.tag(tag.id))
                        .help(tag.autoTag?.help ?? "")
                }

                Label("GitHub", systemImage: "cloud")
                    .badge(gitHub.repositories.count)
                    .tag(SidebarSelection.gitHub)
            }

            Section("Locations") {
                ForEach(dataStore.searchPaths) { searchPath in
                    Label(searchPath.displayName, systemImage: "folder")
                        .badge(dataStore.repositories(inSearchPath: searchPath.path).count)
                        .help(searchPath.path)
                        .tag(SidebarSelection.searchPath(searchPath.path))
                        .contextMenu {
                            Button("Show in Finder", systemImage: "folder") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: searchPath.path)
                            }
                            Button("Sort by Language…", systemImage: "folder.badge.gearshape") {
                                dataStore.languageSort = LanguageSortRequest(folder: searchPath.path)
                            }
                            Button("Clean Up Merged Branches…", systemImage: "arrow.triangle.branch") {
                                dataStore.branchCleanup = .allRepositories
                            }
                            Button("Move Location…", systemImage: "folder.badge.gearshape") {
                                dataStore.chooseDestinationAndMove(searchPath)
                            }
                            Divider()
                            Button("Remove Location", systemImage: "minus.circle", role: .destructive) {
                                dataStore.removeSearchPath(searchPath)
                            }
                        }
                }

                AddPathButtonView()
                    // Sidebar rows are reused while scrolling and can lose environment objects.
                    .environment(dataStore)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }

            Section("Tags") {
                if dataStore.tags.contains(where: { !$0.isFavorite && !$0.isAutomatic }) {
                    SidebarTagList(selection: $selection)
                        .environment(dataStore)
                }

                NewTagButton()
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarHeader(searchText: $searchText)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarAccountView { selection = .gitHub }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .allRepositories {
        case .allRepositories:
            RepositoryLibraryView(scope: .all)
        case .searchPath(let path):
            RepositoryLibraryView(scope: .searchPath(path))
                .id(path)
        case .tag(let id):
            RepositoryLibraryView(scope: .tag(id))
                .id(id)
        case .graph:
            GraphPage()
        case .sharedNotes:
            SharedNotesView()
        case .gitHub:
            GitHubAccountView()
        }
    }

    private func resetSelectionIfNeeded() {
        switch selection {
        case .searchPath(let path) where !dataStore.searchPaths.contains(where: { $0.path == path }):
            selection = .allRepositories
        case .tag(let id) where !dataStore.tags.contains(where: { $0.id == id }):
            selection = .allRepositories
        default:
            break
        }
    }
}

// MARK: - Tags

/// The tags, most used first, in a box as tall as four rows that scrolls when there are more.
/// The rows live in their own scroll view, so they select themselves instead of relying on the List.
private struct SidebarTagList: View {
    @Binding var selection: SidebarSelection?

    @Environment(AppDataStore.self)
    private var dataStore

    private static let visibleRows = 4
    private static let rowHeight: CGFloat = 32

    /// Tags by how many repositories carry them, descending; equal counts alphabetically.
    private var sortedTags: [(tag: TagModel, count: Int)] {
        dataStore.tags
            .filter { !$0.isFavorite && !$0.isAutomatic }  // listed under Library
            .map { (tag: $0, count: dataStore.usageCount(of: $0)) }
            .sorted {
                $0.count != $1.count
                    ? $0.count > $1.count
                    : $0.tag.name.localizedStandardCompare($1.tag.name) == .orderedAscending
            }
    }

    var body: some View {
        let tags = sortedTags
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(tags, id: \.tag.id) { entry in
                    let isSelected = selection == .tag(entry.tag.id)
                    SidebarTagRow(tag: entry.tag, count: entry.count, isSelected: isSelected)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { selection = .tag(entry.tag.id) }
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: Self.rowHeight * CGFloat(min(tags.count, Self.visibleRows)))
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 0))
        .animation(CockpitTheme.Motion.fast, value: tags.map(\.tag.id))
    }
}

/// A tag in the sidebar: color dot and name. Drop repository cards here to tag them.
private struct SidebarTagRow: View {
    let tag: TagModel
    let count: Int
    let isSelected: Bool

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var isEditing = false
    @State private var isConfirmingDelete = false
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(tag.name)
                    .lineLimit(1)
            } icon: {
                if tag.isFavorite {
                    Image(systemName: "star.fill")
                        .foregroundStyle(tag.color.color)
                        .font(.system(size: 11))
                } else {
                    Circle()
                        .fill(tag.color.color)
                        // A rim keeps very dark or very light tag colors visible on any sidebar background.
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1))
                        .frame(width: 11, height: 11)
                }
            }
            Spacer(minLength: 0)
            Text(count, format: .number)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 6)
        .padding(.trailing, 2)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isTargeted ? AnyShapeStyle(tag.color.color.opacity(0.25))
                    : isSelected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear))
        )
        .dropDestination(for: String.self) { paths, _ in
            paths.reduce(false) { assigned, path in dataStore.addTag(tag, toRepositoryAt: path) || assigned }
        } isTargeted: { isTargeted = $0 }
        .help("Drop repositories here to tag them with “\(tag.name)”")
        .contextMenu {
            Button("Edit Tag…", systemImage: "pencil") { isEditing = true }
            // The favorites tag is built in: it can be renamed, not deleted.
            if !tag.isSystemTag {
                Divider()
                Button("Delete Tag", systemImage: "trash", role: .destructive) {
                    if dataStore.usageCount(of: tag) > 0 {
                        isConfirmingDelete = true
                    } else {
                        dataStore.deleteTag(tag)
                    }
                }
            }
        }
        .popover(isPresented: $isEditing, arrowEdge: .trailing) {
            TagEditorView(tag: tag)
        }
        .confirmationDialog("Delete “\(tag.name)”?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) { dataStore.deleteTag(tag) }
        } message: {
            Text("The tag is removed from all repositories.")
        }
    }
}

/// "New Tag…" below the tags, like "Add Folder…" below the locations.
private struct NewTagButton: View {
    @State private var isCreating = false

    var body: some View {
        Button {
            isCreating = true
        } label: {
            Label("New Tag…", systemImage: "plus.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .popover(isPresented: $isCreating, arrowEdge: .trailing) {
            TagEditorView()
        }
    }
}

// MARK: - Brand

/// App icon and name, then the search field, then (while searching for tags) tag chips to pick from.
private struct SidebarHeader: View {
    @Binding var searchText: String

    @Environment(AppDataStore.self)
    private var dataStore
    @FocusState private var isSearchFocused: Bool

    /// Read from the bundle: `applicationIconImage` can return a stale cached icon for a freshly built app.
    private static let appIcon: NSImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:)) ?? NSApplication.shared.applicationIconImage

    private var trimmed: String { searchText.trimmingCharacters(in: .whitespaces) }

    /// Tags to offer: all while the field is focused and empty, the matching ones while typing `#…`.
    private var suggestedTags: [TagModel] {
        guard isSearchFocused, trimmed.isEmpty || trimmed.hasPrefix("#") else { return [] }
        let term = trimmed.dropFirst().lowercased()
        return dataStore.tags.filter { term.isEmpty || $0.name.lowercased().hasPrefix(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            brand
            searchField
            if !suggestedTags.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(suggestedTags) { tag in
                        Button {
                            searchText = "#" + tag.name
                        } label: {
                            SingleTagView(tag: tag, size: .small)
                        }
                        .buttonStyle(.plain)
                        .help("Search for “\(tag.name)”")
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(CockpitTheme.Motion.fast, value: suggestedTags.map(\.id))
        // Frosted glass, for list rows scrolling under the header.
        .background(.thickMaterial)
        .background {
            // ⌘F focuses the search field (what `.searchable` used to provide).
            Button("Search") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: Self.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            Text("Git Cockpit")
                .font(.system(size: 19, weight: .bold, design: .rounded))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search or #tag", text: $searchText)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onExitCommand {
                    searchText = ""
                    isSearchFocused = false
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSearchFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .animation(CockpitTheme.Motion.fast, value: isSearchFocused)
    }
}

/// Wraps its children onto new lines, like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.top + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.offset, y: bounds.minY + row.top),
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Row {
        var items: [(index: Int, offset: CGFloat, size: CGSize)] = []
        var top: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            // An item wider than a whole row is cut off instead of running out of the container.
            if size.width > width { size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if rows[rows.count - 1].width + spacing + size.width > width, !rows[rows.count - 1].items.isEmpty {
                let previous = rows[rows.count - 1]
                rows.append(Row(top: previous.top + previous.height + spacing))
            }
            var row = rows[rows.count - 1]
            let offset = row.items.isEmpty ? 0 : row.width + spacing
            row.items.append((index, offset, size))
            row.width = offset + size.width
            row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

// MARK: - Account footer

private struct SidebarAccountView: View {
    let onSelect: () -> Void

    @Environment(GitHubSession.self)
    private var gitHub

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Button(action: onSelect) {
                    HStack(spacing: 8) {
                        avatar
                        VStack(alignment: .leading, spacing: 1) {
                            Text(gitHub.user.map { $0.name ?? $0.login } ?? String(localized: "GitHub"))
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(gitHub.user.map { "@\($0.login)" } ?? String(localized: "Not connected"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        // Frosted glass: the sidebar list scrolls underneath, so blur it instead of showing it through.
        .background(.thickMaterial)
    }

    @ViewBuilder
    private var avatar: some View {
        if let user = gitHub.user {
            AsyncImage(url: user.avatarURL) { image in
                image.resizable()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 26, height: 26)
            .clipShape(Circle())
        } else {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
        }
    }
}

// MARK: - Error toast

struct ErrorToast: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(message)
                .lineLimit(3)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

#Preview("NavigationManagerView") {
    NavigationManagerView()
        .environment(AppDataStore.preview)
        .environment(GitHubSession())
}
