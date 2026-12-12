//
//  AddPathButtonView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 16.11.23.
//

import SwiftUI

/// "Add Folder…" — lets the user pick a folder that is scanned for repositories.
struct AddPathButtonView: View {
    private let directoryPicker = DirectoryPicker()

    @Environment(AppDataStore.self)
    private var dataStore

    var body: some View {
        Button("Add Folder…", systemImage: "folder.badge.plus") {
            if let path = directoryPicker.chosePath(withDialogTitle: String(localized: "Choose a folder with git repositories")) {
                dataStore.addSearchPath(path)
            }
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .help("Add a folder that contains git repositories (⇧⌘N)")
    }
}

#Preview {
    AddPathButtonView()
        .environment(AppDataStore.preview)
        .padding()
}
