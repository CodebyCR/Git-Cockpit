//
//  GitConfigModelTests.swift
//  Git CockpitTests
//
//  Created by Christoph Rohde on 07.03.24.
//

import Foundation
@testable import Git_Cockpit
import Testing

@Suite("Git config parser")
struct GitConfigSuite {
    private let config: GitConfig

    init() throws {
        let path = try #require(Bundle(for: BundleToken.self).path(forResource: "test_gitconfig", ofType: "txt"))
        config = try #require(GitConfig(atPath: path))
    }

    @Test("Parses every section")
    func sections() {
        #expect(Set(config.getContent().keys) == ["core", #"remote "origin""#, "user"])
    }

    @Test("Reads the origin URL")
    func originURL() {
        let url: URL? = config.getOriginURL()
        #expect(url?.absoluteString == "https://github.com/example/repo.git")
    }

    @Test("Reads values of a section")
    func values() {
        #expect(config.getValue(forKey: "core")?["repositoryformatversion"] == "0")
        #expect(config.getValue(forKey: "user")?["name"] == "John Doe")
        #expect(config.getValue(forKey: "missing") == nil)
    }

    @Test("Values may contain an equals sign")
    func valuesWithEqualsSign() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "gitconfig-\(UUID().uuidString)")
        try "[alias]\n    lg = log --format=%h\n    st = status\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        let config = try #require(GitConfig(atPath: file.path))
        #expect(config.getValue(forKey: "alias")?["st"] == "status")
        #expect(config.getValue(forKey: "alias")?["lg"] == "log --format=%h")
    }
}

/// Finds the test bundle (and its resources) from a class inside it.
private final class BundleToken {}
