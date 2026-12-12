////
////  SearchPathsView.swift
////  Git Cockpit
////
////  Created by Christoph Rohde on 16.11.23.
////

import SwiftUI

/// Settings → Locations: folders that are scanned for repositories.
struct SearchPathsView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Git Cockpit scans these folders (including subfolders) for git repositories.")
                .foregroundStyle(.secondary)

            List {
                ForEach(dataStore.searchPaths) { searchPath in
                    SingleSearchPathView(searchPathModel: searchPath)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay {
                if dataStore.searchPaths.isEmpty {
                    ContentUnavailableView(
                        "No Locations",
                        systemImage: "folder.badge.plus",
                        description: Text("Add a folder to get started.")
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

            HStack {
                AddPathButtonView()
                Spacer()
                if dataStore.isScanning {
                    ProgressView().controlSize(.small)
                    Text("Scanning…").foregroundStyle(.secondary)
                }
                Button("Rescan") {
                    Task { await dataStore.refreshRepositories() }
                }
                .disabled(dataStore.isScanning || dataStore.searchPaths.isEmpty)
            }
        }
        .padding(20)
    }
}

#Preview {
    SearchPathsView()
        .environment(AppDataStore.preview)
        .frame(width: 600, height: 400)
}
