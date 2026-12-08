// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// `time in tokyo`, `tokyo time`, `3pm pst in london`
nonisolated enum TimeAnswer {
    static func answer(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        guard text.contains("time") || text.hasPrefix("now in ") || text.first?.isNumber == true
            || text.hasPrefix("noon") || text.hasPrefix("midnight")
        else { return nil }
        // `time difference london tokyo`, `time difference between new york and paris`, `tokyo time difference`
        var apart: String?
        for opener in ["time difference between ", "time difference "] where apart == nil && text.hasPrefix(opener) { apart = String(text.dropFirst(opener.count)) }
        if text.hasSuffix(" time difference") { apart = String(text.dropLast(16)) }
        if let apart {
            let words = apart.split(separator: " ").filter { !["and", "to", "vs", "from"].contains($0) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
            let pairs = (1..<max(words.count, 1)).lazy.compactMap { cut -> (Place, Place)? in
                guard let a = place(words[..<cut].joined(separator: " ")), let b = place(words[cut...].joined(separator: " ")) else { return nil }
                return (a, b)
            }
            guard let (from, to) = pairs.first ?? place(words.joined(separator: " ")).map({ (Place(zone: zone, label: "here"), $0) }) else { return nil }
            let hours = Double(to.zone.secondsFromGMT(for: now) - from.zone.secondsFromGMT(for: now)) / 3600
            let title = hours == 0 ? "Same time" : "\(Answer.number(abs(hours))) hour\(abs(hours) == 1 ? "" : "s") \(hours > 0 ? "ahead" : "behind")"
            func told(_ place: Place) -> String {
                let time = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Answer.locale, timeZone: place.zone))
                return place.label == "here" ? "\(time) here" : "\(place.label) \(time)"
            }
            var answer = Answer(
                id: "time", title: title, caption: "\(to.label) from \(from.label)", art: .symbol("clock"), action: .copy(title), leads: true)
            answer.parts = [Answer.Part(value: told(to)), Answer.Part(value: told(from))]
            return answer
        }
        for prefix in nowPrefixes where text.hasPrefix(prefix) {
            return place(String(text.dropFirst(prefix.count))).map { clock(now, in: $0, from: zone) }
        }
        for suffix in [" time now", " time"] where text.hasSuffix(suffix) {
            return place(String(text.dropLast(suffix.count))).map { clock(now, in: $0, from: zone) }
        }
        for joiner in [" in ", " to "] {
            guard let split = text.range(of: joiner, options: .backwards),
                let (hour, minute, rest) = clockTime(text[..<split.lowerBound]),
                let target = place(String(text[split.upperBound...]))
            else { continue }
            let source = rest.isEmpty ? Place(zone: zone, label: "") : place(String(rest))
            guard let source else { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = source.zone
            guard let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { continue }
            var there = calendar
            there.timeZone = target.zone
            let here = calendar.dateComponents([.year, .month, .day], from: date)
            let shift = calendar.dateComponents([.day], from: here, to: there.dateComponents([.year, .month, .day], from: date)).day ?? 0
            let day = shift > 0 ? " · next day" : shift < 0 ? " · previous day" : ""
            let title = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Answer.locale, timeZone: target.zone))
            return Answer(
                id: "time", title: title, caption: target.label + " · " + abbreviation(target.zone, at: date) + day,
                art: .symbol("clock"), action: .copy(title))
        }
        return nil
    }

    private static let nowPrefixes = [
        "what time is it in ", "what's the time in ", "whats the time in ", "what is the time in ",
        "current time in ", "time now in ", "time in ", "now in ", "time ",
    ]

    private struct Place {
        let zone: TimeZone
        let label: String
    }

    private static func clock(_ now: Date, in place: Place, from zone: TimeZone) -> Answer {
        let title = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Answer.locale, timeZone: place.zone))
        let day = now.formatted(Date.FormatStyle(locale: Answer.locale, timeZone: place.zone).weekday(.abbreviated).day().month(.abbreviated))
        let hours = Double(place.zone.secondsFromGMT(for: now) - zone.secondsFromGMT(for: now)) / 3600
        let gap = hours == 0 ? "same time" : "\(Answer.number(abs(hours))) h \(hours > 0 ? "ahead" : "behind")"
        return Answer(
            id: "time", title: title, caption: [place.label, day, gap].joined(separator: " · "),
            art: .symbol("clock"), action: .copy(title))
    }

    private static func abbreviation(_ zone: TimeZone, at date: Date) -> String {
        zone.abbreviation(for: date).map { $0 == "GMT+0" ? "GMT" : $0 } ?? zone.identifier
    }

    /// `3pm`, `3:30 pm`, `15:00`, `noon`, `midnight`, and whatever follows it
    static func clockTime(_ text: Substring) -> (hour: Int, minute: Int, rest: Substring)? {
        for (word, hour) in [("noon", 12), ("midnight", 0)] where text.hasPrefix(word) {
            return (hour, 0, text.dropFirst(word.count).drop { $0 == " " })
        }
        let hourDigits = text.prefix { $0.isNumber }
        guard (1...2).contains(hourDigits.count), var hour = Int(hourDigits) else { return nil }
        var rest = text.dropFirst(hourDigits.count)
        var minute = 0
        let hasMinutes = rest.hasPrefix(":")
        if hasMinutes {
            let digits = rest.dropFirst().prefix { $0.isNumber }
            guard digits.count == 2, let value = Int(digits), value < 60 else { return nil }
            minute = value
            rest = rest.dropFirst(3)
        }
        rest = rest.drop { $0 == " " }
        let half = rest.hasPrefix("am") ? "am" : rest.hasPrefix("pm") ? "pm" : nil
        if let half {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
            rest = rest.dropFirst(2)
            guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        }
        guard half != nil || hasMinutes, hour < 24 else { return nil }
        return (hour, minute, rest.drop { $0 == " " })
    }

    private static func place(_ name: String) -> Place? {
        places[name.trimmingCharacters(in: CharacterSet(charactersIn: " ?"))]
    }

    /// every tz database city, the system's abbreviations, and names people say instead
    private static let places: [String: Place] = {
        var out: [String: Place] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            guard let zone = TimeZone(identifier: identifier), let city = identifier.split(separator: "/").last else { continue }
            let name = city.replacingOccurrences(of: "_", with: " ")
            out[name.lowercased()] = Place(zone: zone, label: name)
        }
        for (name, identifier) in aliases {
            guard let zone = TimeZone(identifier: identifier) else { continue }
            out[name] = Place(zone: zone, label: name.count <= 3 ? name.uppercased() : name.capitalized)
        }
        for (abbreviation, identifier) in TimeZone.abbreviationDictionary {
            guard let zone = TimeZone(identifier: identifier) else { continue }
            out[abbreviation.lowercased()] = Place(zone: zone, label: abbreviation)
        }
        return out
    }()

    private static let aliases: [String: String] = [
        "utc": "UTC", "gmt": "GMT", "zulu": "UTC", "uk": "Europe/London", "england": "Europe/London",
        "britain": "Europe/London", "scotland": "Europe/London", "edinburgh": "Europe/London",
        "manchester": "Europe/London", "ireland": "Europe/Dublin", "france": "Europe/Paris", "germany": "Europe/Berlin",
        "munich": "Europe/Berlin", "frankfurt": "Europe/Berlin", "spain": "Europe/Madrid", "barcelona": "Europe/Madrid",
        "italy": "Europe/Rome", "milan": "Europe/Rome", "netherlands": "Europe/Amsterdam", "geneva": "Europe/Zurich",
        "switzerland": "Europe/Zurich", "sweden": "Europe/Stockholm", "norway": "Europe/Oslo", "poland": "Europe/Warsaw",
        "greece": "Europe/Athens", "turkey": "Europe/Istanbul", "ukraine": "Europe/Kyiv", "kiev": "Europe/Kyiv",
        "nyc": "America/New_York", "new york city": "America/New_York", "boston": "America/New_York",
        "washington": "America/New_York", "dc": "America/New_York", "miami": "America/New_York",
        "atlanta": "America/New_York", "philadelphia": "America/New_York", "montreal": "America/Toronto",
        "ottawa": "America/Toronto", "dallas": "America/Chicago", "houston": "America/Chicago",
        "austin": "America/Chicago", "la": "America/Los_Angeles", "sf": "America/Los_Angeles",
        "san francisco": "America/Los_Angeles", "california": "America/Los_Angeles", "seattle": "America/Los_Angeles",
        "san diego": "America/Los_Angeles", "las vegas": "America/Los_Angeles", "portland": "America/Los_Angeles",
        "salt lake city": "America/Denver", "hawaii": "Pacific/Honolulu", "alaska": "America/Anchorage",
        "mexico": "America/Mexico_City", "brazil": "America/Sao_Paulo", "rio": "America/Sao_Paulo",
        "rio de janeiro": "America/Sao_Paulo", "argentina": "America/Argentina/Buenos_Aires",
        "india": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata",
        "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "china": "Asia/Shanghai", "beijing": "Asia/Shanghai",
        "shenzhen": "Asia/Shanghai", "japan": "Asia/Tokyo", "osaka": "Asia/Tokyo", "korea": "Asia/Seoul",
        "south korea": "Asia/Seoul", "abu dhabi": "Asia/Dubai", "uae": "Asia/Dubai", "israel": "Asia/Jerusalem",
        "tel aviv": "Asia/Jerusalem", "hanoi": "Asia/Ho_Chi_Minh", "vietnam": "Asia/Ho_Chi_Minh",
        "thailand": "Asia/Bangkok", "indonesia": "Asia/Jakarta", "philippines": "Asia/Manila",
        "pakistan": "Asia/Karachi", "islamabad": "Asia/Karachi", "egypt": "Africa/Cairo", "cape town": "Africa/Johannesburg",
        "south africa": "Africa/Johannesburg", "nigeria": "Africa/Lagos", "kenya": "Africa/Nairobi",
        "new zealand": "Pacific/Auckland", "wellington": "Pacific/Auckland", "canberra": "Australia/Sydney",
    ]
}

