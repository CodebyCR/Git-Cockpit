//
//  RepositoryModelTests.swift
//  Git CockpitTests
//
//  Created by Christoph Rohde on 07.03.24.
//

import Foundation
@testable import Git_Cockpit
import Testing

@Suite("HEAD parser")
struct GitHeadParserSuite {
    @Test("Reads the checked-out branch, also with slashes", arguments: ["main", "feature/login", "sqlite-mcp-board"])
    func branch(name: String) throws {
        let repository = try TemporaryRepository(head: "ref: refs/heads/\(name)")
        defer { repository.delete() }

        let parser = GitHeadParser(withRepositoryRoot: repository.root)
        #expect(try parser.getCurrentBranch().get() == name)
    }

    @Test("A detached HEAD shows the short commit hash")
    func detached() throws {
        let repository = try TemporaryRepository(head: "4e1f0c2a9b8d7e6f5a4b3c2d1e0f9a8b7c6d5e4f")
        defer { repository.delete() }

        let parser = GitHeadParser(withRepositoryRoot: repository.root)
        #expect(try parser.getCurrentBranch().get() == "4e1f0c2")
    }

    @Test("Unreadable or garbage HEAD files fail")
    func failures() throws {
        let missing = GitHeadParser(withRepositoryRoot: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"))
        #expect(throws: GitHeadError.self) { try missing.getCurrentBranch().get() }

        let repository = try TemporaryRepository(head: "not a ref")
        defer { repository.delete() }
        #expect(throws: GitHeadError.self) {
            try GitHeadParser(withRepositoryRoot: repository.root).getCurrentBranch().get()
        }
    }
}
