//
//  ProjectNotesView.swift
//  Git Cockpit
//

import GitCockpitCore
import SwiftUI

/// Free-form markdown notes of a project, saved automatically.
struct ProjectNotesView: View {
    let wrapper: RepositoryWrapper

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var text = ""
    @State private var lastSaved = ""

    var body: some View {
        TextEditor(text: $text)
            .font(.body.monospaced())
            .scrollContentBackground(.hidden)
            .padding()
            .onAppear {
                text = wrapper.notes
                lastSaved = wrapper.notes
            }
            .onChange(of: wrapper.notes) { _, newValue in
                // Notes edited elsewhere (e.g. via MCP) — take them over if we have no unsaved edits.
                if text == lastSaved {
                    text = newValue
                    lastSaved = newValue
                }
            }
            .task(id: text) {
                guard text != lastSaved else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                save()
            }
            .onDisappear(perform: save)
    }

    private func save() {
        guard text != lastSaved else { return }
        do {
            try dataStore.store.setNotes(text, forRepository: wrapper.id)
            lastSaved = text
            dataStore.reload()
        } catch {
            dataStore.errorMessage = error.localizedDescription
        }
    }
}