/// `days until 25 dec`, `days between a and b`, `what day is 4 july 2030`, `3 weeks from now`, `today + 90 days`
nonisolated enum DateAnswer {
    static func answer(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        var calendar = Calendar.current
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        func parsed(_ phrase: String, future: Bool? = nil) -> Date? { date(phrase, today: today, calendar: calendar, future: future) }
        func long(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(locale: Answer.locale, timeZone: zone).weekday(.wide).day().month(.wide).year())
        }
        /// a day on its own: its long form, how far off it is, and its ISO form
        func day(_ date: Date) -> Answer {
            let days = calendar.dateComponents([.day], from: today, to: date).day ?? 0
            let away = days == 0 ? "today" : "\(Answer.number(Double(abs(days)))) day\(abs(days) == 1 ? "" : "s") \(days > 0 ? "from now" : "ago")"
            var answer = Answer(id: "dates", title: long(date), caption: away, art: .symbol("calendar"), action: .copy(long(date)))
            answer.parts = [Answer.Part(value: away), Answer.Part(value: date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day()))]
            return answer
        }
        // `1/11/23`: one kind of separator, and a dot only where dates are written with one
        let marks = Set(text.filter { !$0.isNumber })
        if marks.count == 1, let mark = marks.first, mark != "." || order.contains("."),
            let typed = numeric(text, today: today, calendar: calendar), typed.hasYear
        {
            var answer = day(typed.0)
            answer.leads = mark != "."
            return answer
        }
        func spelled(_ amounts: [(Int?, String)]) -> String {
            amounts.compactMap { amount, unit in
                amount.flatMap { $0 == 0 ? nil : "\(Answer.number(Double($0))) \(unit)\($0 == 1 ? "" : "s")" }
            }.joined(separator: " ")
        }
        // `when is easter`, `date of thanksgiving 2030`, `next friday`, `is 2028 a leap year`
        let words = text.split(separator: " ").map(String.init)
        if words.count >= 5, text.hasSuffix(" a leap year"), let year = Int(words[1]), (1583...9999).contains(year) {
            let title = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? "Yes" : "No"
            return Answer(id: "dates", title: title, caption: "\(year)", art: .symbol("calendar"), action: .copy(title), leads: true)
        }
        let opener = whens.first(where: text.hasPrefix)
        let subject = String(text.dropFirst(opener?.count ?? 0)).trimmingCharacters(in: CharacterSet(charactersIn: " ?"))
        if opener != nil || words.count > 1 && (Recurring.sides[words[0]] != nil || Int(words[0]) != nil || Int(words[words.count - 1]) != nil || text.hasSuffix(" year") && Recurring.sides[words[words.count - 2]] != nil),
            let found = Recurring.date(subject, today: today, calendar: calendar, future: opener.map { !$0.contains("was") && !$0.contains("did") })
        {
            var answer = day(found.date)
            if subject.hasSuffix("leap year") {
                let title = "\(calendar.component(.year, from: found.date))"
                let away = answer.parts.prefix(1)
                answer = Answer(id: "dates", title: title, caption: answer.caption, art: .symbol("calendar"), action: .copy(title))
                answer.parts = Array(away)
            }
            if let note = found.note { answer.parts.append(Answer.Part(value: note)) }
            answer.leads = opener != nil
            return answer
        }
        // `week number`, `what week is 4 july`, `day of the year`, `days left this year`
        let isAsked = ["what", "which", "how"].contains(words[0])
        var week = weeks.contains(text) ? today : nil
        for prefix in weekOf where week == nil && text.hasPrefix(prefix) { week = parsed(String(text.dropFirst(prefix.count))) }
        if let week {
            var iso = Calendar(identifier: .iso8601)
            iso.timeZone = zone
            guard let span = iso.dateInterval(of: .weekOfYear, for: week), let count = iso.range(of: .weekOfYear, in: .yearForWeekOfYear, for: week)?.count
            else { return nil }
            let title = "Week \(iso.component(.weekOfYear, from: week))"
            let range = (span.start..<span.end.addingTimeInterval(-1)).formatted(Date.IntervalFormatStyle(date: .long, locale: Answer.locale, timeZone: zone))
            var answer = Answer(id: "dates", title: title, caption: range, art: .symbol("calendar"), action: .copy(title), leads: isAsked)
            answer.parts = [Answer.Part(value: range), Answer.Part(value: "of \(count)")]
            return answer
        }
        if phases.contains(text), let turn = Recurring.lunation(at: now) {
            let names = [(0.03, "New moon"), (0.22, "Waxing crescent"), (0.28, "First quarter"), (0.47, "Waxing gibbous"), (0.53, "Full moon"),
                (0.72, "Waning gibbous"), (0.78, "Last quarter"), (0.97, "Waning crescent"), (1, "New moon")]
            let title = names.first { turn < $0.0 }?.1 ?? "New moon"
            let lit = "\(Int(((1 - cos(2 * .pi * turn)) / 2 * 100).rounded()))% lit"
            var answer = Answer(id: "dates", title: title, caption: lit, art: .symbol("moon"), action: .copy(title), leads: isAsked)
            answer.parts = [Answer.Part(value: lit)]
            if let full = Recurring.date("next full moon", today: today, calendar: calendar, future: true) {
                answer.parts.append(Answer.Part(label: "Full moon", value: full.date.formatted(Date.FormatStyle(locale: Answer.locale, timeZone: zone).weekday(.wide).day().month(.wide))))
            }
            return answer
        }
        if yearDays.contains(text) || lefts.contains(text), let length = calendar.range(of: .day, in: .year, for: today)?.count,
            let passed = calendar.ordinality(of: .day, in: .year, for: today)
        {
            let (day, left) = ("Day \(passed)", "\(length - passed) day\(length - passed == 1 ? "" : "s") left")
            let (title, rest) = lefts.contains(text) ? (String(left.dropLast(5)), "\(day) of \(length)") : (day, left)
            var answer = Answer(id: "dates", title: title, caption: rest, art: .symbol("calendar"), action: .copy(title), leads: isAsked)
            answer.parts = [Answer.Part(value: rest)]
            return answer
        }
        // `age born 4/12/1990`, `how old is someone born in 1987`
        if let born = words.firstIndex(of: "born"), born > 0, born < words.count - 1, words[..<born].allSatisfy(ages.contains) {
            let given = words[(born + 1)...].drop { $0 == "in" || $0 == "on" }.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "?"))
            let thisYear = calendar.component(.year, from: today)
            var answer: Answer?
            if given.count == 4, let year = Int(given), (1000..<thisYear).contains(year) {
                let title = "\(thisYear - year - 1) or \(thisYear - year)"
                let turns = "Turns \(thisYear - year) in \(thisYear)"
                answer = Answer(id: "dates", title: title, caption: turns, art: .symbol("calendar"), action: .copy(title))
                answer?.parts = [Answer.Part(value: turns)]
            } else if let birth = parsed(given), birth <= today, let next = calendar.nextDate(
                after: today.addingTimeInterval(-1), matching: calendar.dateComponents([.month, .day], from: birth), matchingPolicy: .nextTime)
            {
                let lived = calendar.dateComponents([.year, .month, .day], from: birth, to: today)
                let title = "\(lived.year ?? 0) year\(lived.year == 1 ? "" : "s") old"
                let wait = calendar.dateComponents([.day], from: today, to: next).day ?? 0
                let rest = [spelled([(lived.year, "year"), (lived.month, "month"), (lived.day, "day")]), wait == 0 ? "Birthday today" : "Birthday in \(spelled([(wait, "day")]))"]
                answer = Answer(id: "dates", title: title, caption: rest.joined(separator: " · "), art: .symbol("calendar"), action: .copy(title))
                answer?.parts = rest.map { Answer.Part(value: $0) }
            }
            answer?.leads = true
            return answer
        }
        guard ["day", "week", "month", "year", "hour", "minute", "second", "sleep", "night", "time ", "long ", " ago "].contains(where: text.contains)
        else { return nil }
        /// the day or the minute a phrase names: `6:37`, `6am`, `4/12/26 6:37pm`, `the last easter`.
        /// a time alone is today's, or the nearest one on the side `future` asks about
        func moment(_ phrase: String, future: Bool) -> (at: Date, isTimed: Bool, isAlone: Bool)? {
            let words = phrase.split(separator: " ")
            for taken in 1...2 where words.count >= taken {
                guard let clock = TimeAnswer.clockTime(Substring(words.suffix(taken).joined(separator: " "))), clock.rest.isEmpty else { continue }
                var before = words.dropLast(taken)
                if before.last == "at" { before.removeLast() }
                guard let start = before.isEmpty ? today : parsed(before.joined(separator: " "), future: future),
                    var moment = calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: start)
                else { continue }
                if before.isEmpty, future ? moment <= now : moment > now {
                    moment = calendar.date(byAdding: .day, value: future ? 1 : -1, to: moment) ?? moment
                }
                return (moment, true, before.isEmpty)
            }
            return parsed(phrase, future: future).map { ($0, false, false) }
        }
        /// the gap to a minute in hours and minutes, with days past two of them
        func clock(_ moment: Date) -> Answer {
            let (early, late) = moment <= now ? (moment, now) : (now, moment)
            let gap = calendar.dateComponents([.minute], from: early, to: late).minute ?? 0
            let days = gap >= 2880 ? gap / 1440 : 0
            let title = gap == 0 ? "0 minutes" : spelled([(days, "day"), ((gap - days * 1440) / 60, "hour"), (gap % 60, "minute")])
            let offset = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: moment)).day ?? 0
            let named = [-1: "Yesterday", 0: "Today", 1: "Tomorrow"][offset] ?? long(moment)
            let time = moment.formatted(Date.FormatStyle(locale: Answer.locale, timeZone: zone).hour().minute())
            let rest = ["\(named), \(time)"] + (days > 0 ? [spelled([(gap / 60, "hour")])] : []) + (gap >= 60 ? [spelled([(gap, "minute")])] : [])
            var answer = Answer(id: "dates", title: title, caption: rest.joined(separator: " · "), art: .symbol("clock"), action: .copy(title))
            answer.parts = rest.map { Answer.Part(value: $0) }
            answer.tick = (moment, 60)
            return answer
        }
        /// the gap in days, in weeks and in years and months, led by the form `asked` names
        func count(_ from: Date, _ to: Date, asked: String = "day") -> Answer {
            let (early, late) = from <= to ? (from, to) : (to, from)
            let days = calendar.dateComponents([.day], from: early, to: late).day ?? 0
            let whole = calendar.dateComponents([.year, .month, .day], from: early, to: late)
            let plain = "\(Answer.number(Double(days))) day\(days == 1 ? "" : "s")"
            let split = days >= 7 ? spelled([(days / 7, "week"), (days % 7, "day")]) : nil
            let span = (whole.year ?? 0) + (whole.month ?? 0) > 0 ? spelled([(whole.year, "year"), (whole.month, "month"), (whole.day, "day")]) : nil
            let months = (whole.year ?? 0) > 0 ? spelled([((whole.year ?? 0) * 12 + (whole.month ?? 0), "month"), (whole.day, "day")]) : span
            let first = (asked == "week" ? split : asked == "month" ? months : asked == "day" ? nil : span) ?? plain
            let rest = [long(to == today ? from : to)] + [plain, split, span].compactMap(\.self).filter { $0 != first }
            var answer = Answer(
                id: "dates", title: first, caption: rest.joined(separator: " · "), art: .symbol("calendar"), action: .copy(first))
            answer.parts = rest.map { Answer.Part(value: $0) }
            return answer
        }

        // <how many | how long | the number of …> <unit | time> <since | until | to | before | ago was> <when> [in <unit>]
        var asking = text.split(separator: " ")[...]
        if asking.last?.last == "?" { asking = asking.dropLast() + [asking.last!.dropLast()] }
        var suffix: String?
        if asking.count > 3, asking[asking.endIndex - 2] == "in", let unit = unit(asking[asking.endIndex - 1]) {
            suffix = unit
            asking = asking.dropLast(2)
        }
        for at in asking.indices.dropFirst() {
            var skip = 1
            guard var future = relations[asking[at]] else { continue }
            if asking[at] == "ago" {
                guard asking.indices.contains(at + 1), ["was", "is"].contains(asking[at + 1]) else { continue }
                (future, skip) = (false, 2)
            }
            let head = asking[..<at]
            guard head.allSatisfy({ frame.contains($0) || unit($0) != nil }) else { break }
            let named = head.lazy.compactMap(unit).first
            guard named != nil || head.contains("long") || head.contains("time"),
                let found = moment(asking[(at + skip)...].joined(separator: " "), future: future)
            else { continue }
            let asked = suffix ?? named
            var answer: Answer?
            if let size = ["second": 1, "minute": 60, "hour": 3600][asked ?? ""], let asked {
                let whole = clock(found.at)
                let total = Int(abs(found.at.timeIntervalSince(now))) / size
                let title = total == 0 ? "0 \(asked)s" : spelled([(total, asked)])
                let rest = whole.parts.prefix(1).map(\.value) + (whole.title == title ? [] : [whole.title])
                answer = Answer(id: "dates", title: title, caption: rest.joined(separator: " · "), art: .symbol("clock"), action: .copy(title))
                answer?.parts = rest.map { Answer.Part(value: $0) }
                answer?.tick = (found.at, Double(size))
            } else if found.isTimed, asked == nil {
                answer = clock(found.at)
            } else if !found.isAlone {
                // a time alone names no day to count to
                answer = count(today, calendar.startOfDay(for: found.at), asked: asked ?? "")
            }
            // `minutes to midnight`, `days to remember`: a unit and `to` alone is as often a title
            answer?.leads = asking[at] != "to" || head.count > 1
            return answer
        }
        if text.hasPrefix("days between "), let split = text.range(of: " and "),
            let from = parsed(String(text.dropFirst("days between ".count)[..<split.lowerBound])),
            let to = parsed(String(text[split.upperBound...]))
        {
            return count(from, to)
        }
        for prefix in weekdays where text.hasPrefix(prefix) {
            return parsed(String(text.dropFirst(prefix.count))).map {
                let title = $0.formatted(Date.FormatStyle(locale: Answer.locale, timeZone: zone).weekday(.wide))
                return Answer(id: "dates", title: title, caption: long($0), art: .symbol("calendar"), action: .copy(title), leads: true)
            }
        }

        // "<n> <unit> <from now | ago | after x | before x>", "in <n> <unit>", "<x> <+ | -> <n> <unit>"
        var base = today
        var span: (Int, Calendar.Component)?
        func amount(_ at: Int) -> (Int, Calendar.Component)? {
            guard words.indices.contains(at + 1), let value = Int(words[at]), value < 100_000,
                let unit = spans[words[at + 1].hasSuffix("s") ? String(words[at + 1].dropLast()) : words[at + 1]]
            else { return nil }
            return (value, unit)
        }
        if words.first == "in", words.count == 3 {
            span = amount(1)
        } else if let found = amount(0), words.count >= 3 {
            let rest = words[2...].joined(separator: " ")
            if rest == "ago" {
                span = (-found.0, found.1)
            } else if rest == "from now" || rest == "from today" {
                span = found
            } else if let tail = ["from ", "after "].first(where: rest.hasPrefix), let start = parsed(String(rest.dropFirst(tail.count))) {
                (base, span) = (start, found)
            } else if rest.hasPrefix("before "), let start = parsed(String(rest.dropFirst(7))) {
                (base, span) = (start, (-found.0, found.1))
            }
        } else if words.count >= 4, let found = amount(words.count - 2),
            let sign = ["+": 1, "plus": 1, "-": -1, "minus": -1][words[words.count - 3]],
            let start = parsed(words[..<(words.count - 3)].joined(separator: " "))
        {
            (base, span) = (start, (sign * found.0, found.1))
        }
        guard let span, let result = calendar.date(byAdding: span.1, value: span.0, to: base) else { return nil }
        return day(result)
    }

    /// whether the day asked about lies ahead
    private static let relations: [Substring: Bool] = [
        "since": false, "ago": false, "until": true, "till": true, "til": true, "to": true, "before": true,
    ]

    /// the words a count's question is made of, besides its unit
    private static let frame: Set<Substring> = [
        "how", "many", "much", "long", "time", "the", "number", "of", "what", "whats", "what's", "is", "it", "are", "there", "has", "have",
        "been", "passed", "left", "to", "go", "remaining", "exactly", "more", "will", "be", "was", "in", "total", "now",
    ]

    private static func unit(_ word: Substring) -> String? {
        let single = word.hasSuffix("s") ? word.dropLast() : word
        return ["second": "second", "sec": "second", "minute": "minute", "min": "minute", "hour": "hour", "hr": "hour", "day": "day",
            "sleep": "day", "night": "day", "week": "week", "month": "month", "year": "year"][single]
    }

    private static let weeks: Set<String> = [
        "week number", "what week is it", "what week number is it", "current week", "current week number", "week of the year",
        "what week of the year is it", "which week is it", "week number today", "what week are we in", "what is the week number",
    ]
    private static let weekOf = ["week number of ", "week number for ", "what week number is ", "what week is ", "which week is "]
    private static let yearDays: Set<String> = [
        "day of the year", "what day of the year is it", "which day of the year is it", "day number", "day of year", "what day number is it",
    ]
    private static let lefts: Set<String> = [
        "days left in the year", "days left this year", "days remaining this year", "how many days left in the year",
        "how many days left this year", "how many days are left in the year", "how many days are left this year", "days left in year",
    ]
    private static let phases: Set<String> = [
        "moon phase", "moon phase today", "moon phase tonight", "phase of the moon", "current moon phase", "what phase is the moon",
        "what is the moon phase", "what's the moon phase", "what is the phase of the moon", "what phase is the moon in", "what moon is it tonight",
        "what is the moon phase today", "what phase is the moon tonight", "moon tonight",
    ]
    private static let ages: Set<String> = [
        "how", "old", "am", "i", "is", "someone", "somebody", "anyone", "a", "person", "age", "if", "was", "were", "im", "i'm", "you", "are",
        "my", "of", "would", "be", "what", "whats", "what's", "the",
    ]

    private static let whens = [
        "when is ", "when's ", "whens ", "when was ", "when do ", "when does ", "when did ", "when are ", "when will it be ", "what date is ", "what date was ", "what is the date of ",
        "what's the date of ", "whats the date of ", "date of ",
    ]

    private static let weekdays = [
        "what day of the week is ", "what day of the week was ", "what day is ", "what day was ", "day of the week ", "weekday of ",
    ]

    private static let spans: [String: Calendar.Component] = ["day": .day, "week": .weekOfYear, "month": .month, "year": .year]

    /// `3/4/2027`, `3.4.27`, `3/4`, `2027-04-03`: day or month first as the locale writes it
    private static func numeric(_ text: String, today: Date, calendar: Calendar) -> (Date, hasYear: Bool)? {
        let parts = text.split(omittingEmptySubsequences: false) { "/.-".contains($0) }
        let numbers = parts.compactMap { Int($0) }
        guard (2...3).contains(parts.count), numbers.count == parts.count, parts.allSatisfy({ $0.count <= 4 }),
            parts.count == 2 || parts[1].count <= 2 && (parts[0].count == 4 ? parts[2].count <= 2 : parts[0].count <= 2 && [2, 4].contains(parts[2].count))
        else { return nil }
        let monthFirst = (order.firstIndex(of: "M") ?? order.endIndex) < (order.firstIndex(of: "d") ?? order.endIndex)
        var (year, first, second) = (calendar.component(.year, from: today), numbers[0], numbers[1])
        if parts.count == 3 {
            if parts[0].count == 4 {
                (year, first, second) = (numbers[0], numbers[1], numbers[2])
            } else {
                // a two-digit year is at most ten years ahead: `85` is 1985, `30` is 2030
                let nearest = year / 100 * 100 + numbers[2]
                year = numbers[2] >= 100 ? numbers[2] : nearest > year + 10 ? nearest - 100 : nearest
            }
        }
        let (month, day) = monthFirst || parts[0].count == 4 ? (first, second) : (second, first)
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: wanted), calendar.dateComponents([.year, .month, .day], from: date) == wanted
        else { return nil }
        return (date, parts.count == 3)
    }

    /// the short date as System Settings writes it: `dd/MM/y`
    private static var order: String {
        let formatter = DateFormatter()
        formatter.locale = Answer.locale
        formatter.dateStyle = .short
        return formatter.dateFormat ?? "d/M/y"
    }

    nonisolated(unsafe) private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    /// the whole phrase as a day; `future` moves a yearless date that has passed to next year
    static func date(_ phrase: String, today: Date, calendar: Calendar, future: Bool?) -> Date? {
        let text = phrase.trimmingCharacters(in: CharacterSet(charactersIn: " ?"))
        var found: Date?
        var hasYear = false
        switch text {
        case "today", "now": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        default:
            if let named = Recurring.date(text, today: today, calendar: calendar, future: future) {
                return named.date
            } else if let typed = numeric(text, today: today, calendar: calendar) {
                (found, hasYear) = typed
            } else {
                let whole = NSRange(text.startIndex..., in: text)
                guard let match = detector?.firstMatch(in: text, range: whole), match.range == whole, let date = match.date
                else { return nil }
                found = calendar.startOfDay(for: date)
                hasYear = text.split { !$0.isNumber }.contains { $0.count == 4 }
            }
        }
        guard let found else { return nil }
        guard !hasYear, let future, future ? found < today : found > today else { return found }
        return calendar.date(byAdding: .year, value: future ? 1 : -1, to: found)
    }
}
