//
//  SearchKey.swift
//  GitCockpitCore
//
//  Search that ignores case, diacritics, spaces and punctuation, so "Git Cockpit" finds
//  "Git-Cockpit", "git_cockpit" and "GitCockpit".
//

import Foundation

public enum SearchKey {
    /// `text` folded to lowercase letters and digits only: "Git-Cockpit (Café)" → "gitcockpitcafe".
    public static func make(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return String(scalars)
    }

    /// Whether `text` contains `query`, ignoring case, diacritics, spaces and punctuation.
    /// A query made only of punctuation (e.g. "%") is matched case-insensitively as typed.
    public static func matches(_ text: String, query: String) -> Bool {
        let key = make(query)
        guard !key.isEmpty else {
            let raw = query.trimmingCharacters(in: .whitespaces)
            return !raw.isEmpty && text.localizedCaseInsensitiveContains(raw)
        }
        return make(text).contains(key)
    }

    /// Whether `text` starts with `query` (same folding as `matches`).
    public static func hasPrefix(_ text: String, query: String) -> Bool {
        let key = make(query)
        return key.isEmpty || make(text).hasPrefix(key)
    }
}
