//
//  SharedNotesView.swift
//  Git Cockpit
//
//  Notes that apply to every project: a list on the left, the selected note on the right.
//

import GitCockpitCore
import SwiftUI

struct SharedNotesView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    @State private var selectedID: Int64?
    @State private var noteToDelete: SharedNote?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: String(localized: "Shared Notes"),
                subtitle: String(localized: "For all projects, also for coding agents. Don’t store credentials here.")
            )
            if dataStore.sharedNotes.isEmpty {
                ContentUnavailableView {
                    Label("No Shared Notes", systemImage: "note.text")
                } description: {
                    Text("Write down what applies to every project: test devices, shared services, CI limits, conventions.")
                } actions: {
                    Button("New Note", action: add)
                }
                .frame(maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    list.frame(width: 230)
                    Divider()
                    if let note = dataStore.sharedNotes.first(where: { $0.id == selectedID }) {
                        SharedNoteEditor(note: note).id(note.id)
                    } else {
                        ContentUnavailableView("No Note Selected", systemImage: "note.text")
                    }
                }
            }
        }
        .contentWell()
        .navigationTitle("Shared Notes")
        .hiddenToolbarTitle()
        .toolbar {
            Button("New Note", systemImage: "square.and.pencil", action: add)
                .help("Add a note for all projects")
        }
        .onAppear { selectedID = selectedID ?? dataStore.sharedNotes.first?.id }
        .confirmationDialog(
            "Delete “\(noteToDelete?.title ?? "")”?",
            isPresented: Binding(get: { noteToDelete != nil }, set: { if !$0 { noteToDelete = nil } }),
            presenting: noteToDelete
        ) { note in
            Button("Delete", role: .destructive) {
                dataStore.deleteSharedNote(note)
                if selectedID == note.id { selectedID = nil }
            }
        }
    }

    private var list: some View {
        List(selection: $selectedID) {
            ForEach(dataStore.sharedNotes) { note in
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.title).lineLimit(1)
                    Text(note.updatedAt, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .tag(note.id)
                .contextMenu {
                    Button("Delete…", systemImage: "trash", role: .destructive) { noteToDelete = note }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .onDeleteCommand { noteToDelete = dataStore.sharedNotes.first { $0.id == selectedID } }
    }

    private func add() {
        if let note = dataStore.addSharedNote(title: String(localized: "New Note")) { selectedID = note.id }
    }
}

/// Title and Markdown text of one note, saved automatically like a project's notes.
private struct SharedNoteEditor: View {
    let note: SharedNote

    @Environment(AppDataStore.self)
    private var dataStore

    private struct Draft: Equatable {
        var title: String
        var content: String

        init(_ note: SharedNote) {
            title = note.title
            content = note.content
        }
    }

    @State private var draft: Draft
    @State private var saved: Draft

    init(note: SharedNote) {
        self.note = note
        _draft = State(initialValue: Draft(note))
        _saved = State(initialValue: Draft(note))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Title", text: $draft.title)
                .textFieldStyle(.plain)
                .font(.title2.bold())
                .padding([.horizontal, .top])
            TextEditor(text: $draft.content)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding()
        }
        .onChange(of: note) { _, note in
            // Edited elsewhere (e.g. via MCP): take it over if there are no unsaved edits.
            guard draft == saved else { return }
            draft = Draft(note)
            saved = draft
        }
        .task(id: draft) {
            guard draft != saved else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            save()
        }
        .onDisappear(perform: save)
    }

    private func save() {
        // An empty title is not saved; the old one stays until there is a new one.
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? saved.title : draft.title
        guard draft != saved, dataStore.sharedNotes.contains(where: { $0.id == note.id }) else { return }
        if dataStore.updateSharedNote(note, title: title, content: draft.content) { saved = draft }
    }
}
