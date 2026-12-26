// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// durations added up, a clock time moved by one, and working days counted
nonisolated enum SpanAnswer {
    private static let sizes: [Substring: Double] = [
        "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
        "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1,
    ]
    nonisolated(unsafe) private static let piece = /(\d+(?:\.\d+)?) ?([a-z]+)/
    nonisolated(unsafe) private static let clocked = /(\d+):(\d\d):(\d\d)/
    nonisolated(unsafe) private static let short = /(\d+)h(\d\d)/

    /// seconds in `3h 20m`, `2 hours and 30 minutes`, `1h30`, `1:30:00`, and how many units it named; nil unless all of it is a duration
    private static func seconds(_ text: some StringProtocol) -> (total: Double, pieces: Int)? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if let match = typed.wholeMatch(of: clocked), let h = Double(match.1), let m = Double(match.2), let s = Double(match.3), h < 1e11, m < 60, s < 60 {
            return (h * 3600 + m * 60 + s, 3)
        }
        if let match = typed.wholeMatch(of: short), let h = Double(match.1), let m = Double(match.2), h < 1e11, m < 60 { return (h * 3600 + m * 60, 2) }
        var (total, pieces, left) = (0.0, 0, typed.replacing(" and ", with: " ").replacing(",", with: "")[...])
        while let match = left.prefixMatch(of: piece), let amount = Double(match.1), let size = sizes[match.2] {
            (total, pieces) = (total + amount * size, pieces + 1)
            left = left[match.range.upperBound...].drop { $0 == " " }
        }
        return left.isEmpty && pieces > 0 && abs(total) < 1e15 ? (total, pieces) : nil
    }

    private static func spelled(_ seconds: Double) -> String {
        let whole = Int(abs(seconds).rounded())
        let told = [(whole / 86400, "day"), (whole % 86400 / 3600, "hour"), (whole % 3600 / 60, "minute"), (whole % 60, "second")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return (seconds < 0 ? "-" : "") + (told.isEmpty ? "0 seconds" : told.joined(separator: " "))
    }

    static func answer(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        guard text.contains(where: \.isNumber) || text.contains("days ") else { return nil }
        let calendar = Answer.calendar(in: zone)
        return sum(text) ?? moved(text, now: now, calendar: calendar) ?? working(text, today: calendar.startOfDay(for: now), calendar: calendar)
    }

    /// `3h 20m + 45m`, `2h 30m in minutes`, `1:30:00 in seconds`
    private static func sum(_ text: String) -> Answer? {
        func row(_ title: String, _ rest: String) -> Answer {
            var answer = Answer(id: "units", title: title, caption: rest, art: .symbol("timer"), action: .copy(title), leads: true)
            answer.parts = [Answer.Part(value: rest)]
            return answer
        }
        if let split = text.range(of: " in ", options: .backwards), let size = sizes[text[split.upperBound...]], text[split.upperBound...].count > 3,
            let span = seconds(text[..<split.lowerBound]), span.pieces > 1
        {
            let unit = size == 3600 ? "hour" : size == 60 ? "minute" : "second"
            return row("\(Answer.number(span.total / size, digits: 4)) \(unit)\(span.total == size ? "" : "s")", spelled(span.total))
        }
        let terms = text.replacing(" plus ", with: " + ").replacing(" minus ", with: " - ").split(separator: " ")
        var (total, sign, term, count) = (0.0, 1.0, [Substring](), 0)
        for word in terms + ["+"] {
            guard word == "+" || word == "-" else {
                term.append(word)
                continue
            }
            guard let span = seconds(term.joined(separator: " ")) else { return nil }
            (total, count, term, sign) = (total + sign * span.total, count + 1, [], word == "+" ? 1 : -1)
        }
        guard count > 1 else { return nil }
        return row(spelled(total), "\(Answer.number(total / 60, digits: 2)) minutes")
    }

    /// `90 minutes after 3pm`, `8 hours before 6am`, `3pm + 2 hours`, `45 minutes from now`, `in 3 hours`
    private static func moved(_ text: String, now: Date, calendar: Calendar) -> Answer? {
        func clock(_ typed: some StringProtocol) -> Date? {
            guard let (hour, minute, rest) = TimeAnswer.clockTime(Substring(typed)), rest.isEmpty else { return nil }
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)
        }
        var found: (from: Date, by: Double, leads: Bool)?
        for (joiner, sign) in [(" after ", 1.0), (" before ", -1.0), (" + ", 1.0), (" - ", -1.0), (" plus ", 1.0), (" minus ", -1.0)] {
            guard found == nil, let split = text.range(of: joiner) else { continue }
            let (left, right) = (text[..<split.lowerBound], text[split.upperBound...])
            let isSpanFirst = joiner == " after " || joiner == " before "
            if let span = seconds(isSpanFirst ? left : right), let from = clock(isSpanFirst ? right : left) { found = (from, sign * span.total, true) }
        }
        if found == nil, text.hasSuffix(" from now"), let span = seconds(text.dropLast(9)) { found = (now, span.total, true) }
        if found == nil, text.hasSuffix(" ago"), let span = seconds(text.dropLast(4)) { found = (now, -span.total, false) }
        if found == nil, text.hasPrefix("in "), let span = seconds(text.dropFirst(3)) { found = (now, span.total, false) }
        guard let found else { return nil }
        let at = found.from.addingTimeInterval(found.by)
        let title = at.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Answer.locale, timeZone: calendar.timeZone))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
        let day =
            days == 0
            ? "Today"
            : days == 1
                ? "Tomorrow"
                : days == -1 ? "Yesterday" : at.formatted(Answer.date(in: calendar.timeZone).weekday(.wide).day().month(.wide))
        var answer = Answer(id: "time", title: title, caption: day, art: .symbol("clock"), action: .copy(title), leads: found.leads)
        answer.parts = [Answer.Part(value: day)]
        return answer
    }

    /// `working days until 1 march`, `business days between 1 jan and 1 mar`, `10 working days from today`
    private static func working(_ text: String, today: Date, calendar: Calendar) -> Answer? {
        var words = text.replacing("weekdays", with: "week days").replacing("working day ", with: "working days ").split(separator: " ")[...]
        if words.starts(with: ["how", "many"]) { words = words.dropFirst(2) }
        let amount = words.first.flatMap { Int($0) }
        if amount != nil { words = words.dropFirst() }
        guard words.count > 2, ["working", "business", "week"].contains(words[words.startIndex]), words[words.startIndex + 1] == "days" else { return nil }
        let relation = words[words.startIndex + 2]
        let rest = words.dropFirst(3).joined(separator: " ")
        func day(_ phrase: String, future: Bool?) -> Date? {
            ["today", "now"].contains(phrase)
                ? today
                : DateAnswer.date(phrase, today: today, calendar: calendar, future: future)
                    ?? Recurring.date(phrase, today: today, calendar: calendar, future: future ?? true)?.date
        }
        func row(_ title: String, _ rest: String) -> Answer {
            var answer = Answer(id: "dates", title: title, caption: rest, art: .symbol("calendar"), action: .copy(title), leads: true)
            answer.parts = [Answer.Part(value: rest), Answer.Part(value: "Weekends left out, holidays not")]
            return answer
        }
        func long(_ date: Date) -> String {
            date.formatted(Answer.date(in: calendar.timeZone).weekday(.wide).day().month(.wide).year())
        }
        /// working days among the `days` days after `date`; any seven in a row hold the same number
        func worked(_ days: Int, after date: Date) -> Int {
            (0..<days).count { !calendar.isDateInWeekend(calendar.date(byAdding: .day, value: $0 + 1, to: date) ?? date) }
        }
        if let amount {
            guard 1...10000 ~= amount, ["from", "after", "before"].contains(relation), let start = day(rest, future: nil) else { return nil }
            let (step, week) = (relation == "before" ? -1 : 1, max(worked(7, after: start), 1))
            let weeks = (amount - 1) / week
            var (at, left) = (calendar.date(byAdding: .day, value: step * 7 * weeks, to: start) ?? start, amount - weeks * week)
            while left > 0, let next = calendar.date(byAdding: .day, value: step, to: at) {
                at = next
                if !calendar.isDateInWeekend(at) { left -= 1 }
            }
            return row(long(at), "\(amount) working day\(amount == 1 ? "" : "s") \(relation) \(long(start))")
        }
        var ends: (Date, Date)?
        if relation == "between", let split = rest.range(of: " and "), let from = day(String(rest[..<split.lowerBound]), future: nil),
            let to = day(String(rest[split.upperBound...]), future: nil)
        {
            ends = (min(from, to), max(from, to))
        } else if ["until", "till", "til", "to", "before"].contains(relation), let to = day(rest, future: true), to >= today {
            ends = (today, to)
        } else if relation == "since", let from = day(rest, future: false), from <= today {
            ends = (from, today)
        }
        guard let ends, let span = calendar.dateComponents([.day], from: ends.0, to: ends.1).day, span <= 40000 else { return nil }
        let count = span / 7 * worked(7, after: ends.0) + worked(span % 7, after: ends.0)
        return row(
            "\(Answer.number(Double(count))) working day\(count == 1 ? "" : "s")",
            relation == "between" ? "\(long(ends.0)) to \(long(ends.1))" : long(ends.0 == today ? ends.1 : ends.0))
    }
}
