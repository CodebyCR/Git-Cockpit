//
//  MenuCommands.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 16.11.23.
//

import SwiftUI

struct CommandMenuView: Commands {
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
        }
    }
}
