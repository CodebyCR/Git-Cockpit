//
//  CardLinksSection.swift
//  Git Cockpit
//
//  The links of a card in the card editor. Adding and removing takes effect right away.
//

import GitCockpitCore
import SwiftUI

struct CardLinksSection: View {
    let card: Card

    @Environment(AppDataStore.self)
    private var dataStore

    @State private var links: [CardLink] = []
    @State private var titles: [Int64: String] = [:]
    @State private var kind: CardLinkKind = .relates
    @State private var query = ""
    @State private var results = SearchResults()
    @State private var errorMessage: String?

    private static let resultLimit = 4

    var body: some View {
        GroupBox("Links") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(links) { link in
                    HStack(spacing: 6) {
                        Text(link.kind.relation(outgoing: link.cardID == card.id))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(title(of: link)).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Remove Link", systemImage: "minus.circle") { remove(link) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Picker("Kind of link", selection: $kind) {
                        ForEach(CardLinkKind.allCases) { Text($0.relation(outgoing: true)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    TextField("Card or project", text: $query)
                        .textFieldStyle(.roundedBorder)
                }
                ForEach(targetProjects) { project in
                    candidate(project.name, systemImage: "folder") { add(project: project.id) }
                }
                ForEach(targetCards) { target in
                    candidate(cardTitle(target), systemImage: "rectangle.portrait") { add(card: target.id) }
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
        .onAppear(perform: load)
        .onChange(of: query) {
            results = query.trimmingCharacters(in: .whitespaces).isEmpty ? SearchResults() : dataStore.search(query)
        }
    }

    private func candidate(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var targetProjects: [RepositoryWrapper] {
        Array(results.projects.filter { $0.id != card.repositoryID }.prefix(Self.resultLimit))
    }

    private var targetCards: [Card] {
        Array(results.cards.filter { $0.id != card.id && $0.status != .done }.prefix(Self.resultLimit))
    }

    /// The card's title, with its project if that is another one.
    private func cardTitle(_ target: Card) -> String {
        guard target.repositoryID != card.repositoryID, let project = dataStore.wrapper(id: target.repositoryID) else {
            return target.title
        }
        return "\(project.name): \(target.title)"
    }

    private func title(of link: CardLink) -> String {
        if let project = link.targetRepositoryID { return dataStore.wrapper(id: project)?.name ?? "" }
        let other = link.cardID == card.id ? link.targetCardID : link.cardID
        return other.flatMap { titles[$0] } ?? ""
    }

    // MARK: Actions

    private func load() {
        do {
            links = try dataStore.store.cardLinks(cardID: card.id)
            let ids = Set(links.flatMap { [$0.cardID, $0.targetCardID].compactMap { $0 } }).subtracting([card.id])
            titles = Dictionary(uniqueKeysWithValues: try ids.map { ($0, cardTitle(try dataStore.store.card(id: $0))) })
        } catch {
            errorMessage = error.userMessage
        }
    }

    private func add(card target: Int64? = nil, project: Int64? = nil) {
        change { try dataStore.store.addCardLink(from: card.id, toCard: target, toRepository: project, kind: kind) }
        query = ""
    }

    private func remove(_ link: CardLink) {
        change { try dataStore.store.deleteCardLink(id: link.id) }
    }

    private func change(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.userMessage
        }
        load()
        dataStore.reload()
    }
}
