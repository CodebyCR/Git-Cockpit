//
//  AppLanguage.swift
//  Git Cockpit
//
//  The language of the app, chosen in Settings › General.
//

import AppKit
import SwiftUI

/// Stored in `AppleLanguages` of the app's own defaults, the same place System Settings ›
/// Language & Region › Applications writes to. macOS reads it once at launch, so menus, panels and
/// date formats all follow, but a change needs a relaunch.
///
/// A new language needs a case here and its translations in `Localizable.xcstrings`.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case german = "de"

    static let defaultsKey = "AppleLanguages"

    /// The choice this process was started with; a different `selected` needs a relaunch.
    static let atLaunch = selected()

    var id: Self { self }

    /// Languages are listed by their own name, so everyone finds theirs.
    var title: Text {
        switch self {
        case .system: Text("System")
        case .english: Text(verbatim: "English")
        case .german: Text(verbatim: "Deutsch")
        }
    }

    /// Reads the app's own domain only: a plain lookup would fall back to the system-wide languages.
    /// A language the app doesn't offer (set in System Settings) counts as `system`.
    static func selected(
        in defaults: UserDefaults = .standard,
        domain: String? = Bundle.main.bundleIdentifier
    ) -> AppLanguage {
        guard let domain,
              let languages = defaults.persistentDomain(forName: domain)?[defaultsKey] as? [String],
              let code = languages.first.flatMap({ Locale.Language(identifier: $0).languageCode?.identifier })
        else { return .system }
        return AppLanguage(rawValue: code) ?? .system
    }

    func save(to defaults: UserDefaults = .standard) {
        if self == .system {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set([rawValue], forKey: Self.defaultsKey)
        }
    }

    /// Starts a second instance and quits this one once it runs.
    static func relaunchApp() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        NSApp.terminate(nil)
    }
}
