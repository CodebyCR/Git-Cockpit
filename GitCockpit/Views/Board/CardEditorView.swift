//
//  CardEditorView.swift
//  Git Cockpit
//

import GitCockpitCore
import SwiftUI

struct CardEditorView: View {
    let card: Card
    let wrapper: RepositoryWrapper?
    /// Puts the cursor into the description instead of the title (right after creating a card).
    var focusesDescription = false
    /// Called after saving; passes an error message if something went wrong.
    let onFinish: (String?) -> Void

    @Environment(AppDataStore.self)
    private var dataStore

    @Environment(GitHubSession.self)
    private var gitHub

    @Environment(\.dismiss)
    private var dismiss

    @State private var title: String
    @State private var bodyText: String
    @State private var status: CardStatus
    @State private var labels = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case title, description }

    init(
        card: Card,
        wrapper: RepositoryWrapper?,
        focusesDescription: Bool = false,
        onFinish: @escaping (String?) -> Void
    ) {
        self.card = card
        self.wrapper = wrapper
        self.focusesDescription = focusesDescription
        self.onFinish = onFinish
        _title = State(initialValue: card.title)
        _bodyText = State(initialValue: card.body)
        _status = State(initialValue: card.status)
    }

    private var canCreateIssue: Bool {
        !card.hasIssue && wrapper?.githubFullName != nil && gitHub.user != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Title", text: $title)
                .font(.title3)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .title)

            // A menu, not segments: the user adds columns, and segments stop fitting.
            Picker("Column", selection: $status) {
                ForEach(dataStore.columns) { column in
                    Label {
                        Text(column.title)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(column.color.swiftUIColor)
                    }
                    .tag(column.key)
                }
            }
            .pickerStyle(.menu)

            Text("Description (Markdown)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $bodyText)
                .font(.body.monospaced())
                .frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .focused($focusedField, equals: .description)

            CardLinksSection(card: card)

            issueSection

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Delete", role: .destructive, action: delete)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 520)
        .disabled(isWorking)
        .task {
            // Setting the focus in the same pass as the sheet appears is ignored; wait one turn.
            await Task.yield()
            focusedField = focusesDescription ? .description : .title
        }
    }

    @ViewBuilder
    private var issueSection: some View {
        GroupBox("GitHub Issue") {
            VStack(alignment: .leading, spacing: 8) {
                if let number = card.issueNumber {
                    HStack {
                        IssueBadge(number: number, state: card.issueState, url: card.issueURL)
                        Text("Moving the card to “Done” closes the issue, moving it out reopens it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if wrapper?.githubFullName == nil {
                    Text("This project is not linked to a GitHub repository.")
                        .foregroundStyle(.secondary)
                } else if gitHub.user == nil {
                    Text("Sign in with GitHub to create issues.")
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        TextField("Labels (comma separated)", text: $labels)
                            .textFieldStyle(.roundedBorder)
                        Button("Save & create issue") { Task { await save(createIssue: true) } }
                            .disabled(!canCreateIssue || title.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func save(createIssue: Bool = false) async {
        isWorking = true
        defer { isWorking = false }

        do {
            try dataStore.store.updateCard(id: card.id, title: title, body: bodyText)
            if status != card.status {
                try await dataStore.issues.moveCard(card.id, to: status)
            }
            if createIssue {
                let labelList = labels.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                try await dataStore.issues.createIssue(fromCard: card.id, labels: labelList)
            }
            dataStore.reload()
            onFinish(nil)
            dismiss()
        } catch {
            dataStore.reload()
            errorMessage = error.userMessage
        }
    }

    private func delete() {
        do {
            try dataStore.store.deleteCard(id: card.id)
            dataStore.reload()
            onFinish(nil)
            dismiss()
        } catch {
            errorMessage = error.userMessage
        }
    }
}

// MARK: - Shared board pieces

struct IssueBadge: View {
    let number: Int
    let state: IssueState?
    let url: URL?

    var body: some View {
        let isClosed = state == .closed
        let label = Label("#\(number)", systemImage: isClosed ? "checkmark.circle.fill" : "smallcircle.filled.circle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(isClosed ? .purple : .green)

        if let url {
            Link(destination: url) { label }
                .help(isClosed ? "Closed issue on GitHub" : "Open issue on GitHub")
        } else {
            label
        }
    }
}

extension ColumnColor {
    var swiftUIColor: Color {
        switch self {
        case .gray: .gray
        case .blue: .blue
        case .teal: .teal
        case .mint: .mint
        case .green: .green
        case .yellow: .yellow
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        case .purple: .purple
        case .indigo: .indigo
        case .brown: .brown
        }
    }
}
