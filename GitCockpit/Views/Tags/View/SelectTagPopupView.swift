//
//  SelectTagPopupView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 20.03.24.
//

import GitCockpitCore
import SwiftUI

struct SelectTagPopupView: View {
    @Environment(AppDataStore.self)
    private var dataStore

    @Binding
    var selectedTags: [TagModel]

    @State private var newTagName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if dataStore.tags.isEmpty {
                Text("No tags yet")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                List(dataStore.tags) { tag in
                    Toggle(isOn: binding(for: tag)) {
                        SingleTagView(tag: tag)
                    }
                    .toggleStyle(.checkbox)
                }
                .listStyle(.plain)
                .frame(height: min(CGFloat(dataStore.tags.count) * 30 + 12, 260))
            }

            Divider()

            HStack {
                TextField("New tag", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createTag)
                Button("Add", action: createTag)
                    .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
        }
        .frame(width: 260)
    }

    private func binding(for tag: TagModel) -> Binding<Bool> {
        Binding(
            get: { selectedTags.contains { $0.id == tag.id } },
            set: { isOn in
                if isOn {
                    selectedTags.append(tag)
                } else {
                    selectedTags.removeAll { $0.id == tag.id }
                }
            }
        )
    }

    private func createTag() {
        let name = newTagName.trimmingCharacters(in: .whitespaces)
        guard dataStore.createTag(name: name, color: .random()),
              let tag = dataStore.tags.first(where: { $0.name == name })
        else { return }
        selectedTags.append(tag)
        newTagName = ""
    }
}
