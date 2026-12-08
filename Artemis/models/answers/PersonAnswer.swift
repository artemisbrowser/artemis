// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// a person's age and dates from Wikidata. Only the name is sent; the counting is `LocalAnswers`' own
enum PersonAnswer {
    enum Ask: Hashable {
        case age, born, died
        /// `unit` is the word the count was asked in: `days`, `weeks`, `months`, `years`, `how long`
        case since(unit: String, death: Bool)
    }

    nonisolated(unsafe) private static let since =
        /(?:how many )?(days|weeks|months|years|how long|time)(?: has it been| have passed)? since (.+?)(?:'s|’s)? (died|death|passed away|was born|birth)/
    nonisolated(unsafe) private static let ago = /how (?:long|many (days|weeks|months|years)) ago (?:did|was) (.+?) (die|born)/
    private nonisolated static let frames: [(opener: String, closer: String, ask: Ask)] = [
        ("how old is ", "", .age), ("how old was ", "", .age), ("", "'s age", .age), ("", "’s age", .age),
        ("when was ", " born", .born), ("when is ", "'s birthday", .born), ("when is ", "’s birthday", .born), ("", "'s birthday", .born),
        ("", "’s birthday", .born), ("", " date of birth", .born), ("date of birth of ", "", .born), ("when did ", " die", .died),
        ("when did ", " pass away", .died), ("", " date of death", .died), ("date of death of ", "", .died),
    ]
    private nonisolated static let nobodies: Set<Substring> = [
        "i", "my", "you", "your", "it", "this", "that", "someone", "somebody", "anyone", "a", "an", "the", "we", "he", "she", "they", "our",
    ]

    /// the name in `how old is x`, `when was x born`, `when did x die`, `days since x died`
    nonisolated static func request(in text: String) -> (name: String, ask: Ask)? {
        let asked = text.trimmingCharacters(in: CharacterSet(charactersIn: "? "))
        var found: (name: Substring, ask: Ask)?
        if let match = asked.wholeMatch(of: since) {
            found = (match.2, .since(unit: String(match.1), death: !match.3.contains("b")))
        } else if let match = asked.wholeMatch(of: ago) {
            found = (match.2, .since(unit: String(match.1 ?? "how long"), death: match.3 == "die"))
        } else if let frame = frames.first(where: { asked.hasPrefix($0.opener) && asked.hasSuffix($0.closer) && asked.count > $0.opener.count + $0.closer.count }) {
            found = (asked.dropFirst(frame.opener.count).dropLast(frame.closer.count), frame.ask)
        }
        guard var (name, ask) = found else { return nil }
        for tail in [" now", " today", " when he died", " when she died", " when they died"] where name.hasSuffix(tail) { name = name.dropLast(tail.count) }
        let words = name.split(separator: " ")
        // one word before `'s birthday` is as often mum's
        guard (asked.hasSuffix("birthday") || asked.hasSuffix("age") ? 2 : 1)...5 ~= words.count, let first = words.first, !nobodies.contains(first),
            name.count >= 3,
            name.allSatisfy({ $0.isLetter || " .'’-".contains($0) })
        else { return nil }
        return (String(name), ask)
    }

    /// a day Wikidata knows to the day in the Gregorian calendar, as `yyyy-mm-dd`
    private static func day(_ claims: [String: Any], _ property: String) -> String? {
        let all = (claims[property] as? [[String: Any]] ?? []).filter { $0["rank"] as? String != "deprecated" }
        let claim = all.first { $0["rank"] as? String == "preferred" } ?? all.first
        guard let value = ((claim?["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any],
            let time = value["time"] as? String, time.hasPrefix("+"), time.count >= 11, value["precision"] as? Int ?? 0 >= 11,
            (value["calendarmodel"] as? String)?.hasSuffix("Q1985727") == true
        else { return nil }
        return String(time.dropFirst().prefix(10))
    }

    static func lookup(_ name: String, ask: Ask, profile: Profile.ID, now: Date = Date(), zone: TimeZone = .current) async -> Answer? {
        let address = WebAnswers.wikidata + "/w/api.php"
        let hits = await WebAnswers.json(
            address, ["action": "wbsearchentities", "format": "json", "search": name, "language": "en", "type": "item", "limit": "3"], profile: profile)
        let ids = (hits?["search"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        guard !ids.isEmpty,
            let reply = await WebAnswers.json(
                address, ["action": "wbgetentities", "format": "json", "ids": ids.joined(separator: "|"), "props": "claims|labels", "languages": "en"],
                profile: profile),
            let entities = reply["entities"] as? [String: [String: Any]]
        else { return nil }
        for id in ids {
            guard let claims = entities[id]?["claims"] as? [String: Any], let born = day(claims, "P569"),
                (claims["P31"] as? [[String: Any]] ?? []).contains(where: {
                    ((($0["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any])?["id"] as? String == "Q5"
                }),
                let label = ((entities[id]?["labels"] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String
            else { continue }
            // a death Wikidata dates only to the year is still a death: no age is given for it
            let isDead = claims["P570"] != nil
            return answer(label, born: born, died: day(claims, "P570"), isDead: isDead, ask: ask, now: now, zone: zone)
        }
        return nil
    }

    static func answer(_ label: String, born: String, died: String?, isDead: Bool, ask: Ask, now: Date, zone: TimeZone) -> Answer? {
        func local(_ phrase: String) -> Answer? { LocalAnswers.answer(for: phrase, now: now, zone: zone) }
        let span = died.flatMap { local("days between \(born) and \($0)")?.parts.last?.value.split(separator: " ") } ?? []
        let lived = span.count > 1 && span[1].hasPrefix("year") ? "aged \(span[0])" : nil
        var found: (title: String, parts: [String])?
        switch ask {
        case .age:
            if let died, let lived, let day = local(died)?.title {
                found = ("Died \(lived)", [local(born)?.title ?? born, day])
            } else if !isDead, let age = local("how old is someone born \(born)") {
                found = (age.title, [local(born)?.title ?? born])
            }
        case .born:
            let age = isDead ? lived.map { "Died \($0)" } : local("how old is someone born \(born)")?.title
            found = local(born).map { ($0.title, [age].compactMap { $0 }) }
        case .died:
            found = died.flatMap { local($0) }.map { ($0.title, [lived?.capitalized, $0.parts.first?.value].compactMap { $0 }) }
        case .since(let unit, let death):
            guard let from = death ? died : born, let count = local("\(unit == "time" ? "how long" : unit) since \(from)") else { return nil }
            found = (count.title, count.parts.map(\.value))
        }
        guard let found else { return nil }
        var answer = Answer(id: "person", title: found.title, caption: "\(label) · Wikidata", art: .symbol("person"), action: .copy(found.title), leads: true)
        answer.parts = ([label] + found.parts + ["Wikidata"]).map { Answer.Part(value: $0) }
        return answer
    }
}
