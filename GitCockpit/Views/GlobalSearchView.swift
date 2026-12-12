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

    private var repositoryGroups: [RepositoryGroup] {
        let matches = dataStore.repositories.filter { repo in
            [repo.displayName, repo.pathToRoot, repo.currentBranch, repo.gitHubFullName, repo.remoteHost]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
                || dataStore.tags(for: repo).contains { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
        }
        return RepositoryGroup.make(from: matches)
            .sorted { $0.primary.displayName.localizedStandardCompare($1.primary.displayName) == .orderedAscending }
    }

    /// GitHub repositories without a local clone.
    private var remoteMatches: [GitHubRepository] {
        gitHub.repositories.filter { repo in
            dataStore.localRepository(forGitHubFullName: repo.fullName) == nil
                && ([repo.fullName, repo.description ?? ""].contains { $0.localizedCaseInsensitiveContains(trimmedQuery) })
        }
    }

    private var selectedRepository: RepositoryModel? {
        selection.flatMap { id in dataStore.repositories.first { $0.id == id } }
    }

    // MARK: Body

    var body: some View {
        let groups = repositoryGroups
        let results = dataStore.search(trimmedQuery)
        let remote = remoteMatches
        let total = groups.count + results.cards.count + results.notes.count + remote.count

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
                        if !groups.isEmpty {
                            Section("Repositories") {
                                ForEach(groups) { group in
                                    RepositoryResultRow(group: group, query: trimmedQuery)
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
                                            query: trimmedQuery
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

private struct RepositoryResultRow: View {
    let group: RepositoryGroup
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
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(card.status.tint)
                .frame(width: 8, height: 8)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(highlighted(card.title, query: query)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(card.status.title)
                    if let project { Text("· \(project)") }
                    if card.hasIssue, let number = card.issueNumber { Text("· #\(number)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !card.body.isEmpty, card.body.localizedCaseInsensitiveContains(query) {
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
