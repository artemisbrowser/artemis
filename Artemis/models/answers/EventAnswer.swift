// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// dates of well-known events from `table`: `when did ww2 end`, `how long ago was the moon landing`, `next olympics`.
/// a bare name is a search
nonisolated enum EventAnswer {
    private struct Event {
        let label: String
        let day: String?
        let start: String?
        let end: String?
    }

    /// events by every name, and the events of each series in date order
    private static let events: (named: [String: Event], series: [String: [Event]]) = {
        var named: [String: Event] = [:], series: [String: [Event]] = [:]
        for line in table.split(separator: "\n") {
            let field = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard field.count == 6 else { continue }
            let date = { (text: String) in text.isEmpty ? nil : text }
            let event = Event(label: field[1], day: date(field[2]), start: date(field[3]), end: date(field[4]))
            for name in field[0].split(separator: ";") { named[String(name)] = event }
            for name in field[5].split(separator: ";") { series[String(name), default: []].append(event) }
        }
        return (named, series.mapValues { $0.sorted { ($0.start ?? $0.day ?? "") < ($1.start ?? $1.day ?? "") } })
    }()

    /// which date is asked, and whether it is counted from now
    private enum Ask: Equatable { case when, start, end }
    /// `since` or `until`, and the unit LocalAnswers counts in
    private typealias Count = (word: String, unit: String)

    private static func event(_ name: Substring) -> Event? {
        events.named[name.hasPrefix("the ") ? String(name.dropFirst(4)) : String(name)]
    }

    /// `ww2 ended`, `the titanic sink`: the event and which of its dates a trailing verb asks for
    private static func named(_ rest: Substring) -> (Event, Ask)? {
        if let event = event(rest) { return (event, .when) }
        let verbs: [(String, Ask)] = [
            (" start", .start), (" started", .start), (" begin", .start), (" began", .start), (" end", .end), (" ended", .end),
            (" finish", .end), (" finished", .end), (" happen", .when), (" happened", .when), (" take place", .when), (" occur", .when),
            (" fall", .when), (" fell", .when), (" sink", .when), (" sank", .when), (" come down", .when), (" came down", .when),
        ]
        for (verb, ask) in verbs where rest.hasSuffix(verb) {
            if let event = event(rest.dropLast(verb.count)) { return (event, ask) }
        }
        return nil
    }

    private static let questions: [(opener: String, count: Count?)] = [
        ("when did ", nil), ("when was ", nil), ("when were ", nil), ("when is ", nil), ("when are ", nil),
        ("what year did ", nil), ("what year was ", nil), ("what date was ", nil), ("date of ", nil),
        ("how long ago was ", ("since", "how long")), ("how long ago did ", ("since", "how long")),
        ("how many years ago was ", ("since", "years")), ("how many years ago did ", ("since", "years")),
        ("how long since ", ("since", "how long")), ("how long has it been since ", ("since", "how long")),
        ("how many years since ", ("since", "years")), ("how many days since ", ("since", "days")),
        ("how long until ", ("until", "how long")), ("how many days until ", ("until", "days")),
    ]

    static func answer(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        let asked = Substring(text.trimmingCharacters(in: CharacterSet(charactersIn: "? ")))
        let today = now.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
        for opener in ["when is the next ", "when are the next ", "when's the next ", "next "] where asked.hasPrefix(opener) {
            let upcoming = events.series[String(asked.dropFirst(opener.count))]?.first { ($0.start ?? $0.day ?? "") >= today }
            if let upcoming { return answer(upcoming, .start, ("until", "how long"), now: now, zone: zone) }
        }
        for question in questions where asked.hasPrefix(question.opener) {
            if let (event, ask) = named(asked.dropFirst(question.opener.count)) { return answer(event, ask, question.count, now: now, zone: zone) }
        }
        if asked.hasSuffix(" date"), let event = event(asked.dropLast(5)) { return answer(event, .when, nil, now: now, zone: zone) }
        return nil
    }

    /// a count runs from the end unless the start is asked, and until the start
    private static func answer(_ event: Event, _ ask: Ask, _ count: Count?, now: Date, zone: TimeZone) -> Answer? {
        func local(_ phrase: String) -> Answer? { LocalAnswers.answer(for: phrase, now: now, zone: zone) }
        let utc = TimeZone(identifier: "UTC") ?? zone
        func date(_ text: String) -> Date? { try? Date(text + "T12:00:00Z", strategy: .iso8601) }
        /// before 1752 a date may be Old Style, so it goes without a weekday
        func spoken(_ text: String) -> String? {
            guard let when = date(text) else { return nil }
            if text >= "1752" { return local(text)?.title }
            return when.formatted(Answer.date(in: utc).day().month(.wide).year())
        }
        func distance(_ text: String) -> String? {
            guard let when = date(text), let years = Calendar(identifier: .gregorian).dateComponents([.year], from: when, to: now).year else { return nil }
            let count = years != 0 ? "\(Answer.number(Double(abs(years)), digits: 0)) year\(abs(years) == 1 ? "" : "s")"
                : local("days \(when < now ? "since" : "until") \(text)")?.title
            return count.map { when < now ? "\($0) ago" : "In \($0)" }
        }
        let start = event.start ?? event.day, end = event.end ?? event.day
        var title: String?, parts: [Answer.Part] = []
        if let count {
            guard let day = count.word == "until" || ask == .start ? start : end, let counted = local("\(count.unit) \(count.word) \(day)") else { return nil }
            title = counted.title
            let label = event.day != nil ? "" : day == end ? "Ended" : date(day).map { $0 < now } ?? true ? "Began" : "Begins"
            parts = [spoken(day).map { Answer.Part(label: label, value: $0) }].compactMap { $0 }
                + counted.parts.dropFirst().map { Answer.Part(value: $0.value) }
        } else if ask == .when, event.day == nil, let from = event.start, let to = event.end, let first = date(from), let last = date(to) {
            title = (first..<last).formatted(
                Date.IntervalFormatStyle(
                    date: .long, time: .omitted, locale: Answer.locale, calendar: Answer.calendar(in: utc), timeZone: utc))
            let lasted = local("days between \(from) and \(to)").map { $0.parts.dropFirst().last?.value ?? $0.title }
            parts = [lasted.map { Answer.Part(label: "Lasted", value: $0) }, distance(last < now ? to : from).map {
                Answer.Part(label: last < now ? "Ended" : first < now ? "Began" : "Begins", value: $0)
            }].compactMap { $0 }
        } else if let day = ask == .end ? end : start ?? end {
            title = spoken(day)
            parts = [distance(day).map { Answer.Part(label: event.day != nil ? "" : day == end ? "Ended" : "Began", value: $0) }].compactMap { $0 }
        }
        guard let title else { return nil }
        var answer = Answer(id: "event", title: title, caption: "\(event.label) · Wikidata", art: .symbol("calendar"), action: .copy(title), leads: true)
        answer.parts = [Answer.Part(value: event.label)] + parts
        return answer
    }
}
