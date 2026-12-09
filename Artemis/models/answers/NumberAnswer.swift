// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// percentages and ratios asked in words, bit operations, and Unix timestamps
nonisolated enum NumberAnswer {
    nonisolated(unsafe) private static let numeral = /\d+(?:\.\d+)?/

    private enum Phrase { case change, share, shareOf, tip, off, ratio }

    /// what's left of a phrase once each number is `#`, `percent` is `%` and `x` between numbers is `:`
    private static let shapes: [String: Phrase] = [
        "% change from # to #": .change, "% change # to #": .change, "# to # % change": .change,
        "# is what % of #": .share, "what % of # is #": .shareOf, "# as a % of #": .share, "# out of # as a %": .share,
        "what % is # of #": .share, "what % is # out of #": .share,
        "#% tip on #": .tip, "tip #% on #": .tip, "#% off #": .off,
        "ratio #:#": .ratio, "ratio # to #": .ratio, "ratio of # to #": .ratio, "#:# ratio": .ratio, "# to # ratio": .ratio,
    ]

    /// `percent change from 50 to 75`, `50 is what percent of 200`, `20% tip on 45`, `20% off 80`, `1920x1080 ratio`
    static func phrased(_ text: String) -> Answer? {
        guard ["%", "percent", "ratio"].contains(where: text.contains) else { return nil }
        var numbers: [Double] = []
        var shape = text.replacing(numeral) { match -> String in
            numbers.append(Double(match.output) ?? 0)
            return "#"
        }
        for (word, short) in [
            ("percentage", "%"), ("percent", "%"), ("increase", "change"), ("decrease", "change"), ("difference", "change"),
            ("aspect ratio", "ratio"), ("# x #", "#:#"), ("#x#", "#:#"), ("#×#", "#:#"),
        ] {
            shape = shape.replacingOccurrences(of: word, with: short)
        }
        guard let phrase = shapes[shape], numbers.count == 2 else { return nil }
        let (a, b) = (numbers[0], numbers[1])
        func row(_ title: String, _ caption: String, _ symbol: String = "percent") -> Answer {
            Answer(id: "maths", title: title, caption: caption, art: .symbol(symbol), action: .copy(title))
        }
        func figure(_ value: Double) -> String { Answer.number(value, digits: 2) }
        switch phrase {
        case .change:
            guard a != 0 else { return nil }
            let change = (b - a) / a * 100
            var answer = row((change > 0 ? "+" : "") + figure(change) + "%", "\(figure(a)) → \(figure(b))")
            answer.leads = true
            return answer
        case .share, .shareOf:
            let (part, whole) = phrase == .share ? (a, b) : (b, a)
            guard whole != 0 else { return nil }
            var answer = row(figure(part / whole * 100) + "%", "\(figure(part)) of \(figure(whole))")
            answer.leads = true
            return answer
        case .tip: return row(figure(b * a / 100), "Total \(figure(b + b * a / 100))")
        case .off:
            var answer = row(figure(b - b * a / 100), "Saves \(figure(b * a / 100))")
            answer.parts = [Answer.Part(label: "Saves", value: figure(b * a / 100))]
            return answer
        case .ratio:
            guard let wide = Int(exactly: a), let high = Int(exactly: b), let ratio = ratio(wide, high) else { return nil }
            return row(ratio, Answer.number(a / b, digits: 4) + ":1", "aspectratio")
        }
    }

    private static let toWords = [" in words", " as words", " in english", " spelled out", " written out", " in letters"]
    private static let toDigits = [" in numbers", " in digits", " in figures", " as a number", " as digits", " in numerals", " in arabic", " in decimal"]
    private static let toRoman = [" in roman numerals", " to roman numerals", " as roman numerals", " as a roman numeral", " in roman"]
    private static let romans: [(Int, String)] = [
        (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"),
        (4, "iv"), (1, "i"),
    ]

    private static func roman(_ value: Int) -> String {
        var (left, out) = (value, "")
        for (size, letters) in romans { while left >= size { (left, out) = (left - size, out + letters) } }
        return out
    }

    /// `1234 in words`, `twenty three in numbers`, `2027 in roman numerals`, `mmxxvii`
    static func written(_ text: String) -> Answer? {
        func row(_ title: String, _ caption: String, leads: Bool = true) -> Answer {
            Answer(id: "maths", title: title, caption: caption, art: .symbol("textformat.123"), action: .copy(title), leads: leads)
        }
        func whole(_ typed: String) -> Int? { Int(typed.replacingOccurrences(of: ",", with: "")) }
        let speller = NumberFormatter()
        speller.numberStyle = .spellOut
        speller.locale = Locale(identifier: "en")
        var typed = text
        for opener in ["spell out ", "spell ", "write out "] where text.hasPrefix(opener) { typed = String(text.dropFirst(opener.count)) + " in words" }
        for opener in ["roman numerals for ", "roman numeral for "] where text.hasPrefix(opener) { typed = String(text.dropFirst(opener.count)) + " in roman" }
        for tail in toWords where typed.hasSuffix(tail) {
            guard let value = whole(String(typed.dropLast(tail.count))), value.magnitude < 1_000_000_000_000_000 else { return nil }
            guard var said = speller.string(from: value as NSNumber)?.split(separator: " ").map(String.init) else { return nil }
            // outside the US the tens and units take `and`: one hundred and five, two thousand and one
            if !["US", "PH"].contains(Answer.locale.region?.identifier ?? "") {
                for at in said.indices.dropLast().reversed() where said[at] == "hundred" && !scales.contains(said[at + 1]) { said.insert("and", at: at + 1) }
                if let last = said.lastIndex(where: scales.contains), last < said.count - 1, !said[last...].contains("hundred") { said.insert("and", at: last + 1) }
            }
            return row(said.joined(separator: " "), Answer.number(Double(value)))
        }
        for tail in toRoman where typed.hasSuffix(tail) {
            guard let value = whole(String(typed.dropLast(tail.count))), (1...3999).contains(value) else { return nil }
            return row(roman(value).uppercased(), Answer.number(Double(value)))
        }
        var numeral = text
        var isAsked = false
        for tail in toDigits + [" roman numeral", " roman numerals"] where text.hasSuffix(tail) { (numeral, isAsked) = (String(text.dropLast(tail.count)), true) }
        for opener in ["roman numeral ", "roman numerals "] where text.hasPrefix(opener) { (numeral, isAsked) = (String(text.dropFirst(opener.count)), true) }
        // a short numeral alone is a word or an initialism: mix, div, cd
        if numeral.count >= (isAsked ? 1 : 4), numeral.allSatisfy({ "mdclxvi".contains($0) }) {
            var (value, last) = (0, 0)
            for letter in numeral.reversed() {
                let size = romans.first { $0.1 == String(letter) }?.0 ?? 0
                (value, last) = (size < last ? value - size : value + size, max(last, size))
            }
            return roman(value) == numeral ? row(Answer.number(Double(value)), numeral.uppercased(), leads: isAsked) : nil
        }
        guard isAsked else { return nil }
        let said = numeral.replacing("-", with: " ").split(separator: " ").filter { $0 != "and" }.map { $0 == "a" ? "one" : String($0) }
        var (total, group) = (0, 0)
        for word in said {
            if let unit = small.firstIndex(of: word) {
                group += unit
            } else if let ten = tens.firstIndex(of: word) {
                group += (ten + 2) * 10
            } else if word == "hundred" {
                guard group < 1_000_000_000_000_000 else { return nil }
                group *= 100
            } else if let scale = scales.firstIndex(of: word) {
                let (scaled, overflow) = group.multipliedReportingOverflow(by: Int(pow(1000, Double(scale + 1))))
                let (sum, over) = total.addingReportingOverflow(scaled)
                guard !overflow, !over else { return nil }
                (total, group) = (sum, 0)
            } else {
                return nil
            }
        }
        // the sum reads loosely (`one one`); spelling it back must give the words typed
        let (number, overflow) = total.addingReportingOverflow(group)
        guard !overflow, speller.string(from: number as NSNumber)?.replacing("-", with: " ") == said.joined(separator: " ") else { return nil }
        return row(Answer.number(Double(number)), numeral)
    }

    private static let small = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
        "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let scales = ["thousand", "million", "billion", "trillion"]

    private static let theories: [(openers: [String], kind: String)] = [
        (["prime factors of ", "prime factorisation of ", "prime factorization of ", "factorise ", "factorize ", "prime factors "], "primes"),
        (["factors of ", "divisors of ", "what are the factors of "], "factors"),
        (["gcd of ", "gcd ", "hcf of ", "hcf ", "gcf of ", "gcf ", "greatest common divisor of ", "highest common factor of ", "greatest common factor of "], "gcd"),
        (["lcm of ", "lcm ", "lowest common multiple of ", "least common multiple of "], "lcm"),
        (["average of ", "average ", "mean of ", "mean ", "what is the average of "], "mean"), (["median of ", "median "], "median"),
        (["sum of ", "sum ", "total of ", "add up "], "sum"),
    ]
    private static let largest = 1_000_000_000_000

    private static func primes(of value: Int) -> [(prime: Int, power: Int)] {
        var (left, out, at) = (value, [(prime: Int, power: Int)](), 2)
        while at * at <= left {
            var power = 0
            while left % at == 0 { (left, power) = (left / at, power + 1) }
            if power > 0 { out.append((at, power)) }
            at += at == 2 ? 1 : 2
        }
        return left > 1 ? out + [(left, 1)] : out
    }

    /// `is 97 prime`, `factors of 360`, `gcd of 12 and 18`, `17 choose 3`, `average of 3, 5 and 9`
    static func theory(_ text: String) -> Answer? {
        func row(_ title: String, _ caption: String = "") -> Answer {
            var answer = Answer(id: "maths", title: title, caption: caption, art: .symbol("function"), action: .copy(title), leads: true)
            if !caption.isEmpty { answer.parts = [Answer.Part(value: caption)] }
            return answer
        }
        func written(_ value: Int) -> String {
            let powers = primes(of: value).map { $0.power == 1 ? "\($0.prime)" : "\($0.prime)^\($0.power)" }
            return powers.joined(separator: " × ")
        }
        let words = text.trimmingCharacters(in: CharacterSet(charactersIn: "?")).split(separator: " ")
        if words.count >= 3, words[0] == "is", let value = Int(words[1]), (2...largest).contains(value),
            [["prime"], ["a", "prime"], ["a", "prime", "number"], ["prime", "number"]].contains(words[2...].map(String.init))
        {
            let found = primes(of: value)
            return found.count == 1 && found[0].power == 1 ? row("Yes", "\(Answer.number(Double(value))) is prime") : row("No", written(value))
        }
        func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
        if words.count == 3, words[1] == "choose", let from = Int(words[0]), let pick = Int(words[2]), (0...66).contains(from), (0...from).contains(pick) {
            // each step is C(from, step + 1), divided before multiplying so it never passes C(66, 33)
            let chosen = (0..<min(pick, from - pick)).reduce(1) { partial, step in
                let shared = divisor(partial, step + 1)
                return partial / shared * ((from - step) / ((step + 1) / shared))
            }
            return row(Answer.number(Double(chosen)), "\(from) choose \(pick)")
        }
        guard let (kind, opener) = theories.lazy.compactMap({ line in line.openers.first(where: text.hasPrefix).map { (line.kind, $0) } }).first else { return nil }
        let typed = text.dropFirst(opener.count).split { " ,".contains($0) }.filter { $0 != "and" }
        let values = typed.compactMap { Double($0) }.filter(\.isFinite)
        guard values.count == typed.count, !values.isEmpty else { return nil }
        let wholes = values.compactMap { $0 == $0.rounded() && (1...Double(largest)).contains($0) ? Int($0) : nil }
        switch kind {
        case "primes" where wholes.count == 1 && values.count == 1 && wholes[0] > 1:
            return row(written(wholes[0]), Answer.number(values[0]))
        case "factors" where wholes.count == 1 && values.count == 1:
            let small = (1...Int(Double(wholes[0]).squareRoot())).filter { wholes[0] % $0 == 0 }
            let all = small + small.reversed().map { wholes[0] / $0 }.filter { $0 * $0 != wholes[0] }
            // past a hundred the list is no row's worth: the count leads and the primes say the rest
            guard all.count <= 100 else { return row("\(all.count) factors", written(wholes[0])) }
            return row(all.map { String($0) }.joined(separator: ", "), all.count == 2 ? "Prime" : "\(all.count) factors")
        case "gcd" where wholes.count == values.count && values.count > 1:
            return row(Answer.number(Double(wholes.reduce(0, divisor))))
        case "lcm" where wholes.count == values.count && values.count > 1:
            let multiple = wholes.reduce(1) { partial, next in
                let (product, overflow) = (partial / divisor(partial, next)).multipliedReportingOverflow(by: next)
                return partial > largest || overflow ? .max : product
            }
            return multiple > largest ? nil : row(Answer.number(Double(multiple)))
        case "mean" where values.count > 1:
            return row(Answer.number(values.reduce(0, +) / Double(values.count), digits: 4), "of \(values.count)")
        case "median" where values.count > 1:
            let sorted = values.sorted()
            return row(Answer.number((sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2, digits: 4), "of \(values.count)")
        case "sum" where values.count > 1:
            return row(Answer.number(values.reduce(0, +)), "of \(values.count)")
        default:
            return nil
        }
    }

    /// in lowest terms; nil for one already there, which has nothing to add
    static func ratio(_ wide: Int, _ high: Int) -> String? {
        guard wide > 0, high > 0 else { return nil }
        var (divisor, rest) = (wide, high)
        while rest != 0 { (divisor, rest) = (rest, divisor % rest) }
        return divisor > 1 ? "\(wide / divisor):\(high / divisor)" : nil
    }

    /// `|`, `xor`, `&`, then `<<` and `>>`, then `~`, binding tighter in that order, over whole numbers
    static func bits(_ text: String) -> Answer? {
        guard ["&", "|", "<<", ">>", "~", " xor "].contains(where: text.contains) else { return nil }
        let chars = Array(text.replacingOccurrences(of: " xor ", with: "^").filter { $0 != " " })
        let levels = [["|"], ["^"], ["&"], ["<<", ">>"]]
        var at = 0
        var operators = 0
        func eat(_ token: String) -> Bool {
            guard chars[at...].starts(with: token) else { return false }
            at += token.count
            return true
        }
        func level(_ depth: Int) -> Int? {
            guard depth < levels.count else {
                if eat("~") {
                    operators += 1
                    return level(depth).map { ~$0 }
                }
                if eat("(") {
                    guard let value = level(0), eat(")") else { return nil }
                    return value
                }
                let radix = eat("0x") ? 16 : eat("0b") ? 2 : 10
                let digits = chars[at...].prefix(while: \.isHexDigit)
                at += digits.count
                return Int(String(digits), radix: radix)
            }
            guard var value = level(depth + 1) else { return nil }
            while let sign = levels[depth].first(where: eat) {
                guard let other = level(depth + 1) else { return nil }
                operators += 1
                switch sign {
                case "|": value |= other
                case "^": value ^= other
                case "&": value &= other
                case "<<":
                    guard other >= 0, other < value.magnitude.leadingZeroBitCount - 1 else { return nil }
                    value <<= other
                default:
                    guard (0..<64).contains(other) else { return nil }
                    value >>= other
                }
            }
            return value
        }
        guard let value = level(0), at == chars.count, operators > 0 else { return nil }
        let bases = value < 0 ? [] : ["0x" + String(value, radix: 16, uppercase: true)] + (value < 1 << 16 ? ["0b" + String(value, radix: 2)] : [])
        var answer = Answer(
            id: "maths", title: String(value), caption: bases.joined(separator: " · "), art: .symbol("equal"), action: .copy(String(value)))
        answer.parts = bases.map { Answer.Part(value: $0) }
        return answer
    }

    private static let clocks: Set<String> = ["unix", "epoch", "timestamp", "unix time", "unix timestamp", "epoch time"]
    private static let nows: Set<String> = [
        "unix time", "unix timestamp", "epoch time", "unix time now", "current unix time", "current timestamp", "now in unix", "timestamp now",
    ]

    /// `unix 1700000000` (seconds, or milliseconds from 12 digits), `unix time`, `4 july 2030 in unix`
    static func stamp(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        guard ["unix", "epoch", "timestamp"].contains(where: text.contains) else { return nil }
        func shown(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: Answer.locale, timeZone: zone))
        }
        func seconds(_ date: Date) -> Answer {
            let title = String(Int(date.timeIntervalSince1970))
            return Answer(id: "timestamp", title: title, caption: shown(date), art: .symbol("clock"), action: .copy(title))
        }
        if nows.contains(text) { return seconds(now) }
        var calendar = Calendar.current
        calendar.timeZone = zone
        for tail in [" in unix time", " to unix time", " in unix", " to unix", " to timestamp"] where text.hasSuffix(tail) {
            var answer = DateAnswer.date(String(text.dropLast(tail.count)), today: calendar.startOfDay(for: now), calendar: calendar, future: false)
                .map(seconds)
            answer?.leads = true
            return answer
        }
        let words = text.split(separator: " ")
        guard let digits = [words.first, words.last].compactMap(\.self).first(where: { $0.allSatisfy(\.isWholeNumber) }),
            (9...13).contains(digits.count), digits.first != "0", let count = Double(digits),
            clocks.contains(words.filter { $0 != digits }.joined(separator: " "))
        else { return nil }
        let date = Date(timeIntervalSince1970: digits.count >= 12 ? count / 1000 : count)
        return Answer(
            id: "timestamp", title: shown(date), caption: date.formatted(.iso8601), art: .symbol("clock"),
            action: .copy(date.formatted(.iso8601)), leads: true)
    }
}
