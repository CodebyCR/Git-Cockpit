//
//  SingleCellView.swift
//  Git Cockpit
//
//  Created by Christoph Rohde on 23.10.23.
//

import GitCockpitCore
import SwiftUI

// MARK: - Repository icon

/// Rounded monogram tile with a stable, name-derived gradient.
struct RepositoryIcon: View {
    let name: String
    var size: CGFloat = 40

    private var hue: Double {
        // Stable across launches (unlike `hashValue`).
        let sum = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Double(sum % 360) / 360
    }

    private var initials: String {
        let words = name
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.55, brightness: 0.95),
                        Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.75)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            // GPU instead of CPU rasterizing of the gradient for each icon scrolled in.
            .drawingGroup()
            .accessibilityHidden(true)
    }
}

// MARK: - Chips

struct InfoChip: View {
    let text: String
    let systemImage: String
    /// Primary at reduced opacity instead of `.secondary`: stays legible on translucent surfaces.
    var tint: Color = .primary.opacity(0.7)

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// Compact row of tag chips: as many as fit, at most `limit`, the rest collapsed into "+n".
struct TagStrip: View {
    let tags: [TagModel]
    var limit = 3

    var body: some View {
        let most = min(tags.count, limit)
        if most > 1 {
            ViewThatFits(in: .horizontal) {
                ForEach((1...most).reversed(), id: \.self) { row(showing: $0) }
            }
        } else {
            row(showing: most)
        }
    }

    private func row(showing count: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(tags.prefix(count)) { tag in
                TagSearchButton(tag: tag, size: .small)
            }
            if tags.count > count {
                Text("+\(tags.count - count)")
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .help(tags.dropFirst(count).map(\.name).joined(separator: ", "))
            }
        }
    }
}

/// "2 clones" capsule for repositories that exist more than once on disk.
struct CloneBadge: View {
    let count: Int

    var body: some View {
        Label("\(count)", systemImage: "square.on.square")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.orange.opacity(0.14), in: Capsule())
            .fixedSize()
            .help("Cloned \(count) times – see the inspector for the state of each clone")
            .accessibilityLabel("\(count) clones")
    }
}

// MARK: - Repository actions

/// Menu items shared by the card's menu, the context menu and the table.
struct RepositoryActions: View {
    let repository: RepositoryModel

    @Environment(AppDataStore.self)
    private var dataStore

    var body: some View {
        Button("Open Board", systemImage: ProjectTab.board.systemImage) {
            dataStore.openProject(for: repository, tab: .board)
        }
        Button("Open Notes", systemImage: ProjectTab.notes.systemImage) {
            dataStore.openProject(for: repository, tab: .notes)
        }
        Button("Show Insights", systemImage: ProjectTab.insights.systemImage) {
            dataStore.openProject(for: repository, tab: .insights)
        }

        Divider()

        if dataStore.isFavorite(repository) {
            Button("Remove from Favorites", systemImage: "star.slash") { dataStore.toggleFavorite(repository) }
        } else {
            Button("Add to Favorites", systemImage: "star") { dataStore.toggleFavorite(repository) }
        }

        Divider()

        Button("Show in Finder", systemImage: "folder") { repository.showLocal() }
        Button("Open in Terminal", systemImage: "terminal") { repository.openInTerminal() }
        Menu("Move To", systemImage: "folder.badge.gearshape") {
            ForEach(dataStore.moveDestinations(for: repository), id: \.self) { folder in
                Button((folder as NSString).abbreviatingWithTildeInPath) {
                    Task { await dataStore.moveRepository(repository, into: folder) }
                }
            }
            if !dataStore.moveDestinations(for: repository).isEmpty { Divider() }
            Button("Choose Folder…") { dataStore.chooseDestinationAndMove(repository) }
            Button("Sort into Language Folder…") {
                dataStore.languageSort = LanguageSortRequest(
                    root: dataStore.languageSortRoot(for: repository), source: repository.pathToRoot
                )
            }
        }
        .disabled(dataStore.movingPaths.contains(repository.pathToRoot))
        Button("Clean Up Merged Branches…", systemImage: "arrow.triangle.branch") {
            dataStore.branchCleanup = BranchCleanupRequest(path: repository.pathToRoot, title: repository.displayName)
        }
        if let url = repository.remoteWebURL {
            Button("Open Remote", systemImage: "safari") { NSWorkspace.shared.open(url) }
        }

        Divider()

        Button("Copy Path", systemImage: "doc.on.doc") { copyToPasteboard(repository.pathToRoot) }
        if let remote = repository.remote {
            Button("Copy Remote URL", systemImage: "link") { copyToPasteboard(remote.absoluteString) }
        }

        if let project = dataStore.wrapper(for: repository) {
            Divider()
            Button("Remove Project…", systemImage: "trash", role: .destructive) {
                dataStore.projectRemoval = RemoveProjectRequest(id: project.id)
            }
        }
    }
}

func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

// MARK: - Card

struct SingleRepositoryView: View {
    let repository: RepositoryModel
    var tags: [TagModel] = []
    var openCards = 0
    /// Number of local clones of the same upstream (1 = no duplicates).
    var cloneCount = 1
    var isSelected = false

    @State private var isHovered = false

    private let shape = RoundedRectangle(cornerRadius: CockpitTheme.Metrics.cardRadius, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            metadata
            // Always reserves the tag row: every card has the same height on its own, so the
            // lazy grid doesn't have to measure a whole row to stretch its cards to one height.
            TagStrip(tags: tags)
                .frame(height: 18, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .glassSurface(isHighlighted: isHovered, isSelected: isSelected)
        .scaleEffect(isHovered ? 1.012 : 1)
        .offset(y: isHovered ? -1 : 0)
        .contentShape(shape)
        .onHover { hovering in
            withAnimation(CockpitTheme.Motion.fast) { isHovered = hovering }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private var header: some View {
        HStack(spacing: 10) {
            RepositoryIcon(name: repository.displayName, size: 38)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(repository.displayName)
                        .font(.system(.headline, design: .rounded))
                        .lineLimit(1)
                    if cloneCount > 1 {
                        CloneBadge(count: cloneCount)
                    }
                }
                Text(repository.abbreviatedPath)
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(repository.pathToRoot)
            }

            Spacer(minLength: 4)

            // A Menu is backed by an AppKit control whose symbol is drawn on the CPU. Only the
            // hovered or selected card gets one; the others keep the space free.
            ZStack {
                if isHovered || isSelected {
                    Menu {
                        RepositoryActions(repository: repository)
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Actions")
                }
            }
            .frame(width: 22, height: 22)
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            InfoChip(text: repository.currentBranch ?? "—", systemImage: "arrow.triangle.branch")
                .layoutPriority(1)

            if let fullName = repository.gitHubFullName {
                // The repo name is already the title, so the owner is the useful part.
                InfoChip(text: String(fullName.split(separator: "/").first ?? ""), systemImage: "cloud")
                    .help("github.com/\(fullName)")
            } else if let host = repository.remoteHost {
                InfoChip(text: host, systemImage: "network")
            }

            if openCards > 0 {
                InfoChip(text: "\(openCards)", systemImage: "checklist", tint: .accentColor)
                    .help("Open cards on the board")
                    .layoutPriority(1)
            }

            Spacer(minLength: 4)

            if let lastModified = repository.lastModified {
                Text(lastModified, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize()
                    .help("Last updated")
            }
        }
    }
}
