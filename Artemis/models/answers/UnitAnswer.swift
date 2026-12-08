// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// `12 km in miles`, `5'11" to cm`, `350 f to c`; a quantity alone converts to its usual counterpart
nonisolated enum UnitAnswer {
    static func answer(_ text: String) -> Answer? {
        guard let first = text.utf8.first, first == UInt8(ascii: "-") || first == UInt8(ascii: ".") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) else { return nil }
        let tokens = text.split(separator: " ")
        for at in tokens.indices.dropFirst().dropLast().reversed() where joiners.contains(tokens[at]) {
            let typed = tokens[..<at].joined(separator: " ")
            guard let target = unit(tokens[(at + 1)...].joined(separator: " ")),
                let (source, parts) = quantity(typed), sameDimension(source.unit, target)
            else { continue }
            var answer = answer(source, in: target, typed: parts > 1 ? typed : nil)
            answer.leads = true
            return answer
        }
        // a one-letter unit alone is more often a word than a quantity
        guard let (source, _) = quantity(text), let target = counterparts[source.unit],
            text.last.map({ $0.isLetter }) == true, text.suffix(2).allSatisfy({ $0.isLetter || $0 == "/" || $0 == "°" })
        else { return nil }
        return answer(source, in: target)
    }

    /// `seconds in a minute`, `how many feet in a mile`, `days in 3 weeks`, `hours per day`: `1 mile in feet` asked the other way.
    /// a year is a calendar's 365 days here, and a month must be named
    static func held(_ text: String, now: Date, zone: TimeZone) -> Answer? {
        var words = text.trimmingCharacters(in: CharacterSet(charactersIn: " ?")).split(separator: " ")[...]
        for opener: [Substring] in [["how", "many"], ["the", "number", "of"], ["number", "of"]] where words.starts(with: opener) {
            words = words.dropFirst(opener.count)
        }
        guard let at = words.firstIndex(where: { $0 == "in" || $0 == "per" }), at > words.startIndex else { return nil }
        var outer = words[(at + 1)...]
        var amount = "1"
        if let first = outer.first, ["a", "an", "one", "each", "every"].contains(first) {
            outer = outer.dropFirst()
        } else if let first = outer.first, outer.count > 1, Double(first) != nil {
            (amount, outer) = (String(first), outer.dropFirst())
        } else if words[at] == "in", outer.count > 2 || outer.last.flatMap({ Int($0) }) == nil && !monthNames.contains(String(outer.first ?? "")) {
            return nil
        }
        let small = words[..<at].drop(while: { $0 == "the" }).reversed().drop(while: { ["are", "there", "is"].contains($0) }).reversed()
        let big = outer.joined(separator: " ")
        guard let target = unit(small.joined(separator: " ")) else { return nil }
        guard let size = spans[target] else {
            guard !outer.isEmpty, var answer = answer("\(amount) \(big) in \(small.joined(separator: " "))") else { return nil }
            answer.leads = true
            return answer
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func told(_ days: Int) -> String {
            let whole = days * 86400 / size.seconds
            let over = size.seconds == 604800 && days % 7 > 0 ? " \(days % 7) day\(days % 7 == 1 ? "" : "s")" : ""
            return "\(Answer.number(Double(whole))) \(whole == 1 ? size.one : size.many)" + over
        }
        func days(month: Int, year: Int) -> Int? {
            calendar.date(from: DateComponents(year: year, month: month)).flatMap { calendar.range(of: .day, in: .month, for: $0) }?.count
        }
        let year = outer.count > 1 || outer.first?.count == 4 ? outer.last.flatMap { Int($0) } : nil
        var lengths: (Int, leap: Int?)?
        if amount == "1", ["year", "common year", "calendar year", "non leap year"].contains(big) {
            lengths = (365, 366)
        } else if amount == "1", big == "leap year" {
            lengths = (366, nil)
        } else if amount == "1", outer.count == 1, let year, (1583...9999).contains(year) {
            lengths = ((days(month: 2, year: year) ?? 28) + 337, nil)
        } else if amount == "1", let month = monthNames.firstIndex(of: String(outer.first ?? "")), outer.count == (year == nil ? 1 : 2) {
            let length = days(month: month + 1, year: year ?? 2001) ?? 0
            lengths = (length, year == nil && month == 1 ? 29 : nil)
        }
        guard let lengths else {
            guard !outer.isEmpty, big != "month", big != "months", var answer = answer("\(amount) \(big) in \(small.joined(separator: " "))")
            else { return nil }
            answer.leads = true
            return answer
        }
        let title = told(lengths.0)
        var answer = Answer(id: "units", title: title, art: .symbol("arrow.left.arrow.right"), action: .copy(title), leads: true)
        if let leap = lengths.leap {
            answer.caption = "Leap year \(told(leap))"
            answer.parts = [Answer.Part(label: "Leap year", value: told(leap))]
            if lengths.0 == 365 {
                let average = Answer.number(365.25 * 86400 / Double(size.seconds), digits: 2)
                answer.parts.append(Answer.Part(label: "Average year", value: "\(average) \(size.many)"))
            }
        }
        return answer
    }

    private static let monthNames = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// the spans a calendar's year and months are counted out in
    private static let spans: [Dimension: (seconds: Int, one: String, many: String)] = [
        UnitDuration.seconds: (1, "second", "seconds"), UnitDuration.minutes: (60, "minute", "minutes"),
        UnitDuration.hours: (3600, "hour", "hours"), days: (86400, "day", "days"), weeks: (604800, "week", "weeks"),
    ]

    private static let joiners: Set<Substring> = ["in", "to", "as", "into", "=", "→"]

    private static func sameDimension(_ lhs: Dimension, _ rhs: Dimension) -> Bool {
        type(of: lhs).baseUnit() == type(of: rhs).baseUnit()
    }

    /// `typed` stands in for a source given in several parts
    private static func answer(_ source: Measurement<Dimension>, in target: Dimension, typed: String? = nil) -> Answer {
        // conversion leaves float dust: 32 °F is 2e-12 °C, so temperatures round to 1e-9 and the rest to 12 figures
        let converted = source.converted(to: target).value
        let value = target is UnitTemperature ? (converted * 1e9).rounded() / 1e9 : Double(String(format: "%.12g", converted)) ?? converted
        func shown(_ value: Double) -> String {
            let figure =
                abs(value) >= 1e6 || abs(value) < 1e-9 || value == value.rounded()
                ? Answer.number(value, digits: 2)
                : value.formatted(.number.precision(.significantDigits(1...6)).locale(Answer.locale))
            return figure + (target is UnitTemperature ? "" : " ") + (value == 1 ? singular[target] ?? target.symbol : spans[target]?.many ?? target.symbol)
        }
        let title = shown(value)
        // a year is a calendar's 365 days; the leap year and the 365.25-day average go beside it
        var parts: [Answer.Part] = []
        if yearly.contains(source.unit), spans[target] != nil {
            parts = (source.unit == years && source.value == 1 ? [Answer.Part(label: "Leap year", value: shown(value * 366 / 365))] : [])
                + [Answer.Part(label: "Average year", value: shown(value * 365.25 / 365))]
        } else if yearly.contains(target), spans[source.unit] != nil {
            parts = [Answer.Part(label: "Average year", value: shown(value * 365 / 365.25))]
        }
        func spelled() -> String {
            let long = MeasurementFormatter()
            long.locale = Answer.locale
            long.unitStyle = .long
            long.unitOptions = .providedUnit
            long.numberFormatter.maximumFractionDigits = 6
            return long.string(from: source)
        }
        let caption = singular[source.unit].map { "\(Answer.number(source.value)) \(source.value == 1 ? $0 : spans[source.unit]?.many ?? source.unit.symbol)" }
        var answer = Answer(
            id: "units", title: title, caption: typed ?? caption ?? spelled(),
            art: .symbol("arrow.left.arrow.right"), action: .copy(title))
        answer.parts = parts
        return answer
    }

    /// one or more `number unit` pairs of one dimension, summed in the first's unit
    private static func quantity(_ text: String) -> (Measurement<Dimension>, parts: Int)? {
        let chars = Array(text)
        var at = 0
        var total: Measurement<Dimension>?
        var parts = 0
        while at < chars.count {
            parts += 1
            let start = at
            if chars[at] == "-", total == nil { at += 1 }
            while at < chars.count, chars[at].isNumber || chars[at] == "." || chars[at] == "," { at += 1 }
            guard let value = Double(String(chars[start..<at]).replacingOccurrences(of: ",", with: "")) else { return nil }
            let nameStart = at
            // a 2 or 3 straight after a letter is a power: m2, ft3
            while at < chars.count,
                !chars[at].isNumber
                    || ("23".contains(chars[at]) && at > nameStart && chars[at - 1].isLetter
                        && (at + 1 == chars.count || chars[at + 1] == " "))
            { at += 1 }
            var name = String(chars[nameStart..<at]).trimmingCharacters(in: .whitespaces)
            // 5'11 reads its bare tail as inches
            if name.isEmpty, total?.unit == UnitLength.feet { name = "in" }
            guard let unit = unit(name) else { return nil }
            let part = Measurement(value: value, unit: unit)
            if let sum = total {
                guard sameDimension(sum.unit, unit) else { return nil }
                total = sum + part.converted(to: sum.unit)
            } else {
                total = part
            }
        }
        return total.map { ($0, parts) }
    }

    private static func unit(_ name: String) -> Dimension? {
        let key = name.replacingOccurrences(of: ".", with: "")
        if let unit = units[key] { return unit }
        if key.hasSuffix("es"), let unit = units[String(key.dropLast(2))] { return unit }
        return key.hasSuffix("s") ? units[String(key.dropLast())] : nil
    }

    private static let days = UnitDuration(symbol: "days", converter: UnitConverterLinear(coefficient: 86400))
    private static let weeks = UnitDuration(symbol: "weeks", converter: UnitConverterLinear(coefficient: 604800))
    private static let years = UnitDuration(symbol: "years", converter: UnitConverterLinear(coefficient: 31_536_000))
    private static let fortnights = UnitDuration(symbol: "fortnights", converter: UnitConverterLinear(coefficient: 1_209_600))
    private static let months = UnitDuration(symbol: "months", converter: UnitConverterLinear(coefficient: 2_628_000))
    private static let decades = UnitDuration(symbol: "decades", converter: UnitConverterLinear(coefficient: 315_360_000))
    private static let centuries = UnitDuration(symbol: "centuries", converter: UnitConverterLinear(coefficient: 3_153_600_000))
    private static let millennia = UnitDuration(symbol: "millennia", converter: UnitConverterLinear(coefficient: 31_536_000_000))
    private static let yearly: Set<Dimension> = [years, decades, centuries, millennia]
    private static let cups = UnitVolume(symbol: "cups", converter: UnitConverterLinear(coefficient: 0.2365882365))
    private static let atmospheres = UnitPressure(symbol: "atm", converter: UnitConverterLinear(coefficient: 101325))

    /// Foundation names its own units; these read their symbol
    private static let singular: [Dimension: String] = [
        days: "day", weeks: "week", years: "year", atmospheres: "atm", cups: "cup", UnitDuration.seconds: "second", UnitDuration.minutes: "minute",
        UnitDuration.hours: "hour", fortnights: "fortnight", months: "month", decades: "decade", centuries: "century", millennia: "millennium",
    ]

    /// lowercased singular names and symbols; `unit(_:)` strips a plural
    private static let units: [String: Dimension] = {
        let table: [(Dimension, [String])] = [
            (UnitLength.millimeters, ["mm", "millimeter", "millimetre"]),
            (UnitLength.centimeters, ["cm", "centimeter", "centimetre"]),
            (UnitLength.meters, ["m", "meter", "metre"]),
            (UnitLength.kilometers, ["km", "kilometer", "kilometre"]),
            (UnitLength.inches, ["in", "inch", "\"", "″"]),
            (UnitLength.feet, ["ft", "foot", "feet", "'", "′"]),
            (UnitLength.yards, ["yd", "yard"]),
            (UnitLength.miles, ["mi", "mile"]),
            (UnitLength.nauticalMiles, ["nmi", "nautical mile"]),
            (UnitLength.lightyears, ["ly", "light year", "lightyear"]),
            (UnitMass.milligrams, ["mg", "milligram"]),
            (UnitMass.grams, ["g", "gram", "gramme"]),
            (UnitMass.kilograms, ["kg", "kilo", "kilogram", "kilogramme"]),
            (UnitMass.metricTons, ["t", "tonne", "metric ton"]),
            (UnitMass.shortTons, ["ton", "short ton"]),
            (UnitMass.ounces, ["oz", "ounce"]),
            (UnitMass.pounds, ["lb", "pound"]),
            (UnitMass.stones, ["st", "stone"]),
            (UnitTemperature.celsius, ["c", "°c", "celsius", "centigrade", "degrees c", "degrees celsius", "degree celsius"]),
            (UnitTemperature.fahrenheit, ["f", "°f", "fahrenheit", "degrees f", "degrees fahrenheit"]),
            (UnitTemperature.kelvin, ["k", "kelvin"]),
            (UnitSpeed.milesPerHour, ["mph", "miles per hour", "mile per hour"]),
            (UnitSpeed.kilometersPerHour, ["km/h", "kph", "kmh", "kilometers per hour", "kilometres per hour"]),
            (UnitSpeed.metersPerSecond, ["m/s", "meters per second", "metres per second"]),
            (UnitSpeed.knots, ["kn", "kt", "knot"]),
            (UnitInformationStorage.bits, ["bit"]),
            (UnitInformationStorage.bytes, ["byte"]),
            (UnitInformationStorage.kilobytes, ["kb", "kilobyte"]),
            (UnitInformationStorage.megabytes, ["mb", "megabyte", "meg"]),
            (UnitInformationStorage.gigabytes, ["gb", "gigabyte", "gig"]),
            (UnitInformationStorage.terabytes, ["tb", "terabyte"]),
            (UnitInformationStorage.petabytes, ["pb", "petabyte"]),
            (UnitInformationStorage.kibibytes, ["kib", "kibibyte"]),
            (UnitInformationStorage.mebibytes, ["mib", "mebibyte"]),
            (UnitInformationStorage.gibibytes, ["gib", "gibibyte"]),
            (UnitInformationStorage.tebibytes, ["tib", "tebibyte"]),
            (UnitInformationStorage.kilobits, ["kbit", "kilobit"]),
            (UnitInformationStorage.megabits, ["mbit", "megabit"]),
            (UnitInformationStorage.gigabits, ["gbit", "gigabit"]),
            (UnitArea.squareCentimeters, ["cm2", "cm²", "sq cm", "square centimeter", "square centimetre"]),
            (UnitArea.squareMeters, ["m2", "m²", "sq m", "sqm", "square meter", "square metre"]),
            (UnitArea.squareKilometers, ["km2", "km²", "sq km", "square kilometer", "square kilometre"]),
            (UnitArea.squareInches, ["in2", "sq in", "square inch"]),
            (UnitArea.squareFeet, ["ft2", "ft²", "sq ft", "sqft", "square foot", "square feet"]),
            (UnitArea.squareYards, ["yd2", "sq yd", "square yard"]),
            (UnitArea.squareMiles, ["mi2", "sq mi", "square mile"]),
            (UnitArea.acres, ["ac", "acre"]),
            (UnitArea.hectares, ["ha", "hectare"]),
            (UnitVolume.milliliters, ["ml", "milliliter", "millilitre", "cc"]),
            (UnitVolume.centiliters, ["cl", "centiliter", "centilitre"]),
            (UnitVolume.liters, ["l", "liter", "litre"]),
            (UnitVolume.cubicMeters, ["m3", "m³", "cubic meter", "cubic metre"]),
            (UnitVolume.cubicFeet, ["ft3", "cu ft", "cubic foot", "cubic feet"]),
            (UnitVolume.cubicInches, ["in3", "cu in", "cubic inch"]),
            (UnitVolume.teaspoons, ["tsp", "teaspoon"]),
            (UnitVolume.tablespoons, ["tbsp", "tablespoon"]),
            (UnitVolume.fluidOunces, ["fl oz", "floz", "fluid ounce"]),
            (cups, ["cup"]),
            (UnitVolume.pints, ["pt", "pint"]),
            (UnitVolume.quarts, ["qt", "quart"]),
            (UnitVolume.gallons, ["gal", "gallon"]),
            (UnitVolume.imperialPints, ["uk pint", "imperial pint"]),
            (UnitVolume.imperialGallons, ["uk gallon", "imperial gallon"]),
            (UnitVolume.imperialFluidOunces, ["uk fl oz", "imperial fluid ounce"]),
            (UnitDuration.milliseconds, ["ms", "millisecond"]),
            (UnitDuration.seconds, ["s", "sec", "second"]),
            (UnitDuration.minutes, ["min", "minute"]),
            (UnitDuration.hours, ["h", "hr", "hour"]),
            (days, ["d", "day"]),
            (weeks, ["wk", "week"]),
            (years, ["yr", "year"]),
            (fortnights, ["fortnight"]), (months, ["month"]), (decades, ["decade"]), (millennia, ["millennium", "millennia"]),
            (centuries, ["century", "centuries", "centurie"]),
            (UnitEnergy.joules, ["j", "joule"]),
            (UnitEnergy.kilojoules, ["kj", "kilojoule"]),
            (UnitEnergy.calories, ["cal", "calorie"]),
            (UnitEnergy.kilocalories, ["kcal", "kilocalorie"]),
            (UnitEnergy.kilowattHours, ["kwh", "kilowatt hour"]),
            (UnitPressure.poundsForcePerSquareInch, ["psi"]),
            (UnitPressure.bars, ["bar"]),
            (UnitPressure.millibars, ["mbar", "millibar"]),
            (UnitPressure.kilopascals, ["kpa", "kilopascal"]),
            (UnitPressure.hectopascals, ["hpa", "hectopascal"]),
            (UnitPressure.millimetersOfMercury, ["mmhg"]),
            (atmospheres, ["atm", "atmosphere"]),
            (UnitPower.watts, ["w", "watt"]),
            (UnitPower.kilowatts, ["kw", "kilowatt"]),
            (UnitPower.horsepower, ["hp", "horsepower"]),
            (UnitAngle.degrees, ["deg", "degree", "°"]),
            (UnitAngle.radians, ["rad", "radian"]),
        ]
        var out: [String: Dimension] = [:]
        for (unit, names) in table { for name in names { out[name] = unit } }
        return out
    }()

    /// what a quantity typed without a target converts to
    private static let counterparts: [Dimension: Dimension] = [
        UnitLength.kilometers: UnitLength.miles, UnitLength.miles: UnitLength.kilometers,
        UnitLength.meters: UnitLength.feet, UnitLength.feet: UnitLength.meters,
        UnitLength.centimeters: UnitLength.inches, UnitLength.inches: UnitLength.centimeters,
        UnitLength.yards: UnitLength.meters, UnitLength.nauticalMiles: UnitLength.kilometers,
        UnitMass.kilograms: UnitMass.pounds, UnitMass.pounds: UnitMass.kilograms,
        UnitMass.grams: UnitMass.ounces, UnitMass.ounces: UnitMass.grams, UnitMass.stones: UnitMass.kilograms,
        UnitTemperature.celsius: UnitTemperature.fahrenheit, UnitTemperature.fahrenheit: UnitTemperature.celsius,
        UnitSpeed.milesPerHour: UnitSpeed.kilometersPerHour, UnitSpeed.kilometersPerHour: UnitSpeed.milesPerHour,
        UnitSpeed.knots: UnitSpeed.kilometersPerHour,
        UnitArea.acres: UnitArea.hectares, UnitArea.hectares: UnitArea.acres,
        UnitArea.squareFeet: UnitArea.squareMeters, UnitArea.squareMeters: UnitArea.squareFeet,
        cups: UnitVolume.milliliters, UnitVolume.tablespoons: UnitVolume.milliliters,
        UnitVolume.teaspoons: UnitVolume.milliliters, UnitVolume.fluidOunces: UnitVolume.milliliters,
        UnitVolume.pints: UnitVolume.milliliters, UnitVolume.gallons: UnitVolume.liters,
        UnitVolume.liters: UnitVolume.gallons,
        UnitPressure.poundsForcePerSquareInch: UnitPressure.bars, UnitPressure.bars: UnitPressure.poundsForcePerSquareInch,
        UnitPower.horsepower: UnitPower.kilowatts, UnitEnergy.kilocalories: UnitEnergy.kilojoules,
    ]
}
