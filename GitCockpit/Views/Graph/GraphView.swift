//
//  GraphView.swift
//  Git Cockpit
//
//  The open work as a network in space: projects, open cards and tags, and what connects them.
//  One page for all projects (sidebar) and one per project (tab "Graph").
//

import GitCockpitCore
import SwiftUI

/// The graph of all projects, opened from the sidebar.
struct GraphPage: View {
    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: String(localized: "Graph"),
                subtitle: String(localized: "Open cards, projects and tags, and what connects them")
            )
            GraphView(scope: .allProjects)
        }
        .contentWell()
        .navigationTitle("Graph")
        .hiddenToolbarTitle()
    }
}

struct GraphView: View {
    @Environment(AppDataStore.self)
    private var dataStore
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @State private var model: GraphModel
    @State private var query = ""
    @State private var editingCard: Card?
    @AppStorage("graph.cardColor")
    private var cardColor: GraphCardColor = .project
    @AppStorage("graph.autoRotate")
    private var autoRotate = false

    init(scope: GraphScope) {
        _model = State(initialValue: GraphModel(scope: scope))
    }

    var body: some View {
        HStack(spacing: 0) {
            scene
            if let node = model.selectedID.flatMap(model.node) {
                Divider()
                GraphInspector(
                    model: model, node: node,
                    onSelect: { model.focus(on: $0, animated: !reduceMotion) },
                    onOpen: { open(node) },
                    onEdit: edit
                )
                .frame(width: 290)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : CockpitTheme.Motion.smooth, value: model.selectedID == nil)
        // The revision changes with every edit, also those of the MCP server.
        .task(id: dataStore.revision) { await model.load(from: dataStore.store) }
        .task(id: autoRotate) { await rotate() }
        .sheet(item: $editingCard) { card in
            CardEditorView(card: card, wrapper: dataStore.wrapper(id: card.repositoryID)) { message in
                if let message { dataStore.errorMessage = message }
            }
        }
    }

    @ViewBuilder
    private var scene: some View {
        if !model.isLoaded {
            ProgressView("Building the graph…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = model.errorMessage {
            ContentUnavailableView(
                "The graph could not be built", systemImage: "exclamationmark.triangle", description: Text(message)
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.graph.nodes.isEmpty {
            ContentUnavailableView(
                "Nothing open",
                systemImage: "point.3.connected.trianglepath.dotted",
                description: Text("Projects show up here once they have open cards or are connected to each other.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GraphSceneView(model: model, cardColor: cardColor, onOpen: activate)
                .overlay(alignment: .topLeading) { controls }
                .overlay(alignment: .bottomLeading) { GraphLegend(model: model).padding(14) }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Find in graph", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { if let first = model.matches(query).first { select(first) } }
                    .onExitCommand { query = "" }

                optionsMenu

                Button("Show All", systemImage: "arrow.up.left.and.arrow.down.right") {
                    model.showAll(animated: !reduceMotion)
                }
                .labelStyle(.iconOnly)
                .help("Show the whole graph (0)")

                Toggle("Rotate", systemImage: "rotate.3d", isOn: $autoRotate)
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Turn the graph slowly")
            }
            let matches = model.matches(query).prefix(8)
            if !matches.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(matches) { node in
                        Button { select(node) } label: {
                            Label(node.title, systemImage: node.kind.systemImage)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                .frame(width: 280)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
    }

    private var optionsMenu: some View {
        Menu {
            Section("Connections") {
                ForEach(ProjectGraph.EdgeKind.allCases.filter { $0 != .tagged }, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { !model.hiddenEdges.contains(kind) },
                        set: { if $0 { model.hiddenEdges.remove(kind) } else { model.hiddenEdges.insert(kind) } }
                    ))
                }
                Toggle("Tags", isOn: Binding(get: { model.showsTags }, set: { isOn in
                    model.showsTags = isOn
                    if !isOn, model.selectedID.flatMap(model.node)?.kind == .tag { model.selectedID = nil }
                }))
            }
            Picker("Color Cards By", selection: $cardColor) {
                ForEach(GraphCardColor.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Options", systemImage: "line.3.horizontal.decrease")
        }
        .labelStyle(.iconOnly)
        .fixedSize()
        .help("Choose what the graph shows")
    }

    // MARK: Actions

    private func select(_ node: ProjectGraph.Node) {
        query = ""
        model.focus(on: node.id, animated: !reduceMotion)
    }

    /// Double-click or Return: a card opens in the editor, everything else as with `open`.
    private func activate(_ node: ProjectGraph.Node) {
        if let id = node.cardID { edit(id) } else { open(node) }
    }

    /// Projects and cards open the project's board, a tag its library page, a reference the web page.
    private func open(_ node: ProjectGraph.Node) {
        switch node.kind {
        case .repository, .card:
            if let id = node.repositoryID { dataStore.openProject(id, tab: .board) }
        case .tag:
            if let id = node.tagID {
                dataStore.closeProject()
                dataStore.pendingSidebarSelection = .tag(id)
            }
        case .reference:
            if let url = node.url { NSWorkspace.shared.open(url) }
        }
    }

    private func edit(_ cardID: Int64) {
        do {
            editingCard = try dataStore.store.card(id: cardID)
        } catch {
            dataStore.errorMessage = error.userMessage
        }
    }

    /// Turns the graph until the task is cancelled; it pauses while a node is in focus.
    private func rotate() async {
        guard autoRotate else { return }
        while !Task.isCancelled {
            if model.hoveredID == nil, model.selectedID == nil { model.rotate(yaw: 0.0025, pitch: 0) }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

// MARK: - Legend

/// The kinds of connections in the picture, with their number.
private struct GraphLegend: View {
    let model: GraphModel

    var body: some View {
        let counts = Dictionary(grouping: model.visibleEdges, by: \.kind).mapValues(\.count)
        HStack(spacing: 14) {
            ForEach(ProjectGraph.EdgeKind.allCases.filter { $0.isDirected && counts[$0] != nil }, id: \.self) { kind in
                HStack(spacing: 5) {
                    Image(systemName: "arrow.right").foregroundStyle(kind.color)
                    Text(kind.title)
                    Text(counts[kind] ?? 0, format: .number).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.caption)
        .allowsHitTesting(false)
    }
}
