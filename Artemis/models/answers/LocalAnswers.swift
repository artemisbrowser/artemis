// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// answers worked out on this Mac inside the keystroke: nothing here may block or touch the network
nonisolated enum LocalAnswers {
    static func answer(for input: String, now: Date = Date(), zone: TimeZone = .current) -> Answer? {
        guard input.utf8.count <= Answer.longest else { return nil }
        let text = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.count >= 2 else { return nil }
        if let found = colour(text) ?? Answer.plain(text).flatMap({ maths($0) ?? UnitAnswer.answer($0) ?? NumberAnswer.phrased($0) }) {
            return found
        }
        let known: Answer? = NumberAnswer.bits(text) ?? NumberAnswer.written(text) ?? NumberAnswer.theory(text) ?? TextAnswer.answer(input) ?? FactAnswer.answer(text)
        if let found = known ?? CountryAnswer.answer(text) ?? EventAnswer.answer(text, now: now, zone: zone) ?? ShapeAnswer.answer(text) ?? ChanceAnswer.answer(text) ?? UnitAnswer.held(text, now: now, zone: zone) ?? TimeAnswer.answer(text, now: now, zone: zone) ?? SpanAnswer.answer(text, now: now, zone: zone) { return found }
        if let found = DateAnswer.answer(text, now: now, zone: zone) ?? NumberAnswer.stamp(text, now: now, zone: zone) { return found }
        return ParcelAnswer.answer(text) ?? FlightAnswer.flight(in: text).flatMap { $0.isLikely ? FlightAnswer.answer($0) : nil }
    }

    // MARK: - Maths

    private static let radixes: [(name: String, radix: Int, prefix: String)] = [
        ("hexadecimal", 16, "0x"), ("hex", 16, "0x"), ("binary", 2, "0b"), ("octal", 8, "0o"), ("decimal", 10, ""),
    ]

    /// three or more numbers joined tight are dates and phone numbers; a leading zero is a code
    nonisolated(unsafe) private static let joined = /\d+(-\d+){2,}|\d+(\/\d+){2,}|0\d+-\d+|\d+-0\d+/
    private static let sayings: Set<String> = ["24/7", "9/11", "50/50", "20/20", "7/11", "10/10"]
    private static let years = 1900...2099
    nonisolated(unsafe) private static let pair = /(\d+)([-\/x×]| x )(\d+)/

    /// `Arithmetic`, and a whole number rewritten in another base: `255 in hex`, `0b1010 to decimal`
    private static func maths(_ text: String) -> Answer? {
        for (name, radix, prefix) in radixes {
            for joiner in [" in ", " to "] where text.hasSuffix(joiner + name) {
                let expression = String(text.dropLast(joiner.count + name.count))
                guard let value = Double(expression) ?? Arithmetic.evaluate(expression),
                    value == value.rounded(), abs(value) < 9e15
                else { return nil }
                let digits = String(Int(abs(value)), radix: radix, uppercase: true)
                let title = (value < 0 ? "-" : "") + prefix + digits
                return Answer(
                    id: "maths", title: title, caption: radix == 10 ? "" : Answer.number(value),
                    art: .symbol("equal"), action: .copy(title), leads: true)
            }
        }
        guard text.wholeMatch(of: joined) == nil, !sayings.contains(text.replacingOccurrences(of: "-", with: "/")),
            let value = Arithmetic.evaluate(text)
        else { return nil }
        var answer = Answer(
            id: "maths", title: Answer.number(value), art: .symbol("equal"),
            action: .copy(Answer.number(value, grouped: false)))
        // `10 mod 3` is as often a version; a lone `0xbeef` the constant itself
        answer.leads = !text.contains(" mod ") && !(text.hasPrefix("0x") && text.dropFirst(2).allSatisfy(\.isHexDigit))
        if let found = text.wholeMatch(of: pair), let a = Int(found.1), let b = Int(found.3) {
            switch found.2 {
            // `1939-1945` and `2024-25` are as often a span of years
            case "-": answer.leads = !(years.contains(a) && (years.contains(b) || found.3.count == 2))
            case "/": break
            // a width by a height: `1920x1080` is 2,073,600 and 16:9
            default:
                answer.parts = NumberAnswer.ratio(a, b).map { [Answer.Part(label: "Ratio", value: $0)] } ?? []
                answer.caption = answer.parts.first.map { "Ratio " + $0.value } ?? ""
            }
        }
        return answer
    }

    // MARK: - Colour

    /// `#rgb`, `#rrggbb`, `rgb()` and `hsl()`, as a swatch with the other notations
    private static func colour(_ text: String) -> Answer? {
        var red = 0.0, green = 0.0, blue = 0.0
        let isHex = text.hasPrefix("#")
        if isHex {
            var digits = Array(text.dropFirst())
            guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
            if digits.count <= 4 { digits = digits.flatMap { [$0, $0] } }
            let channels = (0..<3).map { Double(Int(String(digits[$0 * 2...$0 * 2 + 1]), radix: 16) ?? 0) / 255 }
            (red, green, blue) = (channels[0], channels[1], channels[2])
        } else if text.hasSuffix(")"), text.hasPrefix("rgb") || text.hasPrefix("hsl") {
            let parts = text.dropFirst(text.hasPrefix("rgba") || text.hasPrefix("hsla") ? 4 : 3)
                .split { !$0.isNumber && $0 != "." && $0 != "%" }
            guard parts.count >= 3 else { return nil }
            /// a channel as 0…1: a percentage, else out of `scale`
            func unit(_ part: Substring, _ scale: Double) -> Double? {
                let isPercent = part.hasSuffix("%")
                guard let value = Double(isPercent ? part.dropLast() : part) else { return nil }
                return min(1, value / (isPercent ? 100 : scale))
            }
            if text.hasPrefix("rgb") {
                guard let r = unit(parts[0], 255), let g = unit(parts[1], 255), let b = unit(parts[2], 255)
                else { return nil }
                (red, green, blue) = (r, g, b)
            } else {
                guard let hue = Double(parts[0]), let s = unit(parts[1], 100), let l = unit(parts[2], 100)
                else { return nil }
                let chroma = (1 - abs(2 * l - 1)) * s
                let sector = hue.truncatingRemainder(dividingBy: 360) / 60
                let x = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
                let (r, g, b): (Double, Double, Double) =
                    switch Int(sector) {
                    case 0: (chroma, x, 0)
                    case 1: (x, chroma, 0)
                    case 2: (0, chroma, x)
                    case 3: (0, x, chroma)
                    case 4: (x, 0, chroma)
                    default: (chroma, 0, x)
                    }
                (red, green, blue) = (r + l - chroma / 2, g + l - chroma / 2, b + l - chroma / 2)
            }
        } else {
            return nil
        }

        let bytes = [red, green, blue].map { Int(($0 * 255).rounded()) }
        let hex = "#" + bytes.map { String(format: "%02X", $0) }.joined()
        let rgb = "rgb(\(bytes[0]), \(bytes[1]), \(bytes[2]))"
        let high = max(red, green, blue), low = min(red, green, blue), light = (high + low) / 2
        let spread = high - low
        var hue = 0.0
        if spread > 0 {
            switch high {
            case red: hue = ((green - blue) / spread).truncatingRemainder(dividingBy: 6)
            case green: hue = (blue - red) / spread + 2
            default: hue = (red - green) / spread + 4
            }
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
        }
        let saturation = spread == 0 ? 0 : spread / (1 - abs(2 * light - 1))
        let hsl = "hsl(\(Int(hue.rounded())), \(Int((saturation * 100).rounded()))%, \(Int((light * 100).rounded()))%)"
        return Answer(
            id: "colour", title: isHex ? rgb : hex, caption: (isHex ? "" : rgb + " · ") + hsl,
            art: .swatch(red: red, green: green, blue: blue), action: .copy(isHex ? rgb : hex))
    }
}
