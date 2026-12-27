import Foundation
import Testing
@testable import GitCockpitCore

@Suite("Mentions")
struct MentionTests {
    let store: CockpitStore
    let cockpit: RepositoryWrapper
    let info: RepositoryWrapper
    let cli: RepositoryWrapper
    let sudoku: RepositoryWrapper
    let pixelSudoku: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        cockpit = try store.upsertRepository(name: "Git-Cockpit", localPath: "/code/git-cockpit", githubFullName: "CodebyCR/Git-Cockpit")
        info = try store.upsertRepository(name: "Project-Info", localPath: "/code/project-info", githubFullName: "CodebyCR/Project-Info")
        cli = try store.upsertRepository(name: "CLI", localPath: "/code/cli", githubFullName: "CodebyCR/CLI")
        sudoku = try store.upsertRepository(name: "Sudoku", localPath: "/code/sudoku", githubFullName: nil)
        pixelSudoku = try store.upsertRepository(name: "Pixel Sudoku", localPath: "/code/pixel-sudoku", githubFullName: nil)
    }

    func mentions(_ text: String, from card: Card) throws -> [GraphMention.Target] {
        let index = MentionIndex(repositories: try store.repositories(), cards: try allCards())
        return index.mentions(in: text, from: .card(card)).map(\.target)
    }

    func allCards() throws -> [Card] {
        try store.repositories().flatMap { try store.cards(repositoryID: $0.id) }
    }

    @Test func findsURLsFullNamesAndProjectNames() throws {
        let card = try store.addCard(repositoryID: cockpit.id, title: "Graph")
        #expect(try mentions("see https://github.com/CodebyCR/Project-Info/blob/main/README.md", from: card) == [.repository(info.id)])
        #expect(try mentions("uses codebycr/project-info 1.0.0", from: card) == [.repository(info.id)])
        #expect(try mentions("Project Info needs Swift 6.4", from: card) == [.repository(info.id)])
        #expect(try mentions("ProjectInfo", from: card) == [.repository(info.id)])
        // Part of a path or another word: no mention.
        #expect(try mentions("Sources/Project-Info/x.swift and Project-Infos", from: card).isEmpty)
    }

    @Test func shortNamesOwnProjectAndInnerNamesDoNotCount() throws {
        let card = try store.addCard(repositoryID: cockpit.id, title: "Graph")
        // "CLI" is too short to be told from the word; the own project is not a mention.
        #expect(try mentions("the CLI of Git Cockpit", from: card).isEmpty)
        #expect(try mentions("Pixel Sudoku", from: card) == [.repository(pixelSudoku.id)])
        #expect(Set(try mentions("Pixel Sudoku and the old Sudoku", from: card)) == [.repository(pixelSudoku.id), .repository(sudoku.id)])
        // The owner in owner/repo is not the project "CodebyCR".
        let owner = try store.upsertRepository(name: "CodebyCR", localPath: "/code/codebycr", githubFullName: "CodebyCR/CodebyCR")
        #expect(try !mentions("CodebyCR/homebrew-tap", from: card).contains(.repository(owner.id)))
    }

    @Test func cardNumbersStayInTheirProjectUnlessCalledCard() throws {
        let card = try store.addCard(repositoryID: cockpit.id, title: "Graph")
        let sibling = try store.addCard(repositoryID: cockpit.id, title: "Sibling")
        let other = try store.addCard(repositoryID: info.id, title: "Other project")

        #expect(try mentions("after #\(sibling.id)", from: card) == [.card(sibling.id)])
        // #N of another project is likely a PR or build number there.
        #expect(try mentions("build #\(other.id)", from: card).isEmpty)
        #expect(try mentions("see Karte \(other.id) and card #\(other.id)", from: card) == [.card(other.id)])
        #expect(try mentions("this is #\(card.id)", from: card).isEmpty)
        #expect(try mentions("#999 and &#\(sibling.id); and page#\(sibling.id)", from: card).isEmpty)
    }

    @Test func issueNumbersAndURLsPointAtTheirCards() throws {
        let issue = try store.addCard(repositoryID: info.id, title: "Imported issue", status: .issues)
        try store.linkIssue(cardID: issue.id, number: 30, url: URL(string: "https://github.com/CodebyCR/Project-Info/issues/30")!, state: .open)
        let fromGitHub = try store.addCard(repositoryID: info.id, title: "Another issue", status: .issues)
        let fromGitHubCard = try store.linkIssue(
            cardID: fromGitHub.id, number: 40, url: URL(string: "https://github.com/CodebyCR/Project-Info/issues/40")!, state: .open
        )
        let card = try store.addCard(repositoryID: cockpit.id, title: "Graph")
        let sibling = try store.addCard(repositoryID: info.id, title: "Own card")

        #expect(try mentions("blocked by https://github.com/CodebyCR/Project-Info/issues/30", from: card) == [.card(issue.id)])
        // Inside the project, #30 is issue 30, as on GitHub.
        #expect(try mentions("duplicate of #30", from: fromGitHubCard) == [.card(issue.id)])
        // In an issue, a number without an issue is not a card id, not even of the same project.
        #expect(try mentions("see #\(sibling.id)", from: fromGitHubCard).isEmpty)
    }
}

