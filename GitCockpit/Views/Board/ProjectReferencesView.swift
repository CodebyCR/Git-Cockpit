//
//  ProjectReferencesView.swift
//  Git Cockpit
//
//  The "References" tab of a project: forum posts, issues of other repositories, reference projects
//  and other pages, with a note and a status. A click opens the page.
//

import GitCockpitCore
import SwiftUI

struct ProjectReferencesView: View {
    let repositoryID: Int64

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var references: [ProjectReference] = []
    @State private var cardTitles: [Int64: String] = [:]
    @State private var newURL = ""
    @State private var editing: ProjectReference?
    @State private var errorMessage: String?
    @State private var isSyncing = false

    private var open: [ProjectReference] { references.filter(\.isOpen) }
    private var settled: [ProjectReference] { references.filter { !$0.isOpen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            addField
            if references.isEmpty {
                ContentUnavailableView(
                    "No References",
                    systemImage: "link",
                    description: Text("Collect what this project waits for or learns from: forum posts, issues of other repositories, reference projects, documentation.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List {
                    if !open.isEmpty { Section("Open") { rows(open) } }
                    if !settled.isEmpty { Section("Settled") { rows(settled) } }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear(perform: load)
        .onChange(of: dataStore.revision) { load() }
        .task(id: repositoryID) { await sync(silently: true) }
        .sheet(item: $editing) { reference in
            ReferenceEditor(reference: reference, cards: cardTitles) { change in
                perform { try change(dataStore.store) }
            }
        }
    }

    private var addField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Add a link…", text: $newURL, prompt: Text(verbatim: "https://"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                Button {
                    Task { await sync(silently: false) }
                } label: {
                    Label("Sync with GitHub", systemImage: "arrow.triangle.2.circlepath").labelStyle(.iconOnly)
                }
                .disabled(isSyncing || !references.contains { $0.gitHubIssue != nil })
                .help("Fetch the state of linked issues and pull requests")
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .padding()
    }

    private func rows(_ references: [ProjectReference]) -> some View {
        ForEach(references) { reference in
            ReferenceRow(
                reference: reference,
                cardTitle: reference.cardID.flatMap { cardTitles[$0] },
                onToggle: { perform { try dataStore.store.updateReference(id: reference.id, isOpen: !reference.isOpen) } }
            )
            .contextMenu {
                Button("Edit…", systemImage: "pencil") { editing = reference }
                Button("Copy Link", systemImage: "doc.on.doc") { copyToPasteboard(reference.url.absoluteString) }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    perform { try dataStore.store.deleteReference(id: reference.id) }
                }
            }
        }
    }

    // MARK: Actions

    private func load() {
        references = (try? dataStore.store.references(repositoryID: repositoryID)) ?? []
        let cards = (try? dataStore.store.cards(repositoryID: repositoryID)) ?? []
        cardTitles = Dictionary(cards.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    private func add() {
        let url = newURL
        var added: ProjectReference?
        perform { added = try dataStore.store.addReference(repositoryID: repositoryID, url: url) }
        guard let added else { return }
        newURL = ""
        // GitHub knows title and state; everything else gets its title and note by hand.
        if added.gitHubIssue == nil { editing = added } else { Task { await sync(silently: true) } }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.userMessage
        }
        load()
        dataStore.reload()
    }

    private func sync(silently: Bool) async {
        guard !isSyncing, references.contains(where: { $0.gitHubIssue != nil })
                || (try? dataStore.store.references(repositoryID: repositoryID).contains { $0.gitHubIssue != nil }) == true
        else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let result = try await dataStore.issues.syncReferences(repositoryID: repositoryID)
            if !silently { errorMessage = result.errors.first }
            if !result.changed.isEmpty { dataStore.reload() }
        } catch {
            if !silently { errorMessage = error.userMessage }
        }
        load()
    }
}

// MARK: - Row

private struct ReferenceRow: View {
    let reference: ProjectReference
    let cardTitle: String?
    let onToggle: () -> Void

    @Environment(\.openURL)
    private var openURL

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: reference.isOpen ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(reference.isOpen ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
            }
            .buttonStyle(.plain)
            .help(reference.isOpen ? "Mark as settled" : "Mark as open")
            .accessibilityLabel(reference.isOpen ? "Mark as settled" : "Mark as open")

            Button { openURL(reference.url) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: reference.kind.systemImage).foregroundStyle(.secondary)
                        Text(reference.title).lineLimit(1)
                        if let state = reference.remoteState {
                            Text(state == .open ? "open on GitHub" : "closed on GitHub")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .foregroundStyle(state == .open ? .green : .purple)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(reference.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !reference.note.isEmpty {
                        Text(reference.note).font(.callout).lineLimit(3)
                    }
                    if let cardTitle {
                        Label(cardTitle, systemImage: "rectangle.portrait")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(reference.url.absoluteString)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Editor

private struct ReferenceEditor: View {
    let reference: ProjectReference
    /// Cards of the project it can be linked to.
    let cards: [Int64: String]
    let onSave: ((CockpitStore) throws -> Void) -> Void

    @Environment(\.dismiss)
    private var dismiss

    @State private var title: String
    @State private var kind: ReferenceKind
    @State private var note: String
    @State private var cardID: Int64?

    init(
        reference: ProjectReference, cards: [Int64: String], onSave: @escaping ((CockpitStore) throws -> Void) -> Void
    ) {
        self.reference = reference
        self.cards = cards
        self.onSave = onSave
        _title = State(initialValue: reference.title)
        _kind = State(initialValue: reference.kind)
        _note = State(initialValue: reference.note)
        _cardID = State(initialValue: reference.cardID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Reference").font(.headline)
            Text(reference.url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
            Picker("Kind", selection: $kind) {
                ForEach(ReferenceKind.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
            }
            Picker("Card", selection: $cardID) {
                Text("None").tag(Int64?.none)
                ForEach(cards.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }, id: \.key) { card in
                    Text(card.value).lineLimit(1).tag(Int64?.some(card.key))
                }
            }
            Text("Note").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $note)
                .font(.body)
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave { try $0.updateReference(id: reference.id, title: title, kind: kind, note: note, cardID: .some(cardID)) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

extension ReferenceKind {
    var title: LocalizedStringKey {
        switch self {
        case .forum: "Forum"
        case .issue: "Issue or pull request"
        case .project: "Reference project"
        case .docs: "Documentation"
        case .page: "Page"
        }
    }

    var systemImage: String {
        switch self {
        case .forum: "bubble.left.and.bubble.right"
        case .issue: "smallcircle.filled.circle"
        case .project: "shippingbox"
        case .docs: "book"
        case .page: "globe"
        }
    }
}
