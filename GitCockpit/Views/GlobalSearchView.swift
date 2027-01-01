//
//  GlobalSearchView.swift
//  Git Cockpit
//
//  Results of the sidebar search: local repositories, board cards, notes and GitHub repositories.
//

import GitCockpitCore
import SwiftUI

struct GlobalSearchView: View {
    let query: String

    @Environment(AppDataStore.self)
    private var dataStore

    @Environment(GitHubSession.self)
    private var gitHub

    @State private var selection: RepositoryModel.ID?

    // MARK: Results

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    /// `#swift` searches tags only (by prefix), like `gitcockpit search` and the MCP server.
    private var isTagQuery: Bool { trimmedQuery.hasPrefix("#") }

    private var tagTerm: String {
        isTagQuery ? String(trimmedQuery.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmedQuery
    }

    private func tagMatches(_ tag: TagModel) -> Bool {
        guard !tagTerm.isEmpty else { return isTagQuery }
        return isTagQuery
            ? SearchKey.hasPrefix(tag.name, query: tagTerm)
            : SearchKey.matches(tag.name, query: tagTerm)
    }

    private var matchingTags: [TagModel] {
        dataStore.tags.filter(tagMatches)
    }

    private var repositoryGroups: [RepositoryGroup] {
        let matches = dataStore.repositories.filter { repo in
            if dataStore.tags(for: repo).contains(where: tagMatches) { return true }
            guard !isTagQuery else { return false }
            return [repo.displayName, repo.pathToRoot, repo.currentBranch, repo.gitHubFullName, repo.remoteHost]
                .compactMap { $0 }
                .contains { SearchKey.matches($0, query: trimmedQuery) }
        }
        return RepositoryGroup.make(from: matches)
            .sorted { $0.primary.displayName.localizedStandardCompare($1.primary.displayName) == .orderedAscending }
    }

    /// GitHub repositories without a local clone.
    private var remoteMatches: [GitHubRepository] {
        gitHub.repositories.filter { repo in
            dataStore.localRepository(forGitHubFullName: repo.fullName) == nil
                && ([repo.fullName, repo.description ?? ""].contains { SearchKey.matches($0, query: trimmedQuery) })
        }
    }

    private var selectedRepository: RepositoryModel? {
        selection.flatMap { id in dataStore.repositories.first { $0.id == id } }
    }

    // MARK: Body

    var body: some View {
        let groups = repositoryGroups
        let results = dataStore.search(trimmedQuery)
        let remote = isTagQuery ? [] : remoteMatches
        let tags = matchingTags
        let total = tags.count + groups.count + results.cards.count + results.notes.count
            + results.sharedNotes.count + remote.count

        VStack(spacing: 0) {
            PageHeader(
                title: String(localized: "Search"),
                subtitle: total == 1 ? String(localized: "1 result") : String(localized: "\(total) results")
            )
            if total == 0 {
                ContentUnavailableView.search(text: trimmedQuery)
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    Group {
                        if !tags.isEmpty {
                            Section("Tags") {
                                TagResultsRow(tags: tags)
                            }
                        }
                        if !groups.isEmpty {
                            Section("Repositories") {
                                ForEach(groups) { group in
                                    RepositoryResultRow(
                                        group: group,
                                        tags: dataStore.tags(for: group.primary),
                                        query: trimmedQuery
                                    )
                                        .tag(group.primary.id)
                                        .contextMenu { RepositoryActions(repository: group.primary) }
                                }
                            }
                        }
                        if !results.cards.isEmpty {
                            Section("Cards") {
                                ForEach(results.cards) { card in
                                    Button { openBoard(card.repositoryID) } label: {
                                        CardResultRow(
                                            card: card,
                                            project: dataStore.wrapper(id: card.repositoryID)?.name,
                                            column: dataStore.column(card.status),
                                            query: trimmedQuery
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !results.sharedNotes.isEmpty {
                            Section("Shared Notes") {
                                ForEach(results.sharedNotes) { note in
                                    Button { dataStore.pendingSidebarSelection = .sharedNotes } label: {
                                        ResultRow(
                                            systemImage: "note.text",
                                            title: highlighted(note.title, query: trimmedQuery),
                                            detail: highlighted(snippet(of: note.content, around: trimmedQuery), query: trimmedQuery)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !results.notes.isEmpty {
                            Section("Notes") {
                                ForEach(results.notes) { project in
                                    Button { openBoard(project.id) } label: {
                                        ResultRow(
                                            systemImage: "note.text",
                                            title: highlighted(project.name, query: trimmedQuery),
                                            detail: highlighted(snippet(of: project.notes, around: trimmedQuery), query: trimmedQuery)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !remote.isEmpty {
                            Section("GitHub – not cloned") {
                                ForEach(remote) { repo in
                                    Link(destination: repo.htmlURL) {
                                        ResultRow(
                                            systemImage: "cloud",
                                            title: highlighted(repo.fullName, query: trimmedQuery),
                                            detail: AttributedString(repo.description ?? "")
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    // Separators would start at the last text column and look broken.
                    .listRowSeparator(.hidden)
                    // List reuses row views while scrolling and can lose environment objects; the tag
                    // chips and context menus read the store from it (see the library's Table).
                    .environment(dataStore)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: RepositoryModel.ID.self) { _ in
                } primaryAction: { ids in
                    if let id = ids.first, let repository = dataStore.repositories.first(where: { $0.id == id }),
                       let wrapper = dataStore.ensureWrapper(for: repository) {
                        openBoard(wrapper.id)
                    }
                }
            }
        }
        .contentWell()
        .navigationTitle("Search")
        .hiddenToolbarTitle()
        .inspector(isPresented: Binding(get: { selectedRepository != nil }, set: { if !$0 { selection = nil } })) {
            RepoInspectorView(
                repository: selectedRepository,
                clones: groups.first { $0.contains(selection) }?.clones ?? [],
                onSelectClone: { selection = $0.id }
            )
            .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
    }

    private func openBoard(_ projectID: Int64) {
        dataStore.openProject(projectID, tab: .board)
    }
}

// MARK: - Rows

private struct ResultRow: View {
    let systemImage: String
    let title: AttributedString
    var detail: AttributedString?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let detail, !detail.characters.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// Matching tags as chips; a click opens the tag's library page.
private struct TagResultsRow: View {
    let tags: [TagModel]

    @Environment(AppDataStore.self)
    private var dataStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags) { tag in
                    Button {
                        dataStore.pendingSidebarSelection = .tag(tag.id)
                    } label: {
                        HStack(spacing: 6) {
                            SingleTagView(tag: tag)
                            Text("\(dataStore.usageCount(of: tag))")
                                .font(CockpitTheme.Fonts.captionMono)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Show repositories tagged “\(tag.name)”")
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct RepositoryResultRow: View {
    let group: RepositoryGroup
    var tags: [TagModel] = []
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            RepositoryIcon(name: group.primary.displayName, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(highlighted(group.primary.displayName, query: query))
                        .fontWeight(.medium)
                    if group.hasDuplicates {
                        CloneBadge(count: group.clones.count)
                    }
                }
                Text(highlighted(group.primary.abbreviatedPath, query: query))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            if !tags.isEmpty {
                TagStrip(tags: tags)
                    .layoutPriority(1)
            }
            if let branch = group.primary.currentBranch {
                InfoChip(text: branch, systemImage: "arrow.triangle.branch")
            }
        }
        .padding(.vertical, 3)
    }
}

private struct CardResultRow: View {
    let card: Card
    let project: String?
    let column: BoardColumn?
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(column?.color.swiftUIColor ?? .gray)
                .frame(width: 8, height: 8)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(highlighted(card.title, query: query)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(column?.title ?? card.status.rawValue)
                    if let project { Text("· \(project)") }
                    if card.hasIssue, let number = card.issueNumber { Text("· #\(number)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !card.body.isEmpty, SearchKey.matches(card.body, query: query) {
                    Text(highlighted(snippet(of: card.body, around: query), query: query))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

// MARK: - Text helpers

/// `text` with every case-insensitive occurrence of `query` highlighted.
private func highlighted(_ text: String, query: String) -> AttributedString {
    var result = AttributedString(text)
    guard !query.isEmpty else { return result }
    var searchStart = result.startIndex
    while searchStart < result.endIndex,
          let range = result[searchStart...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
        result[range].backgroundColor = Color.yellow.opacity(0.35)
        searchStart = range.upperBound
    }
    return result
}

/// One line of `text` around the first match of `query`.
private func snippet(of text: String, around query: String, radius: Int = 50) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ")
    guard let match = flat.range(of: query, options: .caseInsensitive) else { return String(flat.prefix(radius * 2)) }
    let start = flat.index(match.lowerBound, offsetBy: -radius, limitedBy: flat.startIndex) ?? flat.startIndex
    let end = flat.index(match.upperBound, offsetBy: radius, limitedBy: flat.endIndex) ?? flat.endIndex
    return (start > flat.startIndex ? "…" : "") + flat[start..<end] + (end < flat.endIndex ? "…" : "")
}