@Suite("Project graph")
struct ProjectGraphTests {
    let store: CockpitStore
    let app: RepositoryWrapper
    let kit: RepositoryWrapper
    let idle: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        app = try store.upsertRepository(name: "Coffee-Lover", localPath: nil, githubFullName: "me/coffee-lover")
        kit = try store.upsertRepository(name: "Coffee-Kit", localPath: nil, githubFullName: "me/coffee-kit")
        idle = try store.upsertRepository(name: "Old-Thing", localPath: nil, githubFullName: "me/old-thing")
    }

    func options() -> ProjectGraphOptions { ProjectGraphOptions(readDependencies: false) }

    @Test func containsOpenCardsMentionsAndLinks() throws {
        let open = try store.addCard(repositoryID: app.id, title: "Brew timer", body: "needs a new API in Coffee Kit")
        let done = try store.addCard(repositoryID: app.id, title: "Shipped", status: .done)
        let kitCard = try store.addCard(repositoryID: kit.id, title: "Timer API", status: .backlog)
        let link = try store.addCardLink(from: open.id, toCard: kitCard.id, kind: .blocks)
        try store.addCardLink(from: open.id, toCard: done.id)

        let graph = try store.projectGraph(options: options())
        let ids = Set(graph.nodes.map(\.id))
        #expect(ids == [
            ProjectGraph.repositoryNodeID(app.id), ProjectGraph.repositoryNodeID(kit.id),
            ProjectGraph.cardNodeID(open.id), ProjectGraph.cardNodeID(kitCard.id)
        ])
        let edges = Set(graph.edges.map { "\($0.kind.rawValue) \($0.source) \($0.target)" })
        #expect(edges == [
            "belongs_to card:\(open.id) repository:\(app.id)",
            "belongs_to card:\(kitCard.id) repository:\(kit.id)",
            "mentions card:\(open.id) repository:\(kit.id)",
            "linked card:\(open.id) card:\(kitCard.id)"
        ])
        let linked = try #require(graph.edges.first { $0.kind == .linked })
        #expect(linked.linkKind == .blocks)
        #expect(linked.linkID == link.id)
        #expect(graph.edges.first { $0.kind == .mentions }?.evidence == "Coffee Kit")
    }

    @Test func idleProjectsAndAutomaticTagsAreOptional() throws {
        try store.addCard(repositoryID: app.id, title: "Open")
        let shared = try store.createTag(name: "Kaffee", red: 0.5, green: 0.3, blue: 0.1)
        let latest = try #require(try store.tags().first { $0.autoTag == .latest })
        try store.setTags([shared.id], forRepository: app.id)
        // Automatic tags cannot be set by hand.
        try store.database.run("INSERT INTO repository_tag (repository_id, tag_id) VALUES (?, ?);", [app.id, latest.id])
        try store.setTags([shared.id], forRepository: idle.id)

        let graph = try store.projectGraph(options: options())
        #expect(!graph.nodes.contains { $0.id == ProjectGraph.repositoryNodeID(idle.id) })
        #expect(graph.nodes.filter { $0.kind == .tag }.map(\.title) == ["Kaffee"])
        #expect(graph.node(ProjectGraph.tagNodeID(shared.id))?.color == ProjectGraph.Color(red: 0.5, green: 0.3, blue: 0.1))

        var all = options()
        all.includeIdleRepositories = true
        all.includeAutomaticTags = true
        let full = try store.projectGraph(options: all)
        #expect(full.nodes.contains { $0.id == ProjectGraph.repositoryNodeID(idle.id) })
        #expect(full.edges.contains { $0.kind == .tagged && $0.source == ProjectGraph.repositoryNodeID(idle.id) })
        #expect(full.nodes.contains { $0.id == ProjectGraph.tagNodeID(latest.id) && $0.automatic == true })
    }

    @Test func neighborhoodFollowsEdgesBothWays() throws {
        let card = try store.addCard(repositoryID: app.id, title: "Uses Coffee-Kit")
        let kitCard = try store.addCard(repositoryID: kit.id, title: "Kit work")
        let graph = try store.projectGraph(options: options())

        let one = graph.neighborhood(of: ProjectGraph.repositoryNodeID(kit.id), depth: 1)
        #expect(Set(one.nodes.map(\.id)) == [
            ProjectGraph.repositoryNodeID(kit.id), ProjectGraph.cardNodeID(kitCard.id), ProjectGraph.cardNodeID(card.id)
        ])
        let two = graph.neighborhood(of: ProjectGraph.repositoryNodeID(kit.id), depth: 2)
        #expect(two.nodes.contains { $0.id == ProjectGraph.repositoryNodeID(app.id) })
        #expect(graph.neighborhood(of: "repository:999", depth: 2).nodes.isEmpty)
    }
}

