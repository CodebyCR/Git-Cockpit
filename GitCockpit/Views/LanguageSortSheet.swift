//
//  LanguageSortSheet.swift
//  Git Cockpit
//
//  Sorting repositories into one folder per main language, with a preview.
//

import AppKit
import GitCockpitCore
import SwiftUI

// MARK: - Sort by language

struct LanguageSortSheet: View {
    let request: LanguageSortRequest

    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.dismiss)
    private var dismiss

    @State private var root: String
    @State private var plan: [LanguageMove] = []
    @State private var selected: Set<String> = []
    @State private var isWorking = false
    @State private var hasLoaded = false
    /// Moves done so far and in total while a sort runs.
    @State private var progress: (done: Int, total: Int)?

    init(request: LanguageSortRequest) {
        self.request = request
        _root = State(initialValue: request.root)
    }

    private var movable: [LanguageMove] { plan.filter { $0.status == .move } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 600, idealWidth: 700, minHeight: 440, idealHeight: 560)
        .task(id: root) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sort by Language").font(.title2.bold())
            Text("""
                Moves each repository into a folder named after its main language. Boards, notes and tags \
                move along. Existing folders are reused, e.g. “swift” for Swift.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Repositories in").foregroundStyle(.secondary)
                Text(abbreviated(request.source)).bold()
                Text("go into").foregroundStyle(.secondary)
                Text(abbreviated(root) + "/<Language>").bold()
                Spacer()
                Button("Change…", action: chooseRoot)
                    .disabled(isWorking)
            }
            .font(.callout)
        }
        .padding()
    }

    @ViewBuilder private var content: some View {
        if isWorking && plan.isEmpty {
            ProgressView("Detecting languages…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hasLoaded && plan.isEmpty {
            ContentUnavailableView(
                "No Repositories", systemImage: "folder", description: Text("There are no repositories in this folder.")
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(groupedPlan, id: \.language) { group in
                    Section(group.language) {
                        ForEach(group.entries) { entry in
                            row(entry)
                        }
                    }
                }
            }
            .overlay { if isWorking && progress == nil { ProgressView().controlSize(.large) } }
        }
    }

    @ViewBuilder private func row(_ entry: LanguageMove) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(entry.projectName)
            Text(detail(for: entry))
                .font(.caption)
                .foregroundStyle(entry.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        if entry.status == .move {
            Toggle(isOn: binding(entry.path)) { label }
                .toggleStyle(.checkbox)
        } else {
            HStack {
                Image(systemName: icon(for: entry.status))
                    .foregroundStyle(entry.status == .moved ? .green : .secondary)
                    .frame(width: 14)
                label
            }
        }
    }

    private var footer: some View {
        HStack {
            if !movable.isEmpty {
                Button(selected.count == movable.count ? "Select None" : "Select All") {
                    selected = selected.count == movable.count ? [] : Set(movable.map(\.path))
                }
            }
            if let progress {
                ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                    Text("\(progress.done) of \(progress.total) moved")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: 240)
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Move \(selected.count) Repositories") {
                Task { await apply() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selected.isEmpty || isWorking)
        }
        .padding()
    }

    private var groupedPlan: [(language: String, entries: [LanguageMove])] {
        let unknown = String(localized: "No Language Found")
        let groups = Dictionary(grouping: plan) { $0.language ?? unknown }
        return groups.keys
            .sorted { lhs, rhs in
                if lhs == unknown || rhs == unknown { return rhs == unknown && lhs != unknown }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            .map { ($0, groups[$0] ?? []) }
    }

    private func detail(for entry: LanguageMove) -> String {
        switch entry.status {
        case .move: String(localized: "\(abbreviated(entry.path)) → \(abbreviated(entry.destinationFolder ?? ""))/")
        case .moved: String(localized: "Moved to \(abbreviated(entry.newPath ?? ""))")
        case .alreadySorted: String(localized: "Already in \(abbreviated(entry.destinationFolder ?? ""))")
        case .unknownLanguage:
            String(localized: "No programming language found, stays in \(abbreviated(entry.path))")
        case .conflict:
            String(localized: "\(abbreviated(entry.destinationFolder ?? ""))/ already has a folder with this name")
        case .failed: entry.error ?? String(localized: "Moving failed")
        }
    }

    private func icon(for status: LanguageMove.Status) -> String {
        switch status {
        case .moved: "checkmark.circle.fill"
        case .alreadySorted: "checkmark"
        case .conflict: "exclamationmark.triangle"
        case .failed: "xmark.octagon"
        case .unknownLanguage, .move: "minus"
        }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func binding(_ path: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(path) },
            set: { isOn in if isOn { selected.insert(path) } else { selected.remove(path) } }
        )
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Sort by Language")
        panel.message = String(localized: "Choose the folder that gets one subfolder per language.")
        panel.prompt = String(localized: "Choose")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: root)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        plan = []
        root = url.path
    }

    private func load() async {
        isWorking = true
        defer { isWorking = false; hasLoaded = true }
        do {
            let store = dataStore.store
            // The source is a folder of repositories, or one repository.
            var paths = try store.localRepositoryPaths(inside: request.source)
            if paths.isEmpty, FileManager.default.fileExists(atPath: request.source + "/.git") {
                paths = [request.source]
            }
            plan = try await store.languageSortPlan(paths: paths, into: root)
            // Moving is opt-in: only a single repository (e.g. "Sort into Language Folder…") is ticked.
            selected = movable.count == 1 ? Set(movable.map(\.path)) : []
        } catch {
            dataStore.errorMessage = error.userMessage
        }
    }

    private func apply() async {
        isWorking = true
        progress = (0, selected.count)
        defer { isWorking = false; progress = nil }
        do {
            plan = try await dataStore.applyLanguageSort(plan, root: root, only: selected) { move in
                progress?.done += 1
                if let index = plan.firstIndex(where: { $0.id == move.id }) { plan[index] = move }
            }
            selected = []
        } catch {
            dataStore.errorMessage = error.userMessage
        }
    }
}
