// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation

/// text reworked on this Mac. A transform needs its text in quotes, and a decoder text that is plainly encoded,
/// so `reverse image search` and `base64 decode online` stay searches
nonisolated enum TextAnswer {
    private static let quotes = CharacterSet(charactersIn: "\"“”'‘’")

    static func answer(_ input: String) -> Answer? {
        let typed = input.trimmingCharacters(in: .whitespaces)
        func row(_ title: String, _ caption: String) -> Answer? {
            title.isEmpty ? nil : Answer(id: "text", title: title, caption: caption, art: .symbol("textformat"), action: .copy(title), leads: true)
        }
        func rest(_ openers: [String]) -> String? {
            openers.first { typed.lowercased().hasPrefix($0 + " ") }.map { String(typed.dropFirst($0.count + 1)) }
        }
        if let coded = rest(["base64 decode", "decode base64", "base64 decoded"]), coded.count >= 4, !coded.contains(" "),
            let data = Data(base64Encoded: coded + String(repeating: "=", count: (4 - coded.count % 4) % 4)),
            let plain = String(data: data, encoding: .utf8), plain.allSatisfy({ !$0.isASCII || $0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol || $0 == " " })
        {
            return row(plain, "Base64 decoded")
        }
        if let coded = rest(["url decode", "decode url", "urldecode"]), coded.contains("%"), let plain = coded.removingPercentEncoding, plain != coded {
            return row(plain, "URL decoded")
        }
        for (openers, name, change): ([String], String, (String) -> String) in [
            (["uppercase", "upper case", "capitalise", "capitalize", "all caps"], "Uppercase", { $0.uppercased() }),
            (["lowercase", "lower case"], "Lowercase", { $0.lowercased() }),
            (["title case", "titlecase"], "Title case", { $0.capitalized }),
            (["reverse"], "Reversed", { String($0.reversed()) }),
            (["base64 encode", "base64", "encode base64"], "Base64", { Data($0.utf8).base64EncodedString() }),
            (["url encode", "urlencode", "encode url"], "URL encoded", { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? "" }),
            (["sha256", "sha-256"], "SHA-256", { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }),
            (["md5"], "MD5", { Insecure.MD5.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }),
            (["length of", "length", "count characters in", "character count", "count letters in"], "Characters", { "\($0.count)" }),
            (["word count", "count words in", "words in"], "Words", { "\($0.split { $0.isWhitespace }.count)" }),
        ] {
            guard let quoted = rest(openers), quoted.count > 2, let first = quoted.unicodeScalars.first, let last = quoted.unicodeScalars.last,
                quotes.contains(first), quotes.contains(last)
            else { continue }
            return row(change(String(quoted.dropFirst().dropLast())), name)
        }
        return nil
    }
}
