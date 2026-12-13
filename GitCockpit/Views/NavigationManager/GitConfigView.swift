import SwiftUI

/// Settings → Git: read-only view of `~/.gitconfig`.
struct GitConfigView: View {
    private let content: [String: [String: String]]
    private let path = "\(NSHomeDirectory())/.gitconfig"

    init() {
        content = GlobalGitConfig().getContent() ?? [:]
    }

    private var otherSections: [String] {
        content.keys.filter { $0 != "user" && $0 != "init" }.sorted()
    }

    var body: some View {
        Form {
            Section("User") {
                value("Name", content["user"]?["name"])
                value("Email", content["user"]?["email"])
            }

            Section("Defaults") {
                value("Default Branch", content["init"]?["defaultBranch"])
            }

            if !otherSections.isEmpty {
                Section("All Settings") {
                    ForEach(otherSections, id: \.self) { section in
                        DisclosureGroup(section) {
                            ForEach(content[section, default: [:]].keys.sorted(), id: \.self) { key in
                                value(LocalizedStringKey(key), content[section]?[key])
                            }
                        }
                    }
                }
            }

            Section {
                Button("Open ~/.gitconfig") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
                .disabled(!FileManager.default.fileExists(atPath: path))
            } footer: {
                Text("Edit the file in your editor; changes show up the next time Settings opens.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func value(_ title: LocalizedStringKey, _ value: String?) -> some View {
        LabeledContent(title) {
            Text(value ?? "—")
                .textSelection(.enabled)
                .foregroundStyle(value == nil ? .tertiary : .primary)
        }
    }
}
