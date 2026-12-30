//
//  DerivedDataSheet.swift
//  Git Cockpit
//
//  Lists DerivedData folders and moves the checked ones to the Trash.
//

import GitCockpitCore
import SwiftUI

struct DerivedDataSheet: View {
    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.dismiss)
    private var dismiss

    @AppStorage("derivedData.includeXcodeFolder")
    private var includeXcodeFolder = true
    @AppStorage("derivedData.includeBuildFolders")
    private var includeBuildFolders = false

    @State private var folders: [DerivedDataFolder] = []
    @State private var selected: Set<String> = []
    @State private var errors: [String: String] = [:]
    @State private var progress: (done: Int, total: Int)?
    @State private var isWorking = false
    @State private var isConfirmingDelete = false
    /// Folders that are being used are deleted only after this question.
    @State private var isConfirmingInUse = false
    @State private var freedBytes: Int64 = 0

    private struct Options: Equatable {
        var xcodeFolder: Bool
        var buildFolders: Bool
        var run: Int
    }
    @State private var run = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 780, idealWidth: 820, minHeight: 420, idealHeight: 560)
        .task(id: Options(xcodeFolder: includeXcodeFolder, buildFolders: includeBuildFolders, run: run)) { await load() }
        .confirmationDialog("Delete \(selected.count) folder(s) for good?", isPresented: $isConfirmingDelete) {
            Button("Delete Permanently", role: .destructive) { Task { await delete(trash: false) } }
        } message: {
            Text("They don’t go to the Trash. Xcode creates them again at the next build.")
        }
        .confirmationDialog("Some of the folders are in use", isPresented: $isConfirmingInUse) {
            Button("Move to Trash Anyway", role: .destructive) { Task { await delete(trash: true, force: true) } }
        } message: {
            Text("Close the project in Xcode first, or its builds and index may fail until you reopen it.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Clean Up DerivedData").font(.title2.bold())
            Text("Build output, indexes and logs of Xcode, inside your locations and in its own folder. Xcode creates them again when you build the project.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("Xcode’s folder", isOn: $includeXcodeFolder)
                    .help("Also look in ~/Library/Developer/Xcode/DerivedData")
                Toggle("Build folders in repositories", isOn: $includeBuildFolders)
                    .help("Also list .build and DerivedData inside the repositories")
                Spacer()
                Button("Check Again") { run += 1 }
            }
            .disabled(isWorking)
            .padding(.top, 6)
        }
        .padding()
    }

    @ViewBuilder private var content: some View {
        if isWorking && folders.isEmpty {
            Group {
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                        Text("Measuring folders…")
                    }
                    .frame(maxWidth: 260)
                } else {
                    ProgressView("Looking for folders…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if folders.isEmpty {
            ContentUnavailableView(
                "No DerivedData", systemImage: "checkmark.circle",
                description: Text(freedBytes > 0 ? "Removed \(freedBytes.formatted(.byteCount(style: .file)))." : "There is nothing to clean up.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(folders) { folder in
                Toggle(isOn: binding(folder.path)) {
                    DerivedDataRow(folder: folder, error: errors[folder.path])
                }
                .toggleStyle(.checkbox)
            }
            .overlay { if isWorking { ProgressView().controlSize(.large) } }
        }
    }

    private var footer: some View {
        HStack {
            if !folders.isEmpty {
                Button(selected.count == folders.count ? "Select None" : "Select All") {
                    selected = selected.count == folders.count ? [] : Set(folders.map(\.path))
                }
                if folders.contains(where: { $0.isOrphan == true }) {
                    Button("Select Orphans") { selected = Set(folders.filter { $0.isOrphan == true }.map(\.path)) }
                        .help("Folders whose project no longer exists")
                }
                Text(selectedFolders.reduce(0) { $0 + $1.sizeInBytes }, format: .byteCount(style: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Delete Permanently…", role: .destructive) { isConfirmingDelete = true }
                .disabled(selected.isEmpty || isWorking)
            Button("Move \(selected.count) to Trash") {
                if selectedFolders.contains(where: { !$0.inUseBy.isEmpty }) {
                    isConfirmingInUse = true
                } else {
                    Task { await delete(trash: true) }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selected.isEmpty || isWorking)
        }
        .padding()
    }

    private var selectedFolders: [DerivedDataFolder] { folders.filter { selected.contains($0.path) } }

    private func binding(_ path: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(path) },
            set: { isOn in if isOn { selected.insert(path) } else { selected.remove(path) } }
        )
    }

    // MARK: Actions

    private func load() async {
        isWorking = true
        folders = []
        selected = []
        errors = [:]
        progress = nil
        let (updates, continuation) = AsyncStream.makeStream(of: (Int, Int).self, bufferingPolicy: .bufferingNewest(1))
        let reader = Task { for await (done, total) in updates { progress = (done, total) } }
        defer { reader.cancel() }
        do {
            let found = try await dataStore.store.derivedDataFolders(
                xcodeFolder: includeXcodeFolder ? CockpitStore.xcodeDerivedDataFolder : nil,
                includeBuildFolders: includeBuildFolders,
                onProgress: { continuation.yield(($0, $1)) }
            )
            continuation.finish()
            // Changed options started another run, which owns the state now.
            guard !Task.isCancelled else { return }
            folders = found
            // Deleting is opt-in: only a single folder is ticked for you.
            selected = found.count == 1 ? Set(found.map(\.path)) : []
        } catch {
            continuation.finish()
            guard !Task.isCancelled else { return }
            dataStore.errorMessage = error.userMessage
        }
        isWorking = false
    }

    private func delete(trash: Bool, force: Bool = false) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let results = try await dataStore.store.deleteDerivedData(Array(selected), trash: trash, force: force)
            let deleted = Set(results.filter(\.isDeleted).map(\.path))
            freedBytes += folders.filter { deleted.contains($0.path) }.reduce(0) { $0 + $1.sizeInBytes }
            errors = Dictionary(uniqueKeysWithValues: results.compactMap { result in result.error.map { (result.path, $0) } })
            folders.removeAll { deleted.contains($0.path) }
            selected.subtract(deleted)
        } catch {
            dataStore.errorMessage = error.userMessage
        }
    }
}

private struct DerivedDataRow: View {
    let folder: DerivedDataFolder
    let error: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(folder.name).lineLimit(1).truncationMode(.middle)
                    if folder.isOrphan == true { badge("project gone", .orange) }
                    if !folder.inUseBy.isEmpty {
                        badge("in use", .red).help(folder.inUseBy.joined(separator: ", "))
                    }
                }
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let owner = folder.projectName ?? folder.workspacePath {
                    Label(owner, systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(folder.sizeInBytes, format: .byteCount(style: .file)).monospacedDigit()
                if let date = folder.lastModified {
                    Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .help(folder.path)
    }

    private func badge(_ title: LocalizedStringKey, _ color: Color) -> some View {
        Text(title)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}
