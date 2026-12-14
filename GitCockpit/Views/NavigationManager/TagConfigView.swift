//
//  TagConfigView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 17.03.24.
//

import GitCockpitCore
import SwiftUI

struct Shake: GeometryEffect {
    var amount: CGFloat = 8
    var shakesPerUnit = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX:
            amount * sin(animatableData * .pi * CGFloat(shakesPerUnit)), y: 0))
    }
}

/// Settings → Tags.
struct TagConfigView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    @State private var newTagName = ""
    @State private var newTagColor: Color = TagPalette.colors[6].color
    @State private var editingTag: TagModel?
    @State private var shake = 0
    @State private var hint: LocalizedStringKey?

    var body: some View {
        Form {
            Section("New Tag") {
                HStack {
                    TextField("Name", text: $newTagName, prompt: Text("e.g. Client, Swift, Archive"))
                        .modifier(Shake(animatableData: CGFloat(shake)))
                        .onSubmit(createTag)
                    ColorPicker("Color", selection: $newTagColor, supportsOpacity: false)
                        .labelsHidden()
                    Button("Add", action: createTag)
                        .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Tags") {
                if dataStore.tags.isEmpty {
                    Text("No tags yet. Tags help you group repositories, e.g. by client or language.")
                        .foregroundStyle(.secondary)
                }
                ForEach(dataStore.tags) { tag in
                    HStack {
                        SingleTagView(tag: tag)
                        Spacer()
                        let count = dataStore.usageCount(of: tag)
                        Text(count == 1 ? String(localized: "1 repository") : String(localized: "\(count) repositories"))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button {
                            editingTag = tag
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Edit tag")
                        .popover(isPresented: Binding(
                            get: { editingTag?.id == tag.id },
                            set: { if !$0 { editingTag = nil } }
                        )) {
                            TagEditorView(tag: tag)
                        }
                        if tag.isSystemTag {
                            // Built in (favorites): keeps the layout aligned, can't be deleted.
                            Image(systemName: "lock")
                                .foregroundStyle(.tertiary)
                                .help("Built-in tag, can be renamed but not deleted")
                        } else {
                            DeleteTagView(tagToDelete: tag)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { newTagColor = TagPalette.next(avoiding: dataStore.tags).color }
    }

    private func createTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }

        if dataStore.createTag(name: name, color: newTagColor) {
            newTagName = ""
            newTagColor = TagPalette.next(avoiding: dataStore.tags).color
            hint = nil
        } else {
            hint = "A tag with this name already exists."
            withAnimation(.default) { shake += 1 }
        }
    }
}

struct DeleteTagView: View {
    let tagToDelete: TagModel

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var isConfirming = false

    var body: some View {
        Button(role: .destructive) {
            if dataStore.usageCount(of: tagToDelete) > 0 {
                isConfirming = true
            } else {
                dataStore.deleteTag(tagToDelete)
            }
        } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .help("Delete tag")
        .confirmationDialog(
            "Delete “\(tagToDelete.name)”?",
            isPresented: $isConfirming
        ) {
            Button("Delete", role: .destructive) { dataStore.deleteTag(tagToDelete) }
        } message: {
            Text("The tag is removed from all repositories.")
        }
    }
}

#Preview {
    TagConfigView()
        .environment(AppDataStore.preview)
        .frame(width: 600, height: 400)
}
