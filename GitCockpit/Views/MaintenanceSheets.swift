//
//  MaintenanceSheets.swift
//  Git Cockpit
//
//  Repository housekeeping: deleting merged branches (this file) and sorting repositories into
//  language folders (LanguageSortSheet.swift). Both preview first and act only on what is checked.
//

import AppKit
import GitCockpitCore
import SwiftUI

// MARK: - Requests

/// Opens the merged-branches sheet for one repository (`path`) or for all of them (nil).
struct BranchCleanupRequest: Identifiable {
    let id = UUID()
    var path: String?
    var title: String

    static var allRepositories: BranchCleanupRequest {
        BranchCleanupRequest(path: nil, title: String(localized: "All repositories"))
    }
}

/// Opens the language sort sheet: the repositories inside `source` go into `<root>/<Language>/`.
struct LanguageSortRequest: Identifiable {
    let id = UUID()
    var root: String
    var source: String

    /// Sorts the repositories of `folder` into language folders inside it.
    init(folder: String) {
        self.init(root: folder, source: folder)
    }

    init(root: String, source: String) {
        self.root = root
        self.source = source
    }
}

// MARK: - Merged branches

struct MergedBranchesSheet: View {
    let request: BranchCleanupRequest

    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.dismiss)
    private var dismiss

    @State private var reports: [MergedBranchReport] = []
    /// "path\u{1f}branch" of the checked branches.
    @State private var selected: Set<String> = []
    @State private var fetchFirst = true
    @AppStorage("branchCleanup.includeRemote")
    private var includeRemote = false
    @State private var isWorking = false
    @State private var hasLoaded = false
    @State private var deletedCount = 0

    private static func key(_ report: MergedBranchReport, _ branch: MergedBranchReport.Branch) -> String {
        report.path + "\u{1f}" + branch.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 520)
        .task { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Clean Up Merged Branches").font(.title2.bold())
            Text(includeRemote
                ? LocalizedStringKey("""
                    Branches that are already in the main branch, merged normally or with “Squash and merge”, \
                    locally and on origin. Branches marked “remote” are deleted on the server. \
                    The checked-out branch and main/master stay.
                    """)
                : LocalizedStringKey("""
                    Local branches that are already in the main branch, merged normally or with “Squash and merge”. \
                    The checked-out branch and main/master stay. Remote branches are not touched.
                    """))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(request.title).font(.headline)
                Spacer()
                Toggle("Fetch first", isOn: $fetchFirst)
                    .help("git fetch --prune before checking, so merges on GitHub are known")
                Toggle("Also delete on remote", isOn: $includeRemote)
                    .help("Also list merged branches on origin and delete them there with git push --delete")
                    .onChange(of: includeRemote) { Task { await load() } }
                    .disabled(isWorking)
                Button("Check Again") { Task { await load() } }
                    .disabled(isWorking)
            }
            .padding(.top, 6)
        }
        .padding()
    }

    @ViewBuilder private var content: some View {
        if isWorking && reports.isEmpty {
            ProgressView(fetchFirst ? "Fetching and checking branches…" : "Checking branches…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hasLoaded && reports.allSatisfy({ $0.branches.isEmpty && $0.errors.isEmpty }) {
            ContentUnavailableView(
                deletedCount > 0 ? "All Clean" : "No Merged Branches",
                systemImage: "checkmark.circle",
                description: Text(deletedCount > 0
                    ? "Deleted \(deletedCount) branch(es)."
                    : "Every local branch has work that is not in the main branch yet.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(reports) { report in
                    if !report.branches.isEmpty || !report.errors.isEmpty || !report.deleted.isEmpty {
                        Section {
                            ForEach(report.branches) { branch in
                                Toggle(isOn: binding(Self.key(report, branch))) {
                                    BranchRow(branch: branch)
                                }
                                .toggleStyle(.checkbox)
                            }
                            ForEach(report.deleted, id: \.self) { name in
                                Label(name, systemImage: "trash")
                                    .foregroundStyle(.secondary)
                                    .strikethrough()
                            }
                            ForEach(report.errors, id: \.self) { error in
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                    .font(.caption)
                            }
                        } header: {
                            HStack {
                                Text(report.projectName)
                                if let base = report.base {
                                    Text("compared with \(base)").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .overlay { if isWorking { ProgressView().controlSize(.large) } }
        }
    }

    private var footer: some View {
        HStack {
            let total = reports.reduce(0) { $0 + $1.branches.count }
            if total > 0 {
                Button(selected.count == total ? "Select None" : "Select All") {
                    selected = selected.count == total ? [] : allKeys
                }
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Delete \(selected.count) Branch(es)", role: .destructive) {
                Task { await deleteSelected() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selected.isEmpty || isWorking)
        }
        .padding()
    }

    private var allKeys: Set<String> {
        Set(reports.flatMap { report in report.branches.map { Self.key(report, $0) } })
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(key) },
            set: { isOn in if isOn { selected.insert(key) } else { selected.remove(key) } }
        )
    }

    private func load() async {
        isWorking = true
        defer { isWorking = false; hasLoaded = true }
        do {
            reports = try await dataStore.store.mergedBranchReports(
                project: request.path, fetch: fetchFirst, includeRemote: includeRemote
            )
            // Deleting is opt-in: only a single branch is ticked for you.
            selected = allKeys.count == 1 ? allKeys : []
        } catch {
            dataStore.errorMessage = error.userMessage
        }
    }

    private func deleteSelected() async {
        isWorking = true
        defer { isWorking = false }
        let chosen = selected
        let current = reports
        let updated = await Task.detached {
            current.map { report in
                let names = Set(report.branches.map(\.name).filter { chosen.contains(report.path + "\u{1f}" + $0) })
                return names.isEmpty ? report : MergedBranches.delete(report, names: names)
            }
        }.value
        deletedCount += updated.reduce(0) { $0 + $1.deleted.count }
        reports = updated
        selected = []
    }
}

private struct BranchRow: View {
    let branch: MergedBranchReport.Branch

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(branch.name).font(.body.monospaced())
                Text(branch.reason == .squashMerged ? "squash-merged" : "merged")
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                if let remoteRef = branch.remoteRef {
                    // Makes clear what leaves the server.
                    Label {
                        if branch.isLocal { Text(verbatim: "+ \(remoteRef)") } else { Text("remote") }
                    } icon: {
                        Image(systemName: "icloud")
                    }
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .foregroundStyle(.red)
                        .background(.red.opacity(0.12), in: Capsule())
                        .help(Text("Deleted on the remote too: git push origin --delete"))
                }
                if branch.upstreamGone {
                    Text("remote deleted")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 4) {
                if let date = branch.lastCommitDate {
                    Text(date, format: .relative(presentation: .named))
                }
                if let subject = branch.lastCommitSubject, !subject.isEmpty {
                    Text("· \(subject)").lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
