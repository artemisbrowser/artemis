// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// `20 usd in eur`, `$20`, `5 quid to yen`: converted at the ECB's daily reference rates
enum CurrencyAnswer {
    nonisolated struct Query: Hashable, Sendable {
        let amount: Double
        let from: String
        let to: String
        /// a figure and both currencies were typed
        var isWhole = false
    }

    private nonisolated struct Rates: Codable {
        /// the ECB's publication day, `yyyy-MM-dd`
        var day: String
        var fetched: Date
        /// units of each currency one euro buys
        var perEuro: [String: Double]
    }

    private static let storeKey = "answersCurrencyRates"

    private static var rates: Rates? = UserDefaults.standard.data(forKey: storeKey)
        .flatMap { try? JSONDecoder().decode(Rates.self, from: $0) }

    /// rates over 12 h old are asked for again
    static var isStale: Bool { rates.map { $0.fetched.timeIntervalSinceNow < -12 * 3600 } ?? true }

    /// every currency the ECB quotes
    private nonisolated static let codes: Set<String> = [
        "aud", "bgn", "brl", "cad", "chf", "cny", "czk", "dkk", "eur", "gbp", "hkd", "huf", "idr", "ils", "inr", "isk",
        "jpy", "krw", "mxn", "myr", "nok", "nzd", "php", "pln", "ron", "sek", "sgd", "thb", "try", "usd", "zar",
    ]

    private nonisolated static let names: [String: String] = [
        "$": "usd", "dollar": "usd", "dollars": "usd", "us dollars": "usd", "bucks": "usd",
        "€": "eur", "euro": "eur", "euros": "eur",
        "£": "gbp", "pound": "gbp", "pounds": "gbp", "quid": "gbp", "sterling": "gbp",
        "¥": "jpy", "yen": "jpy", "yuan": "cny", "rmb": "cny", "rupees": "inr", "won": "krw", "pesos": "mxn",
        "francs": "chf", "swiss francs": "chf", "canadian dollars": "cad", "australian dollars": "aud",
        "kronor": "sek", "zloty": "pln", "lira": "try", "reais": "brl", "rand": "zar", "baht": "thb", "shekels": "ils",
        "forint": "huf",
    ]

    /// codes that are also words, so they convert only with a target named
    private nonisolated static let words: Set<String> = ["try", "php"]

    private nonisolated static func code(_ name: Substring) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        return codes.contains(name) ? name : names[name]
    }

    /// with no target the amount goes to the locale's currency, or from it to dollars or euros
    nonisolated static func query(in typed: String, home: String? = Answer.locale.currency?.identifier) -> Query? {
        guard typed.utf8.count <= 60, let text = Answer.plain(typed) else { return nil }
        var source = Substring(text)
        var target: String?
        for joiner in [" into ", " in ", " to ", " as ", "="] {
            guard let cut = text.range(of: joiner, options: .backwards) else { continue }
            guard let named = code(text[cut.upperBound...]) else { return nil }
            (source, target) = (text[..<cut.lowerBound], named)
            break
        }
        // `33 gbp eur`, `£33 €`: a last name is the target when what's before it is money in another
        if target == nil {
            for cut in text.indices where text[cut] == " " && code(text[cut...]) != nil && !words.contains(String(text[..<cut])) {
                if let found = query(in: "\(text[..<cut]) to\(text[cut...])", home: home) { return found }
            }
        }
        source = Substring(source.trimmingCharacters(in: .whitespaces))
        var from = source.first.flatMap { names[String($0)] }
        if from != nil { source = source.dropFirst() }
        let digits = source.prefix { $0.isNumber || $0 == "." || $0 == "," || $0 == " " }
        let rest = source[digits.endIndex...]
        if !rest.isEmpty {
            guard from == nil, let named = code(rest) else { return nil }
            from = named
        }
        let figure = digits.filter { $0 != "," && $0 != " " }
        guard let from, let amount = figure.isEmpty ? (target == nil ? nil : 1) : Double(figure) else { return nil }
        if target == nil, words.contains(from), rest.count == 3 { return nil }
        let home = home?.lowercased()
        let to = target ?? (home != from && home.map(codes.contains) == true ? home : nil) ?? (from == "usd" ? "eur" : "usd")
        guard to != from else { return nil }
        return Query(amount: amount, from: from.uppercased(), to: to.uppercased(), isWhole: target != nil && !figure.isEmpty)
    }

    /// from the rates last fetched; nothing is asked of the network here
    static func answer(for text: String) -> Answer? {
        guard rates != nil, text.utf8.count <= Answer.longest, let query = query(in: text.lowercased()) else { return nil }
        return answer(query)
    }

    /// nil once the rates are a day old
    static func answer(_ query: Query) -> Answer? {
        guard let rates, rates.fetched.timeIntervalSinceNow > -86400, let from = rates.perEuro[query.from], let to = rates.perEuro[query.to] else { return nil }
        let value = query.amount / from * to
        let day = (try? Date(rates.day, strategy: .iso8601.year().month().day()))?
            .formatted(.dateTime.day().month(.abbreviated).locale(Answer.locale)) ?? rates.day
        return Answer(
            id: "currency", title: value.formatted(.currency(code: query.to).locale(Answer.locale)),
            caption: "\(query.amount.formatted(.currency(code: query.from).presentation(.fullName).locale(Answer.locale))) · ECB rate, \(day)",
            art: .symbol("banknote"), action: .copy(Answer.number(value, digits: 2, grouped: false)), leads: query.isWhole)
    }

    static func refresh(profile: Profile.ID) async {
        guard isStale,
            let reply = await WebAnswers.json(WebAnswers.rates + "/v1/latest", ["base": "EUR"], profile: profile),
            var perEuro = reply["rates"] as? [String: Double], let day = reply["date"] as? String
        else { return }
        perEuro["EUR"] = 1
        store(day: day, fetched: Date(), perEuro: perEuro)
    }

    /// nil forgets the rates
    static func store(day: String, fetched: Date, perEuro: [String: Double]?) {
        rates = perEuro.map { Rates(day: day, fetched: fetched, perEuro: $0) }
        UserDefaults.standard.set(rates.flatMap { try? JSONEncoder().encode($0) }, forKey: storeKey)
    }
}