@Suite("Card links")
struct CardLinkTests {
    let store: CockpitStore
    let one: RepositoryWrapper
    let two: RepositoryWrapper

    init() throws {
        store = try CockpitStore.inMemory()
        one = try store.upsertRepository(name: "One", localPath: "/code/one", githubFullName: nil)
        two = try store.upsertRepository(name: "Two", localPath: "/code/two", githubFullName: nil)
    }

    @Test func linksAreUniqueAndValidated() throws {
        let card = try store.addCard(repositoryID: one.id, title: "A")
        let other = try store.addCard(repositoryID: two.id, title: "B")

        let link = try store.addCardLink(from: card.id, toCard: other.id, kind: .partOf)
        #expect(try store.addCardLink(from: card.id, toCard: other.id, kind: .partOf).id == link.id)
        let toProject = try store.addCardLink(from: card.id, toRepository: two.id)
        #expect(toProject.targetRepositoryID == two.id)
        #expect(try store.cardLinks(cardID: other.id).map(\.id) == [link.id])

        #expect(throws: CockpitError.self) { try store.addCardLink(from: card.id, toCard: card.id) }
        #expect(throws: CockpitError.self) { try store.addCardLink(from: card.id, toRepository: one.id) }
        #expect(throws: CockpitError.self) { try store.addCardLink(from: card.id) }
        #expect(throws: CockpitError.self) { try store.addCardLink(from: card.id, toCard: other.id, toRepository: two.id) }
        #expect(throws: CockpitError.notFound("card #999")) { try store.addCardLink(from: card.id, toCard: 999) }

        try store.deleteCardLink(id: toProject.id)
        #expect(throws: CockpitError.notFound("link #\(toProject.id)")) { try store.deleteCardLink(id: toProject.id) }
    }

    @Test func linksGoWithTheirCards() throws {
        let card = try store.addCard(repositoryID: one.id, title: "A")
        let other = try store.addCard(repositoryID: two.id, title: "B")
        try store.addCardLink(from: card.id, toCard: other.id)
        try store.deleteCard(id: other.id)
        #expect(try store.cardLinks().isEmpty)
    }
}

@Suite("Package dependencies")
struct PackageDependencyTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "deps-\(UUID().uuidString)")

    func write(_ text: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func githubNamesFromEveryURLForm() {
        #expect(PackageDependencies.githubFullName("https://github.com/CodebyCR/Project-Info.git") == "CodebyCR/Project-Info")
        #expect(PackageDependencies.githubFullName("git@github.com:me/kit.git") == "me/kit")
        #expect(PackageDependencies.githubFullName("https://github.com/apple/swift-log") == "apple/swift-log")
        #expect(PackageDependencies.githubFullName("https://gitlab.com/me/kit.git") == nil)
    }

    @Test func readsManifestsResolvedFilesAndXcodeProjectsIntoTheGraph() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
            let package = Package(dependencies: [
                .package(url: "https://github.com/me/kit.git", from: "1.0.0"),
                .package(path: "../../local-lib"),
            ])
            """, to: "app/Core/Package.swift")
        try write(#"{ "pins" : [ { "identity" : "log", "location" : "https://github.com/me/logger" } ], "version" : 2 }"#,
                  to: "app/App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        try write(#"repositoryURL = "https://github.com/me/charts";"#, to: "app/App.xcodeproj/project.pbxproj")
        try write("// package", to: "local-lib/Package.swift")

        let app = root.appending(path: "app").path
        let references = PackageDependencies.references(at: app)
        let locations = Set(references.map(\.location))
        let libPath = root.appending(path: "local-lib").standardizedFileURL.resolvingSymlinksInPath().path
        #expect(locations == [.github("me/kit"), .path(libPath), .github("me/logger"), .github("me/charts")])
        #expect(references.first { $0.location == .github("me/kit") }?.file == "Core/Package.swift")

        let store = try CockpitStore.inMemory()
        let appProject = try store.upsertRepository(name: "App", localPath: app, githubFullName: "me/app")
        let kit = try store.upsertRepository(name: "Kit", localPath: nil, githubFullName: "me/kit")
        let lib = try store.upsertRepository(name: "Local-Lib", localPath: root.appending(path: "local-lib").path, githubFullName: nil)
        let graph = try store.projectGraph()
        let targets = Set(graph.edges.filter { $0.kind == .dependsOn && $0.source == ProjectGraph.repositoryNodeID(appProject.id) }.map(\.target))
        #expect(targets == [ProjectGraph.repositoryNodeID(kit.id), ProjectGraph.repositoryNodeID(lib.id)])
    }
}
