//
//  RepoInspectorView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 10.02.24.
//

import GitCockpitCore
import SwiftUI

struct RepoInspectorView: View {
    let repository: RepositoryModel?
    /// All clones of the same upstream, including `repository`.
    var clones: [RepositoryModel] = []
    var onSelectClone: (RepositoryModel) -> Void = { _ in }

    var body: some View {
        if let repository {
            RepositoryDetails(repository: repository, clones: clones, onSelectClone: onSelectClone)
                .id(repository.id)
        } else {
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.trailing",
                description: Text("Select a repository to see its details.")
            )
        }
    }
}

private struct RepositoryDetails: View {
    let repository: RepositoryModel
    let clones: [RepositoryModel]
    let onSelectClone: (RepositoryModel) -> Void

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var readMe: String?
    @State private var isReadMeLoaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                actions
                if clones.count > 1 {
                    ClonesSection(current: repository, clones: clones, onSelect: onSelectClone)
                }
                details
                tags
                readMeSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .task(id: repository.id) { await loadReadMe() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            RepositoryIcon(name: repository.displayName, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(repository.displayName)
                    .font(.title2.weight(.semibold))
                    .lineLimit(2)
                Text(repository.abbreviatedPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            favoriteButton
        }
    }

    private var favoriteButton: some View {
        let isFavorite = dataStore.isFavorite(repository)
        return Button {
            dataStore.toggleFavorite(repository)
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.title3)
                .foregroundStyle(isFavorite ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(isFavorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
    }

    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    dataStore.openProject(for: repository, tab: .board)
                } label: {
                    Label("Board", systemImage: ProjectTab.board.systemImage)
                        .frame(maxWidth: .infinity)
                }
                Button {
                    dataStore.openProject(for: repository, tab: .insights)
                } label: {
                    Label("Insights", systemImage: ProjectTab.insights.systemImage)
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.pillProminent)

            // Full labels when they fit on one line, otherwise icons only (never truncated or wrapped).
            ViewThatFits(in: .horizontal) {
                secondaryActions(showTitles: true)
                secondaryActions(showTitles: false)
            }
        }
    }

    private func secondaryActions(showTitles: Bool) -> some View {
        HStack(spacing: 8) {
            secondaryButton("Finder", systemImage: "folder", showTitle: showTitles) { repository.showLocal() }
            secondaryButton("Terminal", systemImage: "terminal", showTitle: showTitles) { repository.openInTerminal() }
            if let url = repository.remoteWebURL {
                secondaryButton("Remote", systemImage: "safari", showTitle: showTitles) { NSWorkspace.shared.open(url) }
            }
        }
    }

    private func secondaryButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        showTitle: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if showTitle {
                    Label(title, systemImage: systemImage)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Image(systemName: systemImage)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.pill)
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }

    private var details: some View {
        InspectorSection("Details") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                detailRow("Branch", value: repository.currentBranch ?? "—", systemImage: "arrow.triangle.branch")
                detailRow(
                    "Remote",
                    value: repository.gitHubFullName ?? repository.remoteHost ?? String(localized: "None"),
                    systemImage: "network"
                )
                if let date = repository.lastModified {
                    detailRow(
                        "Updated",
                        value: date.formatted(.relative(presentation: .named)),
                        systemImage: "clock"
                    )
                }
                let counts = dataStore.cardCounts(for: repository)
                let open = counts.filter { $0.key != .done && $0.key != .issues }.values.reduce(0, +)
                detailRow(
                    "Board",
                    value: open == 0 ? String(localized: "No open cards") : String(localized: "\(open) open cards"),
                    systemImage: "rectangle.split.3x1"
                )
            }
        }
    }

    private func detailRow(_ title: LocalizedStringKey, value: String, systemImage: String) -> some View {
        GridRow {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .font(.callout)
    }

    private var tags: some View {
        InspectorSection("Tags") {
            MultiTagView(tags: dataStore.tags(for: repository), assigned: dataStore.tagsBinding(for: repository))
        }
    }

    @ViewBuilder
    private var readMeSection: some View {
        InspectorSection("README") {
            if let readMe {
                ReadmeWebView(markdown: readMe, baseDirectory: URL(fileURLWithPath: repository.pathToRoot))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isReadMeLoaded {
                Text("This repository has no README.md.")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func loadReadMe() async {
        isReadMeLoaded = false
        let path = repository.pathToRoot
        readMe = await ReadMe.content(at: path)
        isReadMeLoaded = true
    }
}

// MARK: - Clones

/// Lists every clone of the same upstream with its git state, so diverging copies stand out.
private struct ClonesSection: View {
    let current: RepositoryModel
    let clones: [RepositoryModel]
    let onSelect: (RepositoryModel) -> Void

    @State private var states: [String: GitStatus] = [:]

    private var diverged: Bool {
        let heads = Set(clones.compactMap { states[$0.pathToRoot].map { "\($0.branch ?? "")@\($0.head ?? "")" } })
        return heads.count > 1
    }

    var body: some View {
        InspectorSection("Clones") {
            VStack(alignment: .leading, spacing: 8) {
                if states.count == clones.count {
                    Label(
                        diverged ? "The clones are on different commits." : "All clones are on the same commit.",
                        systemImage: diverged ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .font(.callout)
                    .foregroundStyle(diverged ? .orange : .green)
                }

                ForEach(clones) { clone in
                    CloneRow(clone: clone, state: states[clone.pathToRoot], isCurrent: clone.id == current.id)
                        .onTapGesture { onSelect(clone) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onSelect(clone) }
                }
            }
        }
        .task(id: clones.map(\.id)) { await loadStates() }
    }

    private func loadStates() async {
        let paths = clones.map(\.pathToRoot)
        states = await Self.readStates(at: paths)
    }
}

extension ClonesSection {
    /// Runs `git status` for every clone off the main actor.
    @concurrent
    nonisolated static func readStates(at paths: [String]) async -> [String: GitStatus] {
        Dictionary(uniqueKeysWithValues: paths.map { ($0, GitStatus.read(at: $0)) })
    }
}

private struct CloneRow: View {
    let clone: RepositoryModel
    let state: GitStatus?
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: isCurrent ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                Text(clone.abbreviatedPath)
                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(clone.pathToRoot)
            }

            if let state {
                FlowChips(state: state)
                    .padding(.leading, 22)
            } else {
                ProgressView().controlSize(.mini).padding(.leading, 22)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isCurrent ? AnyShapeStyle(Color.accentColor.opacity(0.08)) : AnyShapeStyle(.quaternary.opacity(0.4)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}

/// Branch, commit, ahead/behind and local changes of one clone.
private struct FlowChips: View {
    let state: GitStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                InfoChip(text: state.branch ?? String(localized: "detached"), systemImage: "arrow.triangle.branch")
                if let head = state.head {
                    InfoChip(text: head, systemImage: "number")
                        .help(state.lastCommitSubject ?? "")
                }
            }
            HStack(spacing: 4) {
                if let ahead = state.ahead, let behind = state.behind, ahead + behind > 0 {
                    InfoChip(text: "↑\(ahead) ↓\(behind)", systemImage: "arrow.up.arrow.down", tint: .orange)
                        .help("Commits ahead/behind \(state.upstream ?? "upstream")")
                }
                if state.uncommittedChanges > 0 {
                    InfoChip(text: "\(state.uncommittedChanges)", systemImage: "pencil", tint: .orange)
                        .help("Uncommitted changes")
                }
                if let date = state.lastCommitDate {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Titled block used in the inspector.
struct InspectorSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
