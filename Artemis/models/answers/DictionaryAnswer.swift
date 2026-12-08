// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreServices
import Foundation

/// `define serendipity`, `serendipity meaning`: the Mac's own Dictionary, read off the main thread
nonisolated enum DictionaryAnswer {
    /// the word a query asks the meaning of
    static func word(in input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespaces).lowercased()
        var word: Substring?
        for prefix in ["define ", "definition of ", "meaning of "] where text.hasPrefix(prefix) {
            word = text.dropFirst(prefix.count)
        }
        for suffix in [" meaning", " definition"] where word == nil && text.hasSuffix(suffix) {
            word = text.dropLast(suffix.count)
        }
        guard let word, !word.isEmpty, word.count <= 40, word.split(separator: " ").count <= 3,
            word.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" || $0 == "'" })
        else { return nil }
        return String(word)
    }

    static func pending(_ word: String) -> Answer {
        Answer(id: "dictionary", title: word, body: "", art: .symbol("character.book.closed"), action: .open(link(word)), isPending: true, label: "Open in Dictionary")
    }

    static func lookup(_ word: String) async -> Answer? {
        await Task.detached(priority: .userInitiated) {
            let range = CFRange(location: 0, length: (word as NSString).length)
            guard let entry = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? else { return nil }
            return parse(entry, word: word)
        }.value
    }

    private static func link(_ word: String) -> URL {
        URL(string: "dict://" + (word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""))
            ?? URL(filePath: "/System/Applications/Dictionary.app")
    }

    private static let kinds: Set<String> = [
        "noun", "verb", "adjective", "adverb", "preposition", "pronoun", "exclamation", "conjunction", "determiner",
        "abbreviation", "prefix", "suffix",
    ]

    /// Dictionary's plain text runs `headword | pronunciation | kind sense: example | example. • sense…`
    static func parse(_ entry: String, word: String) -> Answer? {
        let parts = entry.components(separatedBy: " | ")
        guard parts.count >= 3 else { return nil }
        var rest = parts[2...].joined(separator: " | ")
        var kind = ""
        if let first = rest.split(separator: " ").first, kinds.contains(String(first)) {
            kind = String(first)
            rest = String(rest.dropFirst(first.count))
        }
        // inflections, grammar notes and a sense number lead the first sense
        while let lead = rest.trimmingCharacters(in: .whitespaces).first, "([".contains(lead) || lead.isNumber {
            rest = rest.trimmingCharacters(in: .whitespaces)
            if lead.isNumber {
                rest = String(rest.drop { $0.isNumber })
            } else if let close = rest.firstIndex(where: { ")]".contains($0) }) {
                rest = String(rest[rest.index(after: close)...])
            } else {
                break
            }
        }
        var sense = rest.trimmingCharacters(in: .whitespaces)
        for stop in [": ", " • ", ". "] {
            if let cut = sense.range(of: stop) { sense = String(sense[..<cut.lowerBound]) }
        }
        sense = sense.trimmingCharacters(in: CharacterSet(charactersIn: " .:;,"))
        guard !sense.isEmpty else { return nil }
        return Answer(
            id: "dictionary", title: parts[0], caption: ["/\(parts[1])/", kind].filter { $0.count > 2 }.joined(separator: " · "),
            body: sense.prefix(1).uppercased() + sense.dropFirst() + ".", art: .symbol("character.book.closed"),
            action: .open(link(word)), label: "Open in Dictionary")
    }
}
