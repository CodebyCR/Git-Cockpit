//
//  AppLanguageTests.swift
//  Git CockpitTests
//

import Foundation
@testable import Git_Cockpit
import GitCockpitCore
import Testing

@Suite("App language")
struct AppLanguageSuite {
    /// Defaults of their own, so the tests never touch the app's language.
    private let domain = "GitCockpitTests-\(UUID().uuidString)"

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(defaults)
    }

    @Test("Without a choice the app follows the system, although the system has languages set")
    func followsSystem() throws {
        try withDefaults { defaults in
            #expect(defaults.stringArray(forKey: AppLanguage.defaultsKey) != nil)
            #expect(AppLanguage.selected(in: defaults, domain: domain) == .system)
        }
    }

    @Test("A choice is stored and read back", arguments: AppLanguage.allCases)
    func roundTrip(language: AppLanguage) throws {
        try withDefaults { defaults in
            AppLanguage.german.save(to: defaults)
            language.save(to: defaults)
            #expect(AppLanguage.selected(in: defaults, domain: domain) == language)
        }
    }

    @Test("Values from System Settings count too: regions are ignored, other languages mean system", arguments: [
        ("de-AT", AppLanguage.german), ("en-GB", .english), ("fr", .system)
    ])
    func systemSettings(identifier: String, expected: AppLanguage) throws {
        try withDefaults { defaults in
            defaults.set([identifier, "en"], forKey: AppLanguage.defaultsKey)
            #expect(AppLanguage.selected(in: defaults, domain: domain) == expected)
        }
    }

    @Test("The app ships every language the setting offers", arguments: AppLanguage.allCases.filter { $0 != .system })
    func isBundled(language: AppLanguage) {
        #expect(Bundle.main.localizations.contains(language.rawValue))
    }
}

/// Reads the string catalog itself, so a new text without a translation fails here.
@Suite("String catalog")
struct StringCatalogSuite {
    private struct Catalog: Decodable {
        struct Entry: Decodable {
            var shouldTranslate: Bool?
            var extractionState: String?
            var localizations: [String: Localization]?
        }
        struct Localization: Decodable {
            var stringUnit: Unit?
            var variations: Variations?

            var units: [Unit] { [stringUnit].compactMap(\.self) + (variations?.plural.map { Array($0.values) } ?? []).compactMap(\.stringUnit) }
        }
        struct Variations: Decodable { var plural: [String: Variation]? }
        struct Variation: Decodable { var stringUnit: Unit? }
        struct Unit: Decodable {
            var state: String
            var value: String
        }
        var strings: [String: Entry]
    }

    private func translatable() throws -> [String: Catalog.Entry] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "GitCockpit/LanguageCatalogs/Localizable.xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file)).strings
            .filter { $0.value.shouldTranslate != false && $0.value.extractionState != "stale" }
    }

    @Test("Every text is translated", arguments: AppLanguage.allCases.filter { $0 != .system && $0 != .english })
    func isComplete(language: AppLanguage) throws {
        let missing = try translatable().filter { _, entry in
            let units = entry.localizations?[language.rawValue]?.units ?? []
            return units.isEmpty || units.contains { $0.state != "translated" || $0.value.isEmpty }
        }
        #expect(missing.keys.sorted() == [])
    }

    @Test("Translations keep the placeholders of the original")
    func placeholders() throws {
        func placeholders(in text: String) -> [String] {
            text.matches(of: /%(?:\d+\$)?(@|lld)/).map { String($0.output.1) }.sorted()
        }
        for (key, entry) in try translatable() {
            for (language, localization) in entry.localizations ?? [:] {
                // A singular may spell the number out ("am letzten Tag"), so only plain texts are compared.
                guard let unit = localization.stringUnit else { continue }
                #expect(placeholders(in: unit.value) == placeholders(in: key), "\(language): \(key)")
            }
        }
    }
}

@Suite("Messages for the user")
struct UserMessageSuite {
    @Test("Details from the store and from GitHub stay part of the message")
    func keepsDetails() {
        #expect(CockpitError.invalidInput("Bad name").userMessage == "Bad name")
        #expect(CockpitError.notFound("card #7").userMessage.contains("card #7"))
        #expect(GitHubAPIError.http(status: 404, message: "Gone").userMessage.contains("404"))
        #expect(GitHubAPIError.http(status: 404, message: "Gone").userMessage.contains("Gone"))
    }

    @Test("Other errors keep the text of the system")
    func otherErrors() {
        let error = CocoaError(.fileNoSuchFile)
        #expect(error.userMessage == error.localizedDescription)
    }
}
