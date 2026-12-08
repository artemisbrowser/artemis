// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// days that come round: holidays fixed and moving, weekdays, months and leap years; `next`, `last` or a year picks one
nonisolated enum Recurring {
    private enum Rule {
        case fixed(Int, Int)
        /// the nth weekday (1 is Sunday) of a month, counted from its end below zero, then `plus` days on
        case nth(Int, Int, Int, plus: Int = 0)
        /// days after Easter Sunday
        case easter(Int)
        /// Easter by the Julian reckoning the Orthodox churches keep, as a Gregorian date
        case julianEaster(Int)
        case lunarNewYear
        /// a day only leap years have
        case leap(Int, Int)
        /// equinoxes and solstices, 0 for March's to 3 for December's
        case sun([Int])
        case moon(full: Bool)
        /// the clocks going forward (1), back (-1) or either (0)
        case clocks(Int)
        /// a month and day of another calendar, which starts its days at sunset
        case other(Calendar.Identifier, Int, Int)
    }

    static let sides = ["next": 1, "coming": 1, "upcoming": 1, "following": 1, "last": -1, "previous": -1, "past": -1, "this": 0]

    /// the day `phrase` names. With no `next`, `last` or year, `future` says which side of today to look on;
    /// nil takes this year's, and leaves a weekday or a month unanswered
    static func date(_ phrase: String, today: Date, calendar: Calendar, future: Bool?) -> (date: Date, note: String?)? {
        var words = phrase.filter { $0 != "'" && $0 != "’" && $0 != "." }.replacing("saint ", with: "st ").replacing("-", with: " ")
            .split(separator: " ")[...]
        if words.first == "the" { words = words.dropFirst() }
        var side = future.map { $0 ? 1 : -1 }
        var isPicked = false
        if let picked = words.first.flatMap({ sides[String($0)] }) {
            (side, isPicked) = (picked, picked != 0)
            words = words.dropFirst()
        }
        // `2027 shrove tuesday`, `easter 2028`, `easter in 2028`, `christmas next year`
        let thisYear = calendar.component(.year, from: today)
        var year: Int?
        if words.count > 2, words.last == "year", let turn = sides[String(words[words.endIndex - 2])], !isPicked {
            (year, side) = (thisYear + turn, nil)
            words = words.dropLast(2)
        } else if words.count > 1, let last = words.last, last.count == 4, let typed = Int(last) {
            year = typed
            words = words.dropLast()
            if words.count > 1, ["in", "of"].contains(words.last) { words = words.dropLast() }
        } else if words.count > 1, let first = words.first, first.count == 4, let typed = Int(first) {
            year = typed
            words = words.dropFirst()
        }
        let name = words.joined(separator: " ")
        if let weekday = weekdays.firstIndex(of: name) {
            guard year == nil, let side, side != 0 else { return nil }
            return calendar.nextDate(
                after: today, matching: DateComponents(weekday: weekday + 1), matchingPolicy: .nextTime,
                direction: side > 0 ? .forward : .backward
            ).map { (calendar.startOfDay(for: $0), nil) }
        }
        let rule: Rule
        if let month = months.firstIndex(of: name) {
            guard isPicked else { return nil }
            rule = .fixed(month + 1, 1)
        } else if let found = holidays[name] ?? (name.hasSuffix(" day") ? holidays[String(name.dropLast(4))] : nil) {
            let region = Answer.locale.region?.identifier ?? ""
            guard let ruled = found.first(where: { $0.regions.isEmpty || $0.regions.split(separator: " ").contains(Substring(region)) })?.rule
            else { return nil }
            rule = ruled
        } else {
            return nil
        }
        func on(_ year: Int) -> [Date] { dates(rule, year: year, calendar: calendar).map(calendar.startOfDay).sorted() }
        var found: Date?
        if let side, side != 0, year == nil {
            found = (0...8).lazy.flatMap { side > 0 ? on(thisYear + $0) : on(thisYear - $0).reversed() }.first {
                side > 0 ? (isPicked ? $0 > today : $0 >= today) : (isPicked ? $0 < today : $0 <= today)
            }
        } else {
            let all = on(year ?? thisYear)
            found = all.count == 1 ? all[0] : nil
        }
        var note: String?
        if case .other(let other, _, _) = rule {
            note = other == .hebrew ? "Begins the evening before" : "Begins the evening before, give or take a day by the moon"
        }
        return found.map { ($0, note) }
    }

    private static func dates(_ rule: Rule, year: Int, calendar: Calendar) -> [Date] {
        func within(_ dates: [Date]) -> [Date] { dates.filter { calendar.component(.year, from: $0) == year } }
        switch rule {
        case .sun(let which):
            return which.map { sun($0, year: year) }
        case .moon(let full):
            return within(moons(full: full, year: year))
        case .clocks(let way):
            guard var at = calendar.date(from: DateComponents(year: year)) else { return [] }
            var out: [Date] = []
            while let next = calendar.timeZone.nextDaylightSavingTimeTransition(after: at), calendar.component(.year, from: next) == year {
                let forward = calendar.timeZone.daylightSavingTimeOffset(for: next.addingTimeInterval(1)) > 0
                if way == 0 || (way > 0) == forward { out.append(next) }
                at = next
            }
            return out
        case .other(let identifier, let month, let day):
            var other = Calendar(identifier: identifier)
            other.timeZone = calendar.timeZone
            guard let start = calendar.date(from: DateComponents(year: year)) else { return [] }
            let base = other.component(.year, from: start)
            return within((base - 1...base + 1).compactMap { other.date(from: DateComponents(year: $0, month: month, day: day)) })
        default:
            return date(rule, year: year, calendar: calendar).map { [$0] } ?? []
        }
    }

    private static func julian(_ day: Double) -> Date { Date(timeIntervalSince1970: (day - 2_440_587.5) * 86400 - 70) }

    /// Meeus, Astronomical Algorithms ch. 27: within a minute for the years 1000 to 3000
    private static func sun(_ which: Int, year: Int) -> Date {
        let y = Double(year - 2000) / 1000
        let c: [Double] = [
            [2_451_623.80984, 365_242.37404, 0.05169, -0.00411, -0.00057], [2_451_716.56767, 365_241.62603, 0.00325, 0.00888, -0.00030],
            [2_451_810.21715, 365_242.01767, -0.11575, 0.00337, 0.00078], [2_451_900.05952, 365_242.74049, -0.06223, -0.00823, 0.00032],
        ][which]
        let mean = c[0] + y * (c[1] + y * (c[2] + y * (c[3] + y * c[4])))
        let t = (mean - 2_451_545) / 36525
        let w = (35999.373 * t - 2.47) * .pi / 180
        let terms: [(Double, Double, Double)] = [
            (485, 324.96, 1934.136), (203, 337.23, 32964.467), (199, 342.08, 20.186), (182, 27.85, 445267.112), (156, 73.14, 45036.886),
            (136, 171.52, 22518.443), (77, 222.54, 65928.934), (74, 296.72, 3034.906), (70, 243.58, 9037.513), (58, 119.81, 33718.147),
            (52, 297.17, 150.678), (50, 21.02, 2281.226), (45, 247.54, 29929.562), (44, 325.15, 31555.956), (29, 60.93, 4443.417),
            (18, 155.12, 67555.328), (17, 288.79, 4562.452), (16, 198.04, 62894.029), (14, 199.76, 31436.921), (12, 95.39, 14577.848),
            (12, 287.11, 31931.756), (12, 320.81, 34777.259), (9, 227.73, 1222.114), (8, 15.45, 16859.074),
        ]
        let sum = terms.reduce(0.0) { $0 + $1.0 * cos(($1.1 + $1.2 * t) * .pi / 180) }
        return julian(mean + 0.00001 * sum / (1 + 0.0334 * cos(w) + 0.0007 * cos(2 * w)))
    }

    /// Meeus ch. 49 without its smallest terms: within a few minutes
    /// how far through its cycle the moon is at `date`, from 0 at new through 0.5 at full
    static func lunation(at date: Date) -> Double? {
        let year = Calendar(identifier: .gregorian).component(.year, from: date)
        let news = (moons(full: false, year: year - 1) + moons(full: false, year: year)).sorted()
        guard let next = news.firstIndex(where: { $0 > date }), next > 0 else { return nil }
        return date.timeIntervalSince(news[next - 1]) / news[next].timeIntervalSince(news[next - 1])
    }

    private static func moons(full: Bool, year: Int) -> [Date] {
        let first = (Double(year - 2000) * 12.3685).rounded(.down) - 1
        return (0..<15).map { index in
            let k = first + Double(index) + (full ? 0.5 : 0)
            let t = k / 1236.85
            let e = 1 - 0.002516 * t
            let m = (2.5534 + 29.10535670 * k) * .pi / 180
            let a = (201.5643 + 385.81693528 * k + 0.0107582 * t * t) * .pi / 180
            let f = (160.7108 + 390.67050284 * k - 0.0016118 * t * t) * .pi / 180
            let node = (124.7746 - 1.56375588 * k) * .pi / 180
            let c: [Double] = full ? [-0.40614, 0.17302, 0.01614, 0.01043, 0.00734, -0.00515, 0.00209] : [-0.40720, 0.17241, 0.01608, 0.01039, 0.00739, -0.00514, 0.00208]
            let terms: [Double] = [
                c[0] * sin(a), c[1] * e * sin(m), c[2] * sin(2 * a), c[3] * sin(2 * f), c[4] * e * sin(a - m), c[5] * e * sin(a + m),
                c[6] * e * e * sin(2 * m), -0.00111 * sin(a - 2 * f), -0.00057 * sin(a + 2 * f), 0.00056 * e * sin(2 * a + m),
                -0.00042 * sin(3 * a), 0.00042 * e * sin(m + 2 * f), 0.00038 * e * sin(m - 2 * f), -0.00024 * e * sin(2 * a - m),
                -0.00017 * sin(node),
            ]
            return julian(2_451_550.09766 + 29.530588861 * k + 0.00015437 * t * t + terms.reduce(0, +))
        }
    }

    private static func date(_ rule: Rule, year: Int, calendar: Calendar) -> Date? {
        func day(_ month: Int, _ day: Int, plus: Int = 0) -> Date? {
            calendar.date(from: DateComponents(year: year, month: month, day: day)).flatMap { calendar.date(byAdding: .day, value: plus, to: $0) }
        }
        switch rule {
        case .fixed(let month, let date):
            return day(month, date)
        case .leap(let month, let date):
            return day(1, 1).flatMap { calendar.range(of: .day, in: .year, for: $0) }?.count == 366 ? day(month, date) : nil
        case .easter(let plus):
            let (a, b, c) = (year % 19, year / 100, year % 100)
            let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
            let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
            let m = (a + 11 * h + 22 * l) / 451
            return day((h + l - 7 * m + 114) / 31, (h + l - 7 * m + 114) % 31 + 1, plus: plus)
        case .julianEaster(let plus):
            let d = (19 * (year % 19) + 15) % 30
            let e = (2 * (year % 4) + 4 * (year % 7) - d + 34) % 7
            return day((d + e + 114) / 31, (d + e + 114) % 31 + 1, plus: plus + year / 100 - year / 400 - 2)
        case .nth(let nth, let weekday, let month, let plus):
            guard let first = day(month, 1), let days = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
            let earliest = 1 + (weekday - calendar.component(.weekday, from: first) + 7) % 7
            let date = earliest + 7 * ((nth > 0 ? nth : (days - earliest) / 7 + 2 + nth) - 1)
            return (1...days).contains(date) ? day(month, date, plus: plus) : nil
        case .lunarNewYear:
            var chinese = Calendar(identifier: .chinese)
            chinese.timeZone = calendar.timeZone
            return day(1, 20).flatMap { chinese.nextDate(after: $0, matching: DateComponents(month: 1, day: 1), matchingPolicy: .nextTime) }
        default:
            return nil
        }
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// names without apostrophes; a name also answers with ` day` after it. Regions are ISO codes, none meaning everywhere,
    /// and the first line that fits the Mac's region wins; a nil rule keeps a region silent
    private static let holidays: [String: [(regions: String, rule: Rule?)]] = {
        let everywhere: [(String, Rule)] = [
            ("christmas|xmas", .fixed(12, 25)), ("christmas eve|xmas eve", .fixed(12, 24)), ("boxing day|st stephens", .fixed(12, 26)),
            ("new year|new years", .fixed(1, 1)), ("new years eve|nye|hogmanay", .fixed(12, 31)),
            ("valentines|st valentines", .fixed(2, 14)), ("halloween|halloween night|all hallows eve", .fixed(10, 31)),
            ("midsummer|midsummers|st johns", .fixed(6, 24)), ("michaelmas", .fixed(9, 29)), ("lady day", .fixed(3, 25)),
            ("st patricks|st paddys|paddys day", .fixed(3, 17)), ("st georges", .fixed(4, 23)), ("st andrews", .fixed(11, 30)),
            ("st davids", .fixed(3, 1)), ("burns night", .fixed(1, 25)), ("st nicholas", .fixed(12, 6)),
            ("epiphany|three kings day|twelfth night", .fixed(1, 6)), ("candlemas|groundhog day", .fixed(2, 2)),
            ("all saints|all hallows", .fixed(11, 1)), ("all souls|day of the dead|dia de los muertos", .fixed(11, 2)),
            ("april fools|april fool", .fixed(4, 1)), ("earth day", .fixed(4, 22)), ("may day|international workers day|workers day", .fixed(5, 1)),
            ("international womens day|womens day", .fixed(3, 8)), ("international mens day", .fixed(11, 19)),
            ("pi day", .fixed(3, 14)), ("star wars day|may the fourth|may the 4th", .fixed(5, 4)), ("cinco de mayo", .fixed(5, 5)),
            ("bonfire night|guy fawkes|guy fawkes night|fireworks night", .fixed(11, 5)),
            ("remembrance day|armistice day|veterans day|singles day|poppy day", .fixed(11, 11)), ("remembrance sunday", .nth(2, 1, 11)),
            ("bastille day", .fixed(7, 14)), ("canada day", .fixed(7, 1)), ("australia day", .fixed(1, 26)),
            ("anzac day", .fixed(4, 25)), ("waitangi day", .fixed(2, 6)), ("german unity day|tag der deutschen einheit", .fixed(10, 3)),
            ("juneteenth", .fixed(6, 19)), ("4th of july|fourth of july|july 4th|july fourth", .fixed(7, 4)),
            ("kwanzaa", .fixed(12, 26)), ("festivus", .fixed(12, 23)), ("leap day", .leap(2, 29)), ("leap year", .leap(1, 1)),
            ("easter|easter sunday|easter day", .easter(0)), ("good friday", .easter(-2)), ("easter monday", .easter(1)),
            ("easter saturday|holy saturday", .easter(-1)), ("maundy thursday|holy thursday", .easter(-3)),
            ("orthodox easter|greek easter|orthodox easter sunday|pascha|russian easter", .julianEaster(0)),
            ("orthodox good friday|greek good friday", .julianEaster(-2)), ("orthodox christmas", .fixed(1, 7)),
            ("palm sunday", .easter(-7)), ("ash wednesday|lent|start of lent|first day of lent", .easter(-46)),
            ("shrove tuesday|pancake day|pancake tuesday|mardi gras|fat tuesday|shrovetide|carnival tuesday", .easter(-47)),
            ("shrove monday|rose monday|rosenmontag|collop monday", .easter(-48)), ("trinity sunday", .easter(56)),
            ("ascension day|ascension", .easter(39)), ("pentecost|whitsun|whit sunday|whitsunday|pentecost sunday", .easter(49)), ("whit monday", .easter(50)),
            ("mothering sunday", .easter(-21)), ("corpus christi", .easter(60)),
            ("chinese new year|lunar new year|spring festival", .lunarNewYear),
            ("black friday", .nth(4, 5, 11, plus: 1)), ("cyber monday", .nth(4, 5, 11, plus: 4)),
            ("mlk day|martin luther king day|martin luther king jr day", .nth(3, 2, 1)),
            ("presidents day|washingtons birthday", .nth(3, 2, 2)), ("memorial day", .nth(-1, 2, 5)),
            ("columbus day|indigenous peoples day", .nth(2, 2, 10)), ("election day", .nth(1, 2, 11, plus: 1)),
            ("end of the year|end of year|years end", .fixed(12, 31)),
            ("march equinox", .sun([0])), ("june solstice", .sun([1])), ("september equinox", .sun([2])), ("december solstice", .sun([3])),
            ("equinox", .sun([0, 2])), ("solstice", .sun([1, 3])), ("full moon", .moon(full: true)), ("new moon", .moon(full: false)),
            ("clocks change|clock change|daylight saving change|time change", .clocks(0)),
            ("clocks go forward|clocks spring forward|clocks go forwards|daylight saving starts|daylight saving start|daylight saving time starts|daylight saving time start|daylight savings starts|daylight savings start|daylight saving begins|daylight saving begin|daylight saving time begins|daylight saving time begin|dst starts|dst start|dst begins|dst begin|summer time starts|summer time start|bst starts|bst start", .clocks(1)),
            ("clocks go back|clocks fall back|clocks go backwards|daylight saving ends|daylight saving end|daylight saving time ends|daylight saving time end|daylight savings ends|daylight savings end|dst ends|dst end|summer time ends|summer time end|bst ends|bst end", .clocks(-1)),
            ("rosh hashanah|rosh hashana|jewish new year", .other(.hebrew, 1, 1)), ("yom kippur", .other(.hebrew, 1, 10)),
            ("sukkot|sukkoth", .other(.hebrew, 1, 15)), ("hanukkah|chanukah|hanukah|chanukkah", .other(.hebrew, 3, 25)),
            ("purim", .other(.hebrew, 7, 14)), ("passover|pesach", .other(.hebrew, 8, 15)), ("shavuot", .other(.hebrew, 10, 6)),
            ("ramadan|ramadhan", .other(.islamicUmmAlQura, 9, 1)), ("eid|eid al fitr|eid ul fitr|eid alfitr", .other(.islamicUmmAlQura, 10, 1)),
            ("eid al adha|eid ul adha|eid aladha", .other(.islamicUmmAlQura, 12, 10)),
            ("islamic new year|hijri new year|muharram", .other(.islamicUmmAlQura, 1, 1)), ("ashura", .other(.islamicUmmAlQura, 1, 10)),
        ]
        let south = "AU NZ ZA AR CL BR UY PY BO PE"
        let regional: [(String, [(String, Rule?)])] = [
            ("spring|first day of spring|start of spring|spring equinox|vernal equinox", [(south, .sun([2])), ("", .sun([0]))]),
            ("summer|first day of summer|start of summer|summer solstice|longest day", [(south, .sun([3])), ("", .sun([1]))]),
            ("autumn|fall|first day of autumn|first day of fall|start of autumn|autumn equinox|autumnal equinox|fall equinox", [(south, .sun([0])), ("", .sun([2]))]),
            ("winter|first day of winter|start of winter|winter solstice|shortest day", [(south, .sun([1])), ("", .sun([3]))]),
            ("thanksgiving|turkey day", [("CA", .nth(2, 2, 10)), ("", .nth(4, 5, 11))]),
            ("mothers day", [("GB IE", .easter(-21)), ("US CA AU NZ DE IT JP NL BE CH AT DK FI IN BR ZA CN", .nth(2, 1, 5))]),
            ("fathers day", [
                ("AU NZ", .nth(1, 1, 9)), ("DE", .easter(39)), ("IT ES PT", .fixed(3, 19)),
                ("US CA GB IE FR NL JP IN ZA CN MX", .nth(3, 1, 6)),
            ]),
            ("labor day|labour day", [("US CA", .nth(1, 2, 9)), ("AU NZ", nil), ("", .fixed(5, 1))]),
            ("independence day", [
                ("IN", .fixed(8, 15)), ("PK", .fixed(8, 14)), ("MX", .fixed(9, 16)), ("BR", .fixed(9, 7)), ("FI", .fixed(12, 6)),
                ("PL", .fixed(11, 11)), ("NG", .fixed(10, 1)), ("ID", .fixed(8, 17)), ("PH", .fixed(6, 12)), ("GR", .fixed(3, 25)),
                ("UA", .fixed(8, 24)), ("US GB IE CA AU NZ", .fixed(7, 4)),
            ]),
            ("tax day", [("US", .fixed(4, 15))]), ("end of the tax year|tax year end", [("GB", .fixed(4, 5))]),
            ("early may bank holiday|may bank holiday", [("GB IE", .nth(1, 2, 5))]), ("spring bank holiday", [("GB", .nth(-1, 2, 5))]),
            ("summer bank holiday|august bank holiday", [("IE", .nth(1, 2, 8)), ("GB", .nth(-1, 2, 8))]),
        ]
        var out: [String: [(regions: String, rule: Rule?)]] = [:]
        for (names, rule) in everywhere { for name in names.split(separator: "|") { out[String(name)] = [("", rule)] } }
        for (names, rules) in regional { for name in names.split(separator: "|") { out[String(name)] = rules.map { ($0.0, $0.1) } } }
        return out
    }()
}
