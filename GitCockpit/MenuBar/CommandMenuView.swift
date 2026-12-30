//
//  MenuCommands.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 16.11.23.
//

import AppKit
import SwiftUI

// MARK: - Focused values

extension FocusedValues {
    /// The repository the main window is about: selected in the library, or the open project's clone.
    @Entry var selectedRepository: RepositoryModel?
    /// Actions of the board that is open in the main window.
    @Entry var boardCommands: BoardCommands?
}

/// What the menu bar can do with the open board. Published by `ProjectDetailView`.
struct BoardCommands {
    /// Puts the cursor into the "Add card…" field of the To Do column.
    var newCard: () -> Void
    /// Moves the selected card one column left (-1) or right (+1); nil without a selected card.
    var moveSelectedCard: ((Int) -> Void)?
    /// Fetches the state of linked GitHub issues; nil if the project is not on GitHub.
    var syncIssues: (() -> Void)?
    /// Loads open GitHub issues into the "GitHub Issues" column; nil if the project is not on GitHub.
    var loadIssues: (() -> Void)?
}

// MARK: - Menus

struct CommandMenuView: Commands {
    /// Asks for the folder whose repositories get sorted (they go into language folders inside it).
    private func chooseFolderAndSortByLanguage() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Sort by Language")
        panel.message = String(localized: "Choose the folder whose repositories go into language folders.")
        panel.prompt = String(localized: "Choose")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = dataStore.searchPaths.first.map { URL(fileURLWithPath: $0.path) }
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        dataStore.languageSort = LanguageSortRequest(folder: path)
    }

    @Binding var themeMode: ThemeMode
    let dataStore: AppDataStore

    @FocusedValue(\.selectedRepository) private var repository
    @FocusedValue(\.boardCommands) private var board

    @AppStorage("library.layout") private var layout: LibraryLayout = .grid
    @AppStorage("library.inspector") private var showInspector = true

    var body: some Commands {
        CommandGroup(after: .newItem) {
            AddPathButtonView()
                .environment(dataStore)
        }

        CommandGroup(after: .sidebar) {
            Picker("Appearance", selection: $themeMode) {
                ForEach(ThemeMode.allCases) { Text($0.title).tag($0) }
            }
            Divider()

            // Same keys as Finder's "as Icons" / "as List".
            Button("as Grid") { layout = .grid }
                .keyboardShortcut("1", modifiers: .command)
            Button("as List") { layout = .list }
                .keyboardShortcut("2", modifiers: .command)
            Button(showInspector ? "Hide Inspector" : "Show Inspector") { showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()

            projectTabButtons
            Divider()
        }

        CommandMenu("Repositories") {
            Button("Rescan Folders") {
                Task { await dataStore.refreshRepositories() }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])

            Divider()

            selectedRepositoryButtons

            Divider()

            Button("Clean Up Merged Branches…") {
                dataStore.branchCleanup = .allRepositories
            }
            Button("Clean Up DerivedData…") {
                dataStore.showsDerivedData = true
            }
            Button("Sort by Language…") {
                chooseFolderAndSortByLanguage()
            }
            Button("Update Automatic Tags") {
                Task { await dataStore.refreshAutoTags() }
            }
        }

        CommandMenu("Board") {
            Button("New Card") { board?.newCard() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(board == nil)

            Button("Move Card Left") { board?.moveSelectedCard?(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(board?.moveSelectedCard == nil)
            Button("Move Card Right") { board?.moveSelectedCard?(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(board?.moveSelectedCard == nil)

            Divider()

            Button("Load GitHub Issues") { board?.loadIssues?() }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(board?.loadIssues == nil)
            Button("Sync Issues") { board?.syncIssues?() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(board?.syncIssues == nil)
        }
    }

    /// Board, Notes, References, Insights and Graph of the open project, or of the repository selected in the library.
    @ViewBuilder
    private var projectTabButtons: some View {
        let keys: [ProjectTab: KeyEquivalent] = [.board: "1", .notes: "2", .insights: "3", .graph: "4", .references: "5"]
        ForEach(ProjectTab.allCases) { tab in
            Button {
                if let id = dataStore.openedProjectID {
                    dataStore.openProject(id, tab: tab)
                } else if let repository {
                    dataStore.openProject(for: repository, tab: tab)
                }
            } label: {
                Text(tab.title)
            }
            .keyboardShortcut(keys[tab] ?? "1", modifiers: [.command, .option])
            .disabled(dataStore.openedProjectID == nil && repository == nil)
        }
    }

    /// Actions on the selected repository (the same as its context menu).
    @ViewBuilder
    private var selectedRepositoryButtons: some View {
        Button("Open Board") {
            if let repository { dataStore.openProject(for: repository, tab: .board) }
        }
        .keyboardShortcut("o", modifiers: .command)
        .disabled(repository == nil)

        Button("Toggle Favorite") {
            if let repository { dataStore.toggleFavorite(repository) }
        }
        .keyboardShortcut("d", modifiers: .command)
        .disabled(repository == nil)

        Button("Show in Finder") { repository?.showLocal() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(repository == nil)

        Button("Open in Terminal") { repository?.openInTerminal() }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(repository == nil)

        Button("Open Remote") {
            if let url = repository?.remoteWebURL { NSWorkspace.shared.open(url) }
        }
        .keyboardShortcut("g", modifiers: [.command, .option])
        .disabled(repository?.remoteWebURL == nil)

        Button("Copy Path") {
            if let repository { copyToPasteboard(repository.pathToRoot) }
        }
        .keyboardShortcut("c", modifiers: [.command, .option])
        .disabled(repository == nil)

        Button("Remove Project…") {
            let id = dataStore.openedProjectID ?? repository.flatMap { dataStore.wrapper(for: $0)?.id }
            dataStore.projectRemoval = id.map { RemoveProjectRequest(id: $0) }
        }
        .disabled(dataStore.openedProjectID == nil && repository == nil)
    }
}
