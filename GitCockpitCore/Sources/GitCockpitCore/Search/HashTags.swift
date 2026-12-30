//
//  HashTags.swift
//  GitCockpitCore
//
//  Finds `#word` tags in a card's title and body.
//

import Foundation

public enum HashTags {
    /// The words tagged with `#` in `text`, without the hash, in order, each once (ignoring case).
    ///
    /// Not a tag: `#` plus a number (an issue or card), Markdown headings (`# Title`), anything in code,
    /// URL fragments and color values such as `#FF8800`.
    public static func names(in text: String) -> [String] {
        var text = text
        for pattern in ignored {
            text = pattern.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " "
            )
        }
        var seen: Set<String> = []
        return word.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text) else { return nil }
            let name = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
            guard isTagName(name), seen.insert(key(name)).inserted else { return nil }
            return name
        }
    }

    /// What makes two tag names the same: case doesn't matter, and spaces are written as hyphens
    /// (`#game-boy` is the tag "Game Boy").
    public static func key(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: "-").lowercased()
    }

    private static func isTagName(_ name: String) -> Bool {
        // "#12", "#12-fix" and "#1_2" start with a number of their own: an issue or a card.
        let number = name.prefix { $0.isNumber }
        guard name.contains(where: \.isLetter),
              number.isEmpty || name[number.endIndex].isLetter
        else { return false }
        return !isColor(name)
    }

    /// `FF8800`, `ff8800cc` and the short forms `f80`, `FFF`. Short words from the letters a–f
    /// ("add", "cafe") stay tags unless they are written in capitals.
    private static func isColor(_ name: String) -> Bool {
        guard name.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        switch name.count {
        case 6, 8: return true
        case 3, 4: return name.contains(where: \.isNumber) || name == name.uppercased() || Set(name).count == 1
        default: return false
        }
    }

    /// Code blocks, inline code, URLs and the targets of Markdown links.
    private static let ignored = [
        #"(?ms)^[ \t]*(`{3,}|~{3,}).*?(?:^[ \t]*\1[`~]*[ \t]*$|\z)"#,
        #"(?s)(`+)(?!`).*?(?<!`)\1(?!`)"#,
        #"[A-Za-z][A-Za-z0-9+.-]*://\S+"#,
        #"\]\([^)\s]*\)"#
    ].map(regex)

    /// A hash that starts a word: not after a letter ("C#"), in a path, an entity (`&#39;`) or escaped.
    private static let word = regex(##"(?<![\p{L}\p{N}_&/\\#.=?-])#([\p{L}\p{N}_][\p{L}\p{M}\p{N}_-]*)"##)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo is a programming error.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern)
    }
}
