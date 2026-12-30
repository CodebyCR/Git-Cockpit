//
//  GraphStyle.swift
//  Git Cockpit
//
//  Colors and names in the graph view.
//

import GitCockpitCore
import SwiftUI

/// What the color of a card says.
enum GraphCardColor: String, CaseIterable, Identifiable {
    case project, column
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .project: "Project"
        case .column: "Column"
        }
    }
}

enum GraphStyle {
    /// Every project has its own hue, and it keeps it: it follows from the id. Consecutive ids are
    /// a golden-ratio step apart, so they never look alike.
    static func projectColor(_ id: Int64, light: Bool = false) -> Color {
        let hue = (Double(id) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: light ? 0.42 : 0.68, brightness: light ? 0.95 : 0.9)
    }

    static func color(
        of node: ProjectGraph.Node, cards: GraphCardColor, columns: [BoardColumn]
    ) -> Color {
        switch node.kind {
        case .repository:
            return projectColor(node.repositoryID ?? 0)
        case .card:
            if cards == .column {
                return columns.first { $0.key == node.status }?.color.swiftUIColor ?? .gray
            }
            return projectColor(node.repositoryID ?? 0, light: true)
        case .tag:
            return node.color.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .gray
        case .reference:
            return ProjectGraph.EdgeKind.references.color
        }
    }
}

extension ProjectGraph.EdgeKind {
    /// Edges of a tag take the tag's color and those of a card its project's (see `GraphScene`);
    /// this is their color in the legend.
    var color: Color {
        switch self {
        case .belongsTo: .gray
        case .tagged: .brown
        case .mentions: .cyan
        case .dependsOn: .orange
        case .linked: .pink
        case .references: .teal
        }
    }

    /// The direction matters and is drawn as an arrow.
    var isDirected: Bool {
        switch self {
        case .belongsTo, .tagged: false
        case .mentions, .dependsOn, .linked, .references: true
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .belongsTo: "Cards"
        case .tagged: "Tags"
        case .mentions: "Mentions"
        case .dependsOn: "Dependencies"
        case .linked: "Links"
        case .references: "References"
        }
    }
}

extension ProjectGraph.Edge {
    /// How the node at one end relates to the other, e.g. "depends on" or "used by".
    func relation(from id: String) -> LocalizedStringKey {
        let outgoing = source == id
        switch kind {
        case .belongsTo: return outgoing ? "belongs to" : "card"
        case .tagged:
            if outgoing { return "tag" }
            return source.hasPrefix("card:") ? "tagged card" : "tagged project"
        case .mentions: return outgoing ? "mentions" : "mentioned by"
        case .dependsOn: return outgoing ? "depends on" : "used by"
        case .references: return outgoing ? "refers to" : "referred to by"
        case .linked: return (linkKind ?? .relates).relation(outgoing: outgoing)
        }
    }
}

extension CardLinkKind {
    func relation(outgoing: Bool) -> LocalizedStringKey {
        switch self {
        case .relates: "relates to"
        case .blocks: outgoing ? "blocks" : "blocked by"
        case .partOf: outgoing ? "part of" : "contains"
        }
    }
}

extension ProjectGraph.NodeKind {
    var systemImage: String {
        switch self {
        case .repository: "folder.fill"
        case .card: "rectangle.portrait.fill"
        case .tag: "tag.fill"
        case .reference: "link"
        }
    }
}
