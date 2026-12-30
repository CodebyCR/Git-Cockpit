//
//  SettingsView.swift
//  Git Cockpit
//

import GitCockpitCore
import SwiftUI

struct SettingsView: View {
    @Binding var themeMode: ThemeMode

    var body: some View {
        TabView {
            GeneralSettingsView(themeMode: $themeMode)
                .tabItem { Label("General", systemImage: "gearshape") }

            SearchPathsView()
                .tabItem { Label("Locations", systemImage: "folder") }

            ProjectListsSettingsView()
                .tabItem { Label("Projects", systemImage: "shippingbox") }

            TagConfigView()
                .tabItem { Label("Tags", systemImage: "tag") }

            GitHubAccountSettingsView()
                .tabItem { Label("Account", systemImage: "person.crop.circle") }

            GitConfigView()
                .tabItem { Label("Git", systemImage: "terminal") }
        }
        .frame(width: 620, height: 460)
    }
}

// MARK: - General

/// Preferences of the kanban board, shared by the board and the settings window.
enum BoardSettings {
    /// After adding a card, open it in the editor with the cursor in the description.
    static let openEditorAfterAddKey = "board.openEditorAfterAdd"
}

private struct GeneralSettingsView: View {
    @Binding var themeMode: ThemeMode

    @AppStorage(BoardSettings.openEditorAfterAddKey)
    private var openEditorAfterAdd = true

    @State private var language = AppLanguage.selected()
    @State private var relaunchError: String?

    private var databasePath: String { CockpitStore.defaultDatabaseURL.path }
    private let mcpCommand = "claude mcp add gitcockpit -- /path/to/gitcockpit-mcp"

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $themeMode) {
                    ForEach(ThemeMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Language") {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { $0.title.tag($0) }
                }
                .onChange(of: language) { language.save() }

                if language != AppLanguage.atLaunch {
                    LabeledContent("The new language applies after a relaunch.") {
                        Button("Relaunch Now", action: relaunch)
                    }
                }
                if let relaunchError {
                    Text(relaunchError).foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Open new cards to add a description", isOn: $openEditorAfterAdd)
            } header: {
                Text("Board")
            } footer: {
                Text("After you add a card, its editor opens with the cursor in the description.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Database") {
                    HStack {
                        Text((databasePath as NSString).abbreviatingWithTildeInPath)
                            .textSelection(.enabled)
                            .truncationMode(.middle)
                            .lineLimit(1)
                        Button {
                            NSWorkspace.shared.selectFile(databasePath, inFileViewerRootedAtPath: "")
                        } label: {
                            Image(systemName: "magnifyingglass.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Show in Finder")
                    }
                }

                LabeledContent("Register") {
                    HStack {
                        Text(mcpCommand)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            copyToPasteboard(mcpCommand)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy command")
                    }
                }
            } header: {
                Text("MCP Server & Command Line")
            } footer: {
                Text("""
                    Build with `swift build -c release` in the GitCockpitCore folder. \
                    Register `.build/release/gitcockpit-mcp` with Claude, and use `gitcockpit` in the terminal \
                    (`add`, `clone`, `duplicates`, `search`, `list`). \
                    Both use the same database, so changes appear here live.
                    """)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func relaunch() {
        Task {
            do {
                try await AppLanguage.relaunchApp()
            } catch {
                relaunchError = error.userMessage
            }
        }
    }
}

// MARK: - Account

private struct GitHubAccountSettingsView: View {
    @Environment(GitHubSession.self)
    private var gitHub

    var body: some View {
        if let user = gitHub.user {
            Form {
                Section("GitHub") {
                    HStack(spacing: 12) {
                        AsyncImage(url: user.avatarURL) { image in
                            image.resizable()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())

                        VStack(alignment: .leading) {
                            Text(user.name ?? user.login).font(.headline)
                            Link("@\(user.login)", destination: user.htmlURL)
                        }
                        Spacer()
                        Button("Sign Out", role: .destructive) { gitHub.signOut() }
                    }

                    LabeledContent("Repositories", value: "\(gitHub.repositories.count)")
                    if let lastRefresh = gitHub.lastRefresh {
                        LabeledContent("Last refresh", value: lastRefresh.formatted(.relative(presentation: .named)))
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            GitHubSignInView()
        }
    }
}
