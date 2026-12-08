// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// a country's capital, currency, calling code, population, area, languages and driving side, from `table`.
/// asked by name with the fact: `capital of france`, `japan population`, `what currency does peru use`
nonisolated enum CountryAnswer {
    private struct Country {
        let name: String
        let capitals: [String]
        let currency: String
        let calling: String
        let people: (count: Int, year: String)?
        let area: Double?
        let languages: [String]
        let side: String
    }

    /// by every name lowercased and without accents or a leading "the"
    private static let countries: [String: Country] = {
        var found: [String: Country] = [:]
        for line in table.split(separator: "\n") {
            let field = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard field.count == 9 else { continue }
            let people = field[5].split(separator: "@")
            let country = Country(
                name: field[0], capitals: field[2].split(separator: "/").map(String.init), currency: field[3], calling: field[4],
                people: people.count == 2 ? Int(people[0]).map { ($0, String(people[1])) } : nil, area: Double(field[6]),
                languages: field[7].split(separator: "/").map(String.init), side: field[8])
            for name in [field[0]] + field[1].split(separator: ";").map(String.init) {
                let key = name.lowercased().folding(options: .diacriticInsensitive, locale: nil), bare = key.hasPrefix("the ") ? String(key.dropFirst(4)) : key
                found[bare] = found[bare] ?? country
            }
        }
        return found
    }()

    private enum Fact { case capital, currency, calling, population, area, languages, side }

    /// longest first, so `capital city` is tried before `capital`
    private static let facts: [(name: String, fact: Fact)] = [
        ("international dialling code", .calling), ("official languages", .languages), ("official language", .languages),
        ("telephone code", .calling), ("dialling code", .calling), ("dialing code", .calling), ("calling code", .calling),
        ("country code", .calling), ("capital city", .capital), ("driving side", .side), ("phone code", .calling), ("population", .population),
        ("languages", .languages), ("language", .languages), ("currency", .currency), ("capital", .capital), ("money", .currency), ("area", .area),
        ("size", .area),
    ]

    /// whole questions: the country sits between the two
    private static let questions: [(opener: String, closer: String, fact: Fact)] = [
        ("what currency does ", " use", .currency), ("what money does ", " use", .currency), ("what currency is used in ", "", .currency),
        ("how many people live in ", "", .population), ("how many people are in ", "", .population), ("how big is ", "", .area),
        ("what language do they speak in ", "", .languages), ("what languages do they speak in ", "", .languages),
        ("what language is spoken in ", "", .languages), ("what languages are spoken in ", "", .languages),
        ("which side of the road does ", " drive on", .side), ("what side of the road does ", " drive on", .side),
        ("which side of the road do they drive on in ", "", .side), ("what side of the road do they drive on in ", "", .side),
    ]

    private static func country(_ name: Substring) -> Country? {
        countries[(name.hasPrefix("the ") ? String(name.dropFirst(4)) : String(name)).folding(options: .diacriticInsensitive, locale: nil)]
    }

    static func answer(_ text: String) -> Answer? {
        var asked = Substring(text.trimmingCharacters(in: CharacterSet(charactersIn: "? ")))
        var found: (Country, Fact)?
        for question in questions where asked.hasPrefix(question.opener) && asked.hasSuffix(question.closer) && found == nil {
            if let country = country(asked.dropFirst(question.opener.count).dropLast(question.closer.count)) { found = (country, question.fact) }
        }
        for opener in ["what is the ", "what's the ", "whats the ", "what are the ", "what is ", "what's ", "whats ", "the "] where found == nil && asked.hasPrefix(opener) {
            asked = asked.dropFirst(opener.count)
        }
        for (name, fact) in facts where found == nil {
            for joint in [" of ", " in ", " for "] where asked.hasPrefix(name + joint) {
                if let country = country(asked.dropFirst(name.count + joint.count)) { found = (country, fact) }
            }
            for joint in ["'s ", "’s ", " "] where found == nil && asked.hasSuffix(joint + name) {
                if let country = country(asked.dropLast(name.count + joint.count)) { found = (country, fact) }
            }
        }
        guard let (country, fact) = found else { return nil }
        let lines = facts(of: country)
        guard let title = lines.first(where: { $0.fact == fact })?.value else { return nil }
        let named = country.name + (fact == .population ? country.people.map { " in \($0.year)" } ?? "" : "")
        var answer = Answer(id: "country", title: title, caption: "\(named) · Wikidata", art: .symbol("globe"), action: .copy(title), leads: true)
        let count = fact == .languages && country.languages.count > 1 ? [Answer.Part(value: "\(country.languages.count) official languages")] : []
        answer.parts = [Answer.Part(value: named)] + count
            + lines.filter { $0.fact != fact }.prefix(2 - count.count).map { Answer.Part(label: $0.label, value: $0.value) }
        return answer
    }

    /// in the order the other boxes are offered; a fact the table lacks is left out
    private static func facts(of country: Country) -> [(fact: Fact, label: String, value: String)] {
        let list = { (items: [String]) in items.formatted(.list(type: .and).locale(Answer.locale)) }
        var lines: [(Fact, String, String)] = []
        if !country.capitals.isEmpty { lines.append((.capital, country.capitals.count == 1 ? "Capital" : "Capitals", list(country.capitals))) }
        if let people = country.people {
            lines.append((.population, "Population in \(people.year)", Answer.number(Double(people.count), digits: 0)))
        }
        if !country.currency.isEmpty { lines.append((.currency, "Currency", country.currency.prefix(1).uppercased() + country.currency.dropFirst())) }
        if !country.calling.isEmpty { lines.append((.calling, "Calling code", country.calling)) }
        if !country.languages.isEmpty {
            lines.append((.languages, country.languages.count == 1 ? "Language" : "Languages", list(country.languages)))
        }
        if !country.side.isEmpty { lines.append((.side, "Driving", "Drives on the \(country.side)")) }
        if let area = country.area {
            let size = Measurement(value: area, unit: UnitArea.squareKilometers)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))).locale(Answer.locale))
            lines.append((.area, "Area", size))
        }
        return lines
    }
}
