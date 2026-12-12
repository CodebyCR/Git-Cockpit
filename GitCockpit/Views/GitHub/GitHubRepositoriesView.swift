//
//  GitHubRepositoriesView.swift
//  Git Cockpit
//

import GitCockpitCore
import SwiftUI

struct GitHubRepositoriesView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, owned, privateOnly, forks, notCloned

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .all: "All"
            case .owned: "Owned"
            case .privateOnly: "Private"
            case .forks: "Forks"
            case .notCloned: "Not cloned"
            }
        }
    }

    @Environment(GitHubSession.self)
    private var gitHub

    @Environment(AppDataStore.self)
    private var dataStore

    let user: GitHubUser

    @State private var searchText = ""
    @State private var filter: Filter = .all

    private var filteredRepositories: [GitHubRepository] {
        gitHub.repositories.filter { repo in
            let matchesFilter = switch filter {
            case .all: true
            case .owned: repo.owner.login == user.login
            case .privateOnly: repo.isPrivate
            case .forks: repo.isFork
            case .notCloned: dataStore.localRepository(forGitHubFullName: repo.fullName) == nil
            }
            guard matchesFilter else { return false }
            guard !searchText.isEmpty else { return true }
            return repo.fullName.localizedCaseInsensitiveContains(searchText)
                || (repo.description?.localizedCaseInsensitiveContains(searchText) ?? false)
                || (repo.language?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if gitHub.repositories.isEmpty && gitHub.isLoadingRepositories {
                ProgressView("Loading repositories…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredRepositories) { repo in
                    GitHubRepositoryRow(
                        repository: repo,
                        localClone: dataStore.localRepository(forGitHubFullName: repo.fullName),
                        openBoard: { openBoard(for: repo) }
                    )
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .overlay {
                    if filteredRepositories.isEmpty {
                        if searchText.isEmpty {
                            ContentUnavailableView(
                                "No Repositories",
                                systemImage: "tray",
                                description: Text("No repositories match this filter.")
                            )
                        } else {
                            ContentUnavailableView.search(text: searchText)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Filter repositories")
        .onChange(of: gitHub.repositories, initial: true) { _, repositories in
            dataStore.registerGitHubRepositories(repositories)
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Filter repositories")

                Button {
                    Task { await gitHub.refreshRepositories() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(gitHub.isLoadingRepositories)
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }

    private func openBoard(for repository: GitHubRepository) {
        if let wrapper = dataStore.ensureWrapper(for: repository) {
            dataStore.openProject(wrapper.id, tab: .board)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AsyncImage(url: user.avatarURL) { image in
                image.resizable()
            } placeholder: {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(user.name ?? user.login)
                    .font(.headline)
                Link("@\(user.login)", destination: user.htmlURL)
                    .font(.subheadline)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                let cloned = gitHub.repositories.filter {
                    dataStore.localRepository(forGitHubFullName: $0.fullName) != nil
                }.count
                Text("\(gitHub.repositories.count) repositories · \(cloned) cloned locally")
                    .font(.subheadline)
                if gitHub.isLoadingRepositories {
                    ProgressView().controlSize(.small)
                } else if let lastRefresh = gitHub.lastRefresh {
                    Text("Updated \(lastRefresh.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = gitHub.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

        }
        .padding()
        .background(.bar)
    }
}

private struct GitHubRepositoryRow: View {
    let repository: GitHubRepository
    let localClone: RepositoryModel?
    let openBoard: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: repository.isPrivate ? "lock.fill" : "book.closed")
                .foregroundStyle(repository.isPrivate ? .orange : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(repository.fullName)
                        .font(.headline)
                    if repository.isFork { badge("Fork", color: .purple) }
                    if repository.isArchived { badge("Archived", color: .gray) }
                    if localClone != nil { badge("Local", color: .green) }
                }

                if let description = repository.description, !description.isEmpty {
                    Text(description)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 14) {
                    if let language = repository.language {
                        Label(language, systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Label("\(repository.stargazersCount)", systemImage: "star")
                    Label("\(repository.forksCount)", systemImage: "tuningfork")
                    Label(repository.defaultBranch, systemImage: "arrow.triangle.branch")
                    if let pushedAt = repository.pushedAt {
                        Text("Pushed \(pushedAt.formatted(.relative(presentation: .named)))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }

            Spacer()

            if let localClone {
                Button {
                    localClone.showLocal()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show local clone in Finder")
            }

            Button(action: openBoard) {
                Image(systemName: "rectangle.split.3x1")
            }
            .buttonStyle(.borderless)
            .help("Open notes & board")

            Link(destination: repository.htmlURL) {
                Image(systemName: "safari")
            }
            .help("Open on GitHub")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Open notes & board", action: openBoard)
            Link("Open on GitHub", destination: repository.htmlURL)
            Button("Copy HTTPS clone URL") { copy(repository.cloneURL) }
            Button("Copy SSH clone URL") { copy(repository.sshURL) }
            if let localClone {
                Divider()
                Button("Show local clone in Finder") { localClone.showLocal() }
            }
        }
    }

    private func badge(_ text: LocalizedStringKey, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
