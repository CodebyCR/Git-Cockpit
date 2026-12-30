//
//  RemoveProjectSheet.swift
//  Git Cockpit
//
//  Asks what happens to the clone when a project is removed.
//

import GitCockpitCore
import SwiftUI

struct RemoveProjectRequest: Identifiable {
    /// The project.
    let id: Int64
}

struct RemoveProjectSheet: View {
    let projectID: Int64

    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.dismiss)
    private var dismiss

    @State private var check: ProjectRemovalCheck?
    @State private var errorMessage: String?
    @State private var isWorking = false
    /// Confirms losing work that is only in the clone.
    @State private var acceptsLoss = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let check {
                Text("Remove “\(check.name)”?").font(.title3.bold())
                explanation(check)
                if !check.content.isEmpty {
                    warning("These are deleted with the project:", check.content)
                }
                if !check.folderBlockers.isEmpty {
                    warning("The folder has work that may exist nowhere else:", check.folderBlockers)
                    Toggle("Allow moving it to the Trash anyway", isOn: $acceptsLoss)
                }
            } else if errorMessage == nil {
                ProgressView("Checking the repository…").frame(maxWidth: .infinity)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            buttons
        }
        .padding(20)
        .frame(width: 480)
        .task { await load() }
    }

    @ViewBuilder
    private func explanation(_ check: ProjectRemovalCheck) -> some View {
        let path = ((check.localPath ?? "") as NSString).abbreviatingWithTildeInPath
        Group {
            switch check.folder {
            case .exists:
                Text("Also delete the repository folder “\(path)”? If you keep it, Git Cockpit ignores it from now on. You can undo that in Settings → Projects.")
            case .missing:
                Text("Its folder “\(path)” no longer exists.")
            case .unavailable:
                Text("The volume of “\(path)” is not connected. The folder stays and is ignored from now on.")
            case .none:
                Text("The project has no local clone. The repository on GitHub is not touched.")
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ title: LocalizedStringKey, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            ForEach(items, id: \.self) { Text(verbatim: "• \($0)").font(.callout) }
        }
    }

    private var buttons: some View {
        HStack {
            if isWorking { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if let check {
                switch check.folder {
                case .exists:
                    Button("Move to Trash", role: .destructive) { remove(.trash) }
                        .disabled(!check.folderBlockers.isEmpty && !acceptsLoss)
                    Button("Keep Folder") { remove(.keep) }
                case .missing, .none, .unavailable:
                    Button("Remove Project", role: .destructive) { remove(.keep) }
                }
            }
        }
        .disabled(isWorking)
    }

    private func load() async {
        let store = dataStore.store
        let id = projectID
        do {
            check = try await Task.detached { try store.removalCheck(projectID: id) }.value
        } catch {
            errorMessage = error.userMessage
        }
    }

    private func remove(_ files: ProjectFiles) {
        isWorking = true
        Task {
            do {
                // The sheet has shown what gets lost.
                try await dataStore.removeProject(projectID, files: files)
                dismiss()
            } catch {
                errorMessage = error.userMessage
            }
            isWorking = false
        }
    }
}

// MARK: - Settings

/// Settings → Projects: clones that scans skip, and projects whose folder is gone.
struct ProjectListsSettingsView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    @State private var missing: [RepositoryWrapper] = []

    var body: some View {
        Form {
            Section {
                if dataStore.ignoredPaths.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(dataStore.ignoredPaths) { ignored in
                    row(ignored.path) {
                        Button("Stop Ignoring") { dataStore.unignore(ignored) }
                    }
                }
            } header: {
                Text("Ignored Repositories")
            } footer: {
                Text("Removed projects whose folder you kept. A folder moved in Finder shows up again at its new place.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if missing.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(missing) { project in
                    row(project.localPath ?? "", title: project.name) {
                        // Settings is a window of its own, so the sheet belongs here.
                        Button("Remove…") { removing = RemoveProjectRequest(id: project.id) }
                    }
                }
            } header: {
                Text("Missing Projects")
            } footer: {
                Text("Projects with cards, notes or tags whose folder no longer exists.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: dataStore.revision) { missing = dataStore.missingProjects() }
        .sheet(item: $removing) { request in
            RemoveProjectSheet(projectID: request.id).environment(dataStore)
        }
    }

    @State private var removing: RemoveProjectRequest?

    private func row(_ path: String, title: String? = nil, @ViewBuilder button: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title ?? URL(fileURLWithPath: path).lastPathComponent)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(path)
            Spacer()
            button()
        }
    }
}
