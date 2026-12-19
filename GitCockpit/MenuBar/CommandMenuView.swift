//
//  MenuCommands.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 16.11.23.
//

import AppKit
import SwiftUI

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
        }

        CommandMenu("Repositories") {
            Button("Rescan Folders") {
                Task { await dataStore.refreshRepositories() }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])

            Divider()

            Button("Clean Up Merged Branches…") {
                dataStore.branchCleanup = .allRepositories
            }
            Button("Sort by Language…") {
                chooseFolderAndSortByLanguage()
            }
            Button("Update Automatic Tags") {
                Task { await dataStore.refreshAutoTags() }
            }
        }
    }
}
