//
//  ProjectInsightsView.swift
//  Git Cockpit
//
//  Project-Info statistics of a local clone: language shares, lines per language,
//  growth over the git history, largest files, hotspots, TODOs and contributors.

import Charts
import GitCockpitCore
import SwiftUI

struct ProjectInsightsView: View {
    let path: String

    @Environment(AppDataStore.self)
    private var dataStore

    private var report: ProjectReport? { dataStore.insights[path] }

    var body: some View {
        Group {
            if let report {
                InsightsContent(report: report)
            } else if dataStore.insightsInProgress.contains(path) {
                ProgressView("Counting lines…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No statistics", systemImage: "chart.bar.xaxis")
            }
        }
        .task(id: path) { await dataStore.loadInsights(for: path) }
    }
}

// MARK: - Content

private struct InsightsContent: View {
    let report: ProjectReport

    private var languageColors: [String: Color] {
        Dictionary(report.languages.map { ($0.language, Color(hex: $0.color)) }) { first, _ in first }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                metrics
                LanguageShareCard(shares: report.shares(by: .bytes), colors: languageColors)
                HStack(alignment: .top, spacing: 16) {
                    LinesPerLanguageCard(languages: report.languages, colors: languageColors)
                    if let history = report.history, history.points.count > 1 {
                        GrowthCard(history: history)
                    }
                }
                HStack(alignment: .top, spacing: 16) {
                    LargestFilesCard(root: report.root, files: report.largestFiles, colors: languageColors)
                    if let git = report.git, !git.contributors.isEmpty {
                        ContributorsCard(contributors: git.contributors)
                    }
                }
                if let hotspots = report.hotspots, !hotspots.isEmpty {
                    HotspotsCard(root: report.root, hotspots: hotspots)
                }
                if !report.todos.isEmpty {
                    TodosCard(root: report.root, todos: report.todos)
                }
            }
            .padding(20)
        }
    }

    private var metrics: some View {
        let total = report.totalLines
        let commentRatio = total.code + total.comment > 0
            ? Double(total.comment) / Double(total.code + total.comment)
            : 0
        let range = report.git?.firstCommitDate.map {
            String(localized: "since \($0.formatted(date: .abbreviated, time: .omitted))")
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(report.totalBytes), countStyle: .file)
        return HStack(spacing: 12) {
            MetricTile(
                title: "Lines of code",
                value: total.code.formatted(),
                detail: String(localized: "\(total.total.formatted()) in total")
            )
            MetricTile(title: "Files", value: report.totalFiles.formatted(), detail: size)
            MetricTile(
                title: "Comments",
                value: commentRatio.formatted(.percent.precision(.fractionLength(1))),
                detail: String(localized: "\(total.comment.formatted()) lines")
            )
            if let git = report.git {
                MetricTile(title: "Commits", value: git.commitCount.formatted(), detail: range ?? "")
                MetricTile(
                    title: "Uncommitted",
                    value: git.uncommittedChanges.formatted(),
                    detail: git.branch.map { String(localized: "on \($0)") } ?? ""
                )
            }
            MetricTile(
                title: "TODO / FIXME",
                value: report.todos.count.formatted(),
                detail: report.todos.isEmpty ? String(localized: "nothing open") : String(localized: "open markers")
            )
        }
    }
}

// MARK: - Cards

/// GitHub-style language bar with a legend.
private struct LanguageShareCard: View {
    let shares: [LanguageShare]
    let colors: [String: Color]

    var body: some View {
        InsightCard(title: "Languages", subtitle: String(localized: "by file size, like GitHub")) {
            if shares.isEmpty {
                Text("No source files recognized.").foregroundStyle(.secondary)
            } else {
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(shares, id: \.language) { share in
                            Rectangle()
                                .fill(colors[share.language] ?? .gray)
                                .frame(width: max(2, (proxy.size.width - CGFloat(shares.count - 1) * 2) * share.share))
                                .help("\(share.language) \(formattedShare(share.share))")
                        }
                    }
                }
                .frame(height: 10)
                .clipShape(Capsule())

                FlowLegend(items: shares.map { ($0.language, $0.share) }, colors: colors)
            }
        }
    }
}

/// Code, comment and blank lines per language as stacked horizontal bars.
private struct LinesPerLanguageCard: View {
    let languages: [LanguageStats]
    let colors: [String: Color]

    private static let parts: [(title: LocalizedStringKey, color: Color)] = [
        ("Code", .accentColor), ("Comments", .green.opacity(0.7)), ("Blank", .secondary.opacity(0.35))
    ]

    private var top: [LanguageStats] {
        Array(languages.sorted { $0.lines.total > $1.lines.total }.prefix(8))
    }

