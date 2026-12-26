// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreGraphics
import Foundation

/// something the command bar worked out for what was typed, shown as its own row with one action
nonisolated struct Answer: Sendable {
    enum Art: Sendable {
        case symbol(String)
        /// sRGB, 0…1
        case swatch(red: Double, green: Double, blue: Double)
    }

    enum Action: Sendable {
        case copy(String)
        case open(URL)
    }

    /// the provider's name; one answer shows at a time
    let id: String
    let title: String
    var caption = ""
    /// non-nil makes the answer a card, two rows tall
    var body: String?
    let art: Art
    let action: Action
    /// holds the slot while the real answer is worked out
    var isPending = false
    /// the action's name when Copy or Open isn't it
    var label: String?
    /// sits under the bar's other rows when there's room, where the rest sit under the typed text
    var trails = false
    /// a card's picture, at its trailing edge
    var thumbnail: CGImage?
    /// the plane `thumbnail` shows; set, the picture is a wide one, left out where it would cut the card's text
    var plane: String?
    /// the plane, who took `thumbnail` and its licence
    var credit: String?
    /// what was typed is plainly this and no search, so the row sits above the search row
    var leads = false
    /// a card's journey, drawn above its text
    var leg: Leg?
    /// a dot before a card's text: lit when what it tracks is live
    var isLive: Bool?
    /// a count from now: its value changes at `from` plus or minus whole `every`s, so the bar works it out again then
    var tick: (from: Date, every: TimeInterval)?
    /// further results, each in its own box after the title's and each copied on its own
    var parts: [Part] = []

    struct Part: Sendable {
        var label = ""
        let value: String
    }

    struct Leg: Sendable {
        /// an airport's code and its city
        let from: (code: String, name: String)
        let to: (code: String, name: String)
        /// 0…1 of the way there
        let done: Double
    }

    var isCard: Bool { body != nil }

    /// what VoiceOver calls the row
    var kind: String {
        switch id {
        case "maths": "Calculation"
        case "text": "Text"
        case "facts": "Fact"
        case "chance": "Chance"
        case "person": "Person"
        case "country": "Country"
        case "event": "Event"
        case "units": "Conversion"
        case "currency": "Currency"
        case "time": "Time"
        case "dates": "Date"
        case "timestamp": "Timestamp"
        case "colour": "Colour"
        case "dictionary": "Definition"
        case "weather": "Weather"
        case "air": "Air quality"
        case "wikipedia": "Wikipedia"
        case "flight": "Flight"
        case "parcel": "Parcel"
        case "translate": "Translation"
        case "place": "Place"
        default: "Answer"
        }
    }

    /// what ⌘C copies
    var value: String {
        if case .copy(let text) = action { text } else { title }
    }

    /// Tab puts `value` in the bar to carry on from
    var fills: Bool { !isPending && ["maths", "units", "currency"].contains(id) }

    /// UTF-8 bytes; anything typed past this is read by no parser
    static let longest = 200

    /// whose conventions numbers, dates and units follow; the self-test injects others
    @TaskLocal static var locale = Locale.autoupdatingCurrent

    /// the calendar every date is read, counted and written in: Gregorian whatever the Mac's is, as typed years are,
    /// with the person's language, weekend and first day of the week
    static func calendar(in zone: TimeZone) -> Calendar {
        let own = locale.calendar
        var calendar = Calendar(identifier: .gregorian)
        (calendar.locale, calendar.timeZone) = (locale, zone)
        (calendar.firstWeekday, calendar.minimumDaysInFirstWeek) = (own.firstWeekday, own.minimumDaysInFirstWeek)
        return calendar
    }

    /// a date in `calendar`, for its fields to be chosen
    static func date(in zone: TimeZone) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar(in: zone), timeZone: zone)
    }

    /// numbers as the parsers read them: `1.234,5` is `1234.5` where the comma is the decimal mark.
    /// nil when a number's separators aren't the locale's, as `1,5` isn't in English
    static func plain(_ text: String) -> String? {
        guard text.contains(where: { $0 == "," || $0 == "." }) else { return text }
        let comma = locale.decimalSeparator == ","
        var isSound = true
        let out = text.replacing(/\d[\d.,]*\d/) { run -> String in
            let (mark, group): (Character, Character) = comma ? (",", ".") : (".", ",")
            let sides = run.output.split(separator: mark, omittingEmptySubsequences: false)
            let groups = sides[0].split(separator: group, omittingEmptySubsequences: false)
            let grouped = groups.count > 1 && groups[0].count <= 3 && groups.dropFirst().allSatisfy { $0.count == 3 }
            // a lone dot stays a decimal point everywhere: `3.14`, `25.12`
            if comma, sides.count == 1, !grouped || groups.count == 2 { return String(run.output) }
            guard sides.count <= 2, groups.count == 1 || grouped, sides.count == 1 || !sides[1].contains(group) else {
                isSound = false
                return ""
            }
            return groups.joined() + (sides.count == 2 ? "." + sides[1] : "")
        }
        return isSound ? out : nil
    }

    var verb: String {
        if let label { return label }
        return switch action {
        case .copy: "Copy"
        case .open: "Open"
        }
    }

    /// a figure for display: grouped, at most `digits` significant decimals, scientific past 1e15 and for NaN or infinity
    static func number(_ value: Double, digits: Int = 10, grouped: Bool = true) -> String {
        let magnitude = abs(value)
        if magnitude != 0, !(magnitude < 1e15) || magnitude < 1e-9 {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...6)).locale(locale))
        }
        let whole = magnitude < 1 ? 0 : Int(log10(magnitude)) + 1
        return value.formatted(
            .number.grouping(grouped ? .automatic : .never)
                .precision(.fractionLength(0...max(0, min(digits, 12 - whole)))).locale(locale))
    }
}
