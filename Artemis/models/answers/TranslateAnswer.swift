// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import NaturalLanguage
import Translation

/// `translate good morning to french`, `thank you in japanese`: translated on this Mac
enum TranslateAnswer {
    private nonisolated static let languages: [String: String] = {
        let english = Locale(identifier: "en")
        let codes = ["en", "fr", "de", "es", "it", "pt", "nl", "ja", "ko", "zh", "ru", "ar", "hi", "pl", "tr", "uk", "vi", "th", "id"]
        var names = Dictionary(uniqueKeysWithValues: codes.compactMap { code in
            english.localizedString(forLanguageCode: code).map { ($0.lowercased(), code) }
        })
        names["mandarin"] = "zh"
        return names
    }()

    /// the words to translate, in the case they were typed, and the target's language code
    nonisolated static func request(in typed: String) -> (text: String, to: String)? {
        let lowered = typed.lowercased()
        guard lowered.count == typed.count, typed.utf8.count <= 200 else { return nil }
        let asked = lowered.hasPrefix("translate ")
        for joiner in asked ? [" to ", " into ", " in "] : [" in "] {
            guard let cut = lowered.range(of: joiner, options: .backwards), let code = languages[String(lowered[cut.upperBound...])]
            else { continue }
            let from = typed.index(typed.startIndex, offsetBy: asked ? 10 : 0)
            let to = typed.index(typed.startIndex, offsetBy: lowered.distance(from: lowered.startIndex, to: cut.lowerBound))
            guard from < to else { return nil }
            let text = typed[from..<to].trimmingCharacters(in: .whitespaces)
            return text.contains(where: \.isLetter) ? (text, code) : nil
        }
        return nil
    }

    /// nil when the pair isn't installed; nothing is downloaded from the bar
    static func lookup(_ text: String, to code: String) async -> Answer? {
        let recogniser = NLLanguageRecognizer()
        recogniser.processString(text)
        let guess = recogniser.languageHypotheses(withMaximum: 1).first.flatMap { $0.value > 0.6 ? $0.key.rawValue : nil }
        let source = Locale.Language(identifier: guess ?? Locale.current.language.languageCode?.identifier ?? "en")
        let target = Locale.Language(identifier: code)
        guard source.languageCode != target.languageCode,
            let reply = try? await TranslationSession(installedSource: source, target: target).translate(text)
        else { return nil }
        func name(_ language: Locale.Language) -> String {
            language.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) } ?? ""
        }
        return Answer(
            id: "translate", title: reply.targetText, caption: "\(name(target)) · from \(name(source))",
            art: .symbol("translate"), action: .copy(reply.targetText))
    }
}
