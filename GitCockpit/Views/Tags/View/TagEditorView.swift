//
//  TagEditorView.swift
//  Git Cockpit
//
//  Create or edit a tag: name, color from a palette of distinct hues (or a custom one) and a live preview.
//

import GitCockpitCore
import SwiftUI

struct TagEditorView: View {
    /// `nil` creates a new tag.
    var tag: TagModel?
    var onDone: (TagModel?) -> Void = { _ in }

    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.dismiss)
    private var dismiss

    @State private var name = ""
    @State private var color = TagPalette.colors[6]
    @State private var showsError = false

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var preview: TagModel {
        TagModel(
            id: tag?.id ?? -1,
            name: trimmedName.isEmpty ? String(localized: "Tag") : trimmedName,
            red: color.red, green: color.green, blue: color.blue
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tag == nil ? "New Tag" : "Edit Tag").font(.headline)
                Spacer()
                SingleTagView(tag: preview)
            }

            TextField("Name", text: $name, prompt: Text("e.g. Client, Swift, Archive"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .onChange(of: name) { showsError = false }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 8), count: 6), spacing: 8) {
                ForEach(TagPalette.colors, id: \.self) { candidate in
                    Button {
                        color = candidate
                    } label: {
                        Circle()
                            .fill(candidate.color)
                            .frame(width: 22, height: 22)
                            .overlay {
                                if candidate == color {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(candidate.readableText)
                                }
                            }
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Color"))
                    .accessibilityAddTraits(candidate == color ? .isSelected : [])
                }
            }

            ColorPicker("Custom color", selection: Binding(
                get: { color.color },
                set: { color = ColorComponents.fromColor($0) }
            ), supportsOpacity: false)

            if showsError {
                Text("A tag with this name already exists.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(tag == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear {
            if let tag {
                name = tag.name
                color = tag.color
            } else {
                color = TagPalette.next(avoiding: dataStore.tags)
            }
        }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let tag {
            guard dataStore.updateTag(tag, name: trimmedName, components: color) else {
                showsError = true
                return
            }
            onDone(dataStore.tags.first { $0.id == tag.id })
        } else {
            guard let created = dataStore.createTag(name: trimmedName, components: color) else {
                showsError = true
                return
            }
            onDone(created)
        }
        dismiss()
    }
}
