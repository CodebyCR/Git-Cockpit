//
//  SingleSearchPathView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 08.03.24.
//

import SwiftUI

/// One row in Settings → Locations.
struct SingleSearchPathView: View {
    @Environment(AppDataStore.self) private var dataStore
    let searchPathModel: SearchPathModel

    private var repositoryCount: Int {
        dataStore.repositories(inSearchPath: searchPathModel.path).count
    }

    private var exists: Bool {
        FileManager.default.isExistingDirectory(searchPathModel.path)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: exists ? "folder.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(exists ? Color.accentColor : .orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(searchPathModel.displayName)
                    .fontWeight(.medium)
                Text(exists
                     ? (searchPathModel.path as NSString).abbreviatingWithTildeInPath
                     : String(localized: "Folder not found"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
                    .lineLimit(1)
            }

            Spacer()

            Text(repositoryCount == 1 ? String(localized: "1 repository") : String(localized: "\(repositoryCount) repositories"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button(role: .destructive) {
                dataStore.removeSearchPath(searchPathModel)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove location")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: searchPathModel.path)
            }
            Divider()
            Button("Remove Location", systemImage: "minus.circle", role: .destructive) {
                dataStore.removeSearchPath(searchPathModel)
            }
        }
    }
}