    private static func summary(of lines: LineCounts) -> String {
        String(localized: "\(lines.code) code · \(lines.comment) comments · \(lines.blank) blank")
    }

    var body: some View {
        let maximum = max(top.map(\.lines.total).max() ?? 1, 1)
        InsightCard(title: "Lines per language") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(top, id: \.language) { language in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(colors[language.language] ?? .gray).frame(width: 8, height: 8)
                            Text(language.language).font(.callout).lineLimit(1)
                        }
                        StackedBar(
                            values: [language.lines.code, language.lines.comment, language.lines.blank],
                            colors: Self.parts.map(\.color),
                            maximum: maximum
                        )
                        .help(Self.summary(of: language.lines))
                        Text(language.lines.total.formatted())
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            HStack(spacing: 14) {
                ForEach(Array(Self.parts.enumerated()), id: \.offset) { _, part in
                    HStack(spacing: 5) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Total lines over the git history (first-parent chain).
private struct GrowthCard: View {
    let history: LineHistory

    private var points: [LineHistory.Point] { history.resampled(count: 160) }

    private var subtitle: String? {
        guard let first = history.points.first, let last = history.points.last else { return nil }
        let change = last.lines - first.lines
        let since = first.date.formatted(date: .abbreviated, time: .omitted)
        let signed = change.formatted(.number.sign(strategy: .always(includingZero: true)))
        return String(localized: "\(signed) lines since \(since)")
    }

    var body: some View {
        InsightCard(title: "Growth", subtitle: subtitle) {
            Chart(points, id: \.date) { point in
                AreaMark(x: .value("Date", point.date), y: .value("Lines", point.lines))
                    .foregroundStyle(.linearGradient(
                        colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Date", point.date), y: .value("Lines", point.lines))
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.monotone)
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(minHeight: 220)
        }
    }
}

private struct LargestFilesCard: View {
    let root: String
    let files: [FileStats]
    let colors: [String: Color]

    var body: some View {
        InsightCard(title: "Largest files", subtitle: String(localized: "by lines of code")) {
            let maximum = max(files.map(\.lines.code).max() ?? 1, 1)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(files, id: \.path) { file in
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: root).appending(path: file.path))
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(file.path)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                                Text(file.lines.code.formatted())
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(colors[file.language] ?? .gray)
                                    .frame(width: proxy.size.width * Double(file.lines.code) / Double(maximum))
                            }
                            .frame(height: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(file.path)")
                }
            }
        }
    }
}

/// Files ranked by commits × lines of code: large files that change often are worth splitting up.
private struct HotspotsCard: View {
    let root: String
    let hotspots: [Hotspot]

    var body: some View {
        InsightCard(title: "Hotspots", subtitle: String(localized: "large files that change often")) {
            let maximum = max(hotspots.map(\.score).max() ?? 1, 1)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(hotspots, id: \.path) { hotspot in
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: root).appending(path: hotspot.path))
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(hotspot.path)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                                Text("\(hotspot.commits) changes · \(hotspot.codeLines) lines of code")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(Color(hex: hotspot.color))
                                    .frame(width: proxy.size.width * Double(hotspot.score) / Double(maximum))
                            }
                            .frame(height: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(hotspot.path)")
                }
            }
        }
    }
}

private struct ContributorsCard: View {
    let contributors: [GitInfo.Contributor]

    var body: some View {
        InsightCard(title: "Contributors", subtitle: "\(contributors.count)") {
            let maximum = max(contributors.map(\.commits).max() ?? 1, 1)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(Array(contributors.prefix(8)), id: \.name) { contributor in
                    GridRow {
                        Text(contributor.name).font(.callout).lineLimit(1)
                        StackedBar(values: [contributor.commits], colors: [.accentColor], maximum: maximum)
                        Text(contributor.commits.formatted())
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .frame(maxWidth: 360)
    }
}

private struct TodosCard: View {
    let root: String
    let todos: [TodoItem]

    var body: some View {
        InsightCard(title: "TODO / FIXME / HACK", subtitle: "\(todos.count)") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(todos.prefix(30).enumerated()), id: \.offset) { _, todo in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(todo.tag.rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tint(todo.tag).opacity(0.18), in: Capsule())
                            .foregroundStyle(tint(todo.tag))
                        Text(todo.text.isEmpty ? "—" : todo.text)
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        Button("\(todo.path):\(todo.line)") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: root).appending(path: todo.path))
                        }
                        .buttonStyle(.link)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.head)
                    }
                }
                if todos.count > 30 {
                    Text("and \(todos.count - 30) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func tint(_ tag: TodoItem.Tag) -> Color {
        switch tag.rawValue.lowercased() {
        case "fixme": .red
        case "hack": .orange
        default: .blue
        }
    }
}
