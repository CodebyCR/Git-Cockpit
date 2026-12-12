//
//  NavigationManager.swift
//
//  Created by Christoph Rohde on 19.10.23.
//

import GitCockpitCore
import SwiftUI

enum SidebarSelection: Hashable {
    case allRepositories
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
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search or #tag")
        .searchSuggestions { tagSuggestions }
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
        .overlay(alignment: .bottom) {
            if let error = dataStore.errorMessage {
                ErrorToast(message: error) { dataStore.errorMessage = nil }
                    .padding()
            }
        }
    }

    // MARK: Search suggestions

    /// Tags as one-click suggestions under the search field: all of them while the field is empty,
    /// the matching ones while typing `#…`.
    @ViewBuilder
    private var tagSuggestions: some View {
        let text = searchText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty || text.hasPrefix("#") {
            let term = text.dropFirst().lowercased()
            let tags = dataStore.tags.filter { term.isEmpty || $0.name.lowercased().hasPrefix(term) }
            ForEach(tags) { tag in
                Label {
                    Text(tag.name)
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(tag.color.color)
                }
                .searchCompletion("#" + tag.name)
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
                            Divider()
                            Button("Remove Location", systemImage: "minus.circle", role: .destructive) {
                                dataStore.removeSearchPath(searchPath)
                            }
                        }
                }

                AddPathButtonView()
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }

            Section("Tags") {
                ForEach(dataStore.tags) { tag in
                    SidebarTagRow(tag: tag)
                        .badge(dataStore.usageCount(of: tag))
                        .tag(SidebarSelection.tag(tag.id))
                }

                NewTagButton()
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarBrand()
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

/// A tag in the sidebar: color dot and name. Drop repository cards here to tag them.
private struct SidebarTagRow: View {
    let tag: TagModel

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var isEditing = false
    @State private var isConfirmingDelete = false
    @State private var isTargeted = false

    var body: some View {
        Label {
            Text(tag.name)
        } icon: {
            Circle()
                .fill(tag.color.color)
                // A rim keeps very dark or very light tag colors visible on any sidebar background.
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1))
                .frame(width: 11, height: 11)
        }
        .padding(.vertical, 1)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isTargeted ? tag.color.color.opacity(0.25) : .clear)
                .padding(.horizontal, -6)
        )
        .dropDestination(for: String.self) { paths, _ in
            paths.reduce(false) { assigned, path in dataStore.addTag(tag, toRepositoryAt: path) || assigned }
        } isTargeted: { isTargeted = $0 }
        .help("Drop repositories here to tag them with “\(tag.name)”")
        .contextMenu {
            Button("Edit Tag…", systemImage: "pencil") { isEditing = true }
            Divider()
            Button("Delete Tag", systemImage: "trash", role: .destructive) {
                if dataStore.usageCount(of: tag) > 0 {
                    isConfirmingDelete = true
                } else {
                    dataStore.deleteTag(tag)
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

/// App icon and name above the library, like the header of a modern chat or utility app.
private struct SidebarBrand: View {
    var body: some View {
        HStack(spacing: 10) {
            Image("git_cockpit_icon")
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            Text("Git Cockpit")
                .font(.system(size: 19, weight: .bold, design: .rounded))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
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
