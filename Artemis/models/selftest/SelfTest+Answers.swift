// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    static func testAnswers(manager: TabManager) async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        func answer(_ input: String) -> Answer? { LocalAnswers.answer(for: input, now: now, zone: utc) }
        func titles(_ inputs: [String]) -> String { inputs.map { answer($0)?.title ?? "nil" }.joined(separator: " | ") }

        let sums = ["80 + 15%", "15% of 80", "sqrt(16) + 2^3", "0xff", "2(3)", "5!", "3 x 4"]
        record(
            "answers: maths reads percentages, functions, hex, implied products and factorials",
            sums.map { answer($0)?.title } == ["92", "12", "12", "255", "6", "120", "12"], titles(sums))
        record(
            "answers: a whole number is rewritten in another base",
            answer("255 in hex")?.title == "0xFF" && answer("0b1010 to decimal")?.title == "10" && answer("5 in binary")?.title == "0b101",
            titles(["255 in hex", "0b1010 to decimal", "5 in binary"]))
        let words = ["zep", "win 11", "e", "12", "1984", "2+(3", "github 2", "iphone 15 in black", "5 g", "2 in 1", "time magazine", "birthday ideas"]
        record("answers: ordinary queries get no answer", words.allSatisfy { answer($0) == nil }, titles(words))

        let miles = answer("12 km in miles")
        record(
            "answers: a length converts, with the source named beside it",
            miles?.title.hasPrefix("7") == true && miles?.title.hasSuffix(" mi") == true && miles?.caption.hasPrefix("12 kilomet") == true,
            "\(miles?.title ?? "nil"), \(miles?.caption ?? "nil")")
        let units = ["5'11\" to cm", "32 f to c", "1 gb in mb", "3 days in hours", "2 cups", "1 week to days"]
        record(
            "answers: feet and inches, temperature, data, time and cooking units convert",
            units.map { answer($0)?.title } == ["180.34 cm", "0°C", "1,000 MB", "72 hours", "473.176 mL", "7 days"], titles(units))
        let tiny = ["1 km in ly", "1 byte in tb", "1 mm in miles", "98.6 f in c"]
        record(
            "answers: a tiny result keeps its significant figures instead of rounding to 0",
            tiny.map { answer($0)?.title } == ["1.057E-13 ly", "1E-12 TB", "0.000000621371 mi", "37°C"], titles(tiny))

        func clock(_ hour: Int, _ zone: String) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = utc
            let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: TimeZone(identifier: zone) ?? utc))
        }
        let tokyo = answer("time in tokyo")
        record(
            "answers: the time in a city, with how far ahead it is",
            tokyo?.title == now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: TimeZone(identifier: "Asia/Tokyo") ?? utc))
                && tokyo?.caption.contains("9 h ahead") == true && answer("tokyo time")?.title == tokyo?.title,
            "\(tokyo?.title ?? "nil"), \(tokyo?.caption ?? "nil")")
        let converted = answer("3pm utc in tokyo")
        record(
            "answers: a time in one zone reads in another, and says when the day changes",
            converted?.title == clock(15, "Asia/Tokyo") && converted?.caption.contains("next day") == true
                && answer("9:30 pm tokyo to london")?.title != nil && answer("3 in tokyo") == nil,
            "\(converted?.title ?? "nil"), \(converted?.caption ?? "nil")")

        let dates = ["days between 1 jan 2027 and 15 jan 2027", "days until tomorrow", "weeks until 5 february 2027"]
        record(
            "answers: days and weeks between dates are counted",
            dates.map { answer($0)?.title } == ["14 days", "1 day", "3 weeks"], titles(dates))
        let spans = ["how long since 1 jan 2024", "time since 1 jan 2024", "days since 1 jan 2024", "time until 1 feb 2027", "how long until 25 december"]
        let forms = answer(spans[0])?.parts.map(\.value) ?? []
        record(
            "answers: how long since or until a date is told in years, months and days, with the days and weeks beside it",
            titles(spans) == "3 years 14 days | 3 years 14 days | 1,110 days | 17 days | 11 months 10 days"
                && forms.contains("1,110 days") && forms.contains("158 weeks 4 days"),
            titles(spans) + " | " + forms.joined(separator: ", "))
        let clockSpans = [
            "how long since 6:37", "time since 06:37", "how long since 6am", "time until 6am", "how long since 6:37pm", "time until 6:37 pm",
            "how long since 4/12/26 6:37pm", "time until 16 jan 2027 at 9am", "how long since 6",
        ]
        let clockSpanTitles = Answer.$locale.withValue(Locale(identifier: "en_GB")) { titles(clockSpans) }
        let assumedDays = ["time until 6am", "how long since 6:37pm", "how long since 6:37"].map { answer($0)?.parts.first?.value.prefix { $0 != "," } ?? "nil" }
        record(
            "answers: how long since or until a time of day, alone or after a date, is told in hours and minutes, naming the day assumedDays",
            clockSpanTitles == "1 hour 23 minutes | 1 hour 23 minutes | 2 hours | 22 hours | 13 hours 23 minutes | 10 hours 37 minutes | 41 days 13 hours 23 minutes | 25 hours | nil"
                && assumedDays == ["Tomorrow", "Yesterday", "Today"],
            clockSpanTitles + " | " + assumedDays.joined(separator: ", "))
        let dayless = ["days since 6am", "days until 6:37", "weeks until 6pm", "how many days since noon"]
        record(
            "answers: a count of days or weeks to a time of day alone stays silent",
            dayless.allSatisfy { answer($0) == nil } && answer("days until 25 december") != nil, titles(dayless))
        func british(_ inputs: [String]) -> String { Answer.$locale.withValue(Locale(identifier: "en_GB")) { titles(inputs) } }
        let unitCounts = [
            "time since 06/05/23 5:25 in minutes", "seconds since 6am", "how many hours until christmas", "how many minutes are left until midnight",
            "how long ago was 1/11/23", "how many sleeps until christmas", "months since 1/11/23", "days to go until christmas",
        ]
        record(
            "answers: since and until count in the unit asked for, named before the relation or after `in`",
            british(unitCounts)
                == "1,944,155 minutes | 7,200 seconds | 8,248 hours | 960 minutes | 3 years 2 months 14 days | 344 days | 38 months 14 days | 344 days",
            british(unitCounts))
        let comeRound = [
            "days until easter", "how long since the last easter", "when is the next leap year", "is 2028 a leap year", "is 2100 a leap year",
            "when is easter", "easter 2028", "days until friday", "days since last tuesday", "when is chinese new year", "when is good friday 2030",
            "days since christmas", "when is pancake day",
        ]
        record(
            "answers: holidays fixed and moving, weekdays and leap years answer by name, with next, last or a year",
            british(comeRound)
                == "72 days | 9 months 10 days | 2028 | Yes | No | Sunday, 28 March 2027 | Sunday, 16 April 2028 | 7 days | 3 days | Saturday, 6 February 2027 | Friday, 19 April 2030 | 21 days | Tuesday, 9 February 2027",
            british(comeRound))
        let regional = [(String, String)]([("en_GB", "mothers day"), ("en_US", "mother's day"), ("fr_FR", "mothers day"), ("en_CA", "thanksgiving"), ("en_US", "thanksgiving"),
            ("en_AU", "labour day"), ("en_US", "labor day"), ("de_DE", "labour day"), ("en_AU", "fathers day"),
        ]).map { region, name in
            Answer.$locale.withValue(Locale(identifier: region)) { answer("when is " + name)?.parts.last?.value ?? "nil" }
        }
        record(
            "answers: a holiday that moves between countries follows the Mac's region, and stays silent where its rule is not known",
            regional == ["2027-03-07", "2027-05-09", "nil", "2027-10-11", "2027-11-25", "nil", "2027-09-06", "2027-05-01", "2027-09-05"],
            regional.joined(separator: " | "))
        let unitsHeld = [
            "seconds in a minute", "seconds in a year", "minutes in a year", "days in a leap year", "weeks in a year", "days in february 2028",
            "days in 2028", "how many feet in a mile", "cups in a gallon", "hours per day", "how many seconds are there in a day?",
        ]
        record(
            "answers: how many of one unit are in another answers and leads; a year is 365 days with the leap year beside it",
            british(unitsHeld)
                == "60 seconds | 31,536,000 seconds | 525,600 minutes | 366 days | 52 weeks 1 day | 29 days | 366 days | 5,280 ft | 16 cups | 24 hours | 86,400 seconds"
                && answer("seconds in a year")?.parts.first?.value == "31,622,400 seconds" && unitsHeld.allSatisfy { answer($0)?.leads == true },
            british(unitsHeld))
        let uncounted = [
            "days in a month", "weeks in a month", "a day in the life", "days in the sun", "seconds in minute", "pounds per day", "christmas",
            "easter", "time to go", "when is the super bowl", "how to tie a tie", "time after time", "days in 3 months", "when is friday the 13th",
        ]
        record("answers: a count with no one answer, and a holiday named alone, stay silent", uncounted.allSatisfy { answer($0) == nil }, british(uncounted))
        let ungrammatical = ["en_GB", "en_US", "de_DE", "fr_FR", "ja_JP"].flatMap { region in
            Answer.$locale.withValue(Locale(identifier: region)) { AnswerCorpus.counted.filter { answer($0) == nil }.map { "\(region) \($0)" } }
        }
        record(
            "answers: every phrasing the count grammar makes is answered, in each of five regions",
            AnswerCorpus.counted.count >= 2000 && ungrammatical.isEmpty,
            "\(AnswerCorpus.counted.count) phrasings, \(ungrammatical.count) silent: \(ungrammatical.prefix(6).joined(separator: " | "))")
        func parts(_ input: String) -> String { british([input]) + " / " + (answer(input)?.parts ?? []).map(\.value).joined(separator: ", ") }
        let skyward = [
            "when is the spring equinox", "when is the summer solstice", "when is the first day of autumn", "when was the winter solstice",
            "days until summer", "when is the next full moon", "when is the next new moon", "days since the last full moon", "next solstice",
        ]
        let southern = Answer.$locale.withValue(Locale(identifier: "en_AU")) { answer("when is summer")?.parts.last?.value }
        record(
            "answers: equinoxes, solstices, seasons and the moon's phases are worked out here; the seasons turn over south of the equator",
            british(skyward)
                == "Saturday, 20 March 2027 | Monday, 21 June 2027 | Thursday, 23 September 2027 | Monday, 21 December 2026 | 157 days | Friday, 22 January 2027 | Saturday, 6 February 2027 | 22 days | Monday, 21 June 2027"
                && southern == "2027-12-22" && answer("equinox 2027") == nil && answer("full moon") == nil,
            british(skyward) + " | \(southern ?? "nil")")
        let london = TimeZone(identifier: "Europe/London") ?? utc
        let unchanging = TimeZone(identifier: "Asia/Tokyo") ?? utc
        let clockChanges = ["when do the clocks change", "when do the clocks go back", "when does daylight saving time start", "days until the clocks go forward"]
            .map { LocalAnswers.answer(for: $0, now: now, zone: london).map { $0.parts.count == 2 ? $0.parts[1].value : $0.title } ?? "nil" }
        record(
            "answers: the clocks change when the Mac's time zone says, and never where it keeps one time",
            clockChanges == ["2027-03-28", "2027-10-31", "2027-03-28", "72 days"]
                && LocalAnswers.answer(for: "when do the clocks change", now: now, zone: unchanging) == nil && answer("when do the clocks change") == nil,
            clockChanges.joined(separator: " | "))
        let sunsets = ["when is hanukkah", "when is passover", "when is rosh hashanah", "when is yom kippur", "when is ramadan", "when is eid al-adha", "hanukkah 2028"]
        record(
            "answers: a Hebrew or Islamic holiday gives its first full day and says it begins the evening before",
            sunsets.map { answer($0)?.parts.dropLast().last?.value }
                == ["2027-12-25", "2027-04-22", "2027-10-02", "2027-10-11", "2027-02-08", "2027-05-16", "2028-12-13"]
                && answer("when is passover")?.parts.last?.value == "Begins the evening before"
                && answer("when is ramadan")?.parts.last?.value == "Begins the evening before, give or take a day by the moon"
                && answer("when is diwali") == nil,
            sunsets.map(parts).joined(separator: " | "))
        let yeared = [
            "2027 shrove tuesday", "2028 pancake day", "when is pancake day in 2028", "when is easter next year", "christmas last year",
            "rose monday 2027", "when was easter last year", "when is whitsunday", "days until easter next year",
        ]
        let unyeared = ["new year", "next year", "2027 calendar", "2001 a space odyssey", "1984 george orwell", "the 2027 easter", "happy new year"]
        record(
            "answers: a holiday takes its year before or after its name, or as next, last or this year, and goes by its other names",
            british(yeared)
                == "Tuesday, 9 February 2027 | Tuesday, 29 February 2028 | Tuesday, 29 February 2028 | Sunday, 16 April 2028 | Friday, 25 December 2026 | Monday, 8 February 2027 | Sunday, 5 April 2026 | Sunday, 16 May 2027 | 457 days"
                && unyeared.allSatisfy { answer($0) == nil },
            british(yeared) + " | " + titles(unyeared))
        let numbered = ["what week is it", "what week is 4 july 2027", "what week is 1 january 2027", "day of the year", "how many days are left in the year"]
        record(
            "answers: the week is the ISO week, with its days and the year's count beside it; the day of the year counts both ways",
            numbered.map { "\(answer($0)?.title ?? "nil") \(answer($0)?.parts.last?.value ?? "")" }
                == ["Week 2 of 52", "Week 26 of 52", "Week 53 of 53", "Day 15 350 days left", "350 days Day 15 of 365"]
                && british(["what week is it"]) == "Week 2" && parts("what week is 4 july 2027").contains("28") && answer("week number 53") == nil,
            numbered.map(parts).joined(separator: " | "))
        let aged = [
            "age born 4/12/1990", "how old is someone born in 1987", "how old am i if i was born on 15 january 2000",
            "how old is someone born on 29 february 2000", "age born 1990",
        ]
        let unaged = ["born 1990", "born 12 june 1990", "born to run", "born in the usa", "how old is the earth", "age of empires", "how old is paul mccartney", "born 2 die"]
        record(
            "answers: an age comes from a birth date typed after born, with the next birthday; a year alone gives both ages it could be",
            aged.map(parts)
                == [
                    "36 years old / 36 years 1 month 11 days, Birthday in 323 days", "39 or 40 / Turns 40 in 2027", "27 years old / 27 years, Birthday today",
                    "26 years old / 26 years 10 months 18 days, Birthday in 45 days", "36 or 37 / Turns 37 in 2027",
                ] && unaged.allSatisfy { answer($0) == nil },
            aged.map(parts).joined(separator: " | "))
        let worded = [
            "1234 in words", "spell 42", "twenty three in numbers", "one hundred and five in digits", "a hundred in numbers", "2027 in roman numerals",
            "mmxxvii", "xiv in numbers", "roman numeral xlii", "50 as a percentage of 80", "what percent is 30 of 120", "percent change 40 to 55",
        ]
        let unworded = ["mix", "civil", "forty two", "one one in numbers", "4000 in roman numerals", "1.5 in words", "spell check", "love in numbers", "roman numerals"]
        record(
            "answers: numbers go to words, words and roman numerals to numbers, and back; a short numeral alone is a word",
            Answer.$locale.withValue(Locale(identifier: "en_US")) { titles(worded) } == "one thousand two hundred thirty-four | forty-two | 23 | 105 | 100 | MMXXVII | 2,027 | 14 | 42 | 62.5% | 25% | +37.5%"
                && unworded.allSatisfy { answer($0) == nil } && answer("mmxxvii")?.leads == false && answer("xiv in numbers")?.leads == true,
            titles(worded) + " | " + titles(unworded))
        let theories = [
            "is 97 prime", "is 91 a prime number?", "prime factors of 360", "factors of 28", "factors of 360", "gcd of 12 and 18",
            "hcf of 48, 36 and 60", "lcm 4 6 10", "52 choose 5", "average of 3, 5 and 9", "median of 1 2 9 12", "sum of 4 8 15 16 23 42",
        ]
        let untheorised = ["is 1 prime", "average 3", "sum 41", "average 3 bedroom house price", "mean girls", "median income", "factors of production", "gcd"]
        record(
            "answers: primes, factors, common divisors and multiples, choices, and the mean, median and sum of a list",
            titles(theories) == "Yes | No | 2^3 × 3^2 × 5 | 1, 2, 4, 7, 14, 28 | 1, 2, 3, 4, 5, 6, 8, 9, 10, 12, 15, 18, 20, 24, 30, 36, 40, 45, 60, 72, 90, 120, 180, 360 | 6 | 12 | 60 | 2,598,960 | 5.6667 | 5.5 | 108"
                && answer("is 91 a prime number?")?.parts.first?.value == "7 × 13" && untheorised.allSatisfy { answer($0) == nil }
                && theories.allSatisfy { answer($0)?.leads == true },
            titles(theories) + " | " + titles(untheorised))
        let reworked = [
            "uppercase \"hello world\"", "Title Case \"the old man\"", "reverse \"Hello\"", "base64 \"Hello\"", "base64 decode SGVsbG8=",
            "url encode \"a b&c\"", "url decode a%20b%26c", "md5 \"hello\"", "length of \"hello world\"", "word count \"the quick brown fox\"",
        ]
        let unquoted = ["reverse image search", "uppercase letters", "md5 hash generator", "base64 decode online", "url decode tool", "length of a football pitch", "word count"]
        record(
            "answers: text in quotes is recased, reversed, encoded, hashed and counted with its capitals kept; a decoder needs encoded text",
            titles(reworked) == "HELLO WORLD | The Old Man | olleH | SGVsbG8= | Hello | a%20b%26c | a b&c | 5d41402abc4b2a76b9719d911017c592 | 11 | 4"
                && unquoted.allSatisfy { answer($0) == nil },
            titles(reworked) + " | " + titles(unquoted))
        let spoken = ["1234 in words", "105 in words", "2001 in words", "1000000 in words"]
        let american = Answer.$locale.withValue(Locale(identifier: "en_US")) { titles(spoken) }
        record(
            "answers: a number in words takes `and` before its tens and units, except where the Mac's region is the US",
            british(spoken) == "one thousand two hundred and thirty-four | one hundred and five | two thousand and one | one million"
                && american == "one thousand two hundred thirty-four | one hundred five | two thousand one | one million"
                && answer("1 month in days")?.parts.isEmpty == true,
            british(spoken) + " | " + american)
        let yearLong = ["1 year in seconds", "2 years in days", "days in a decade", "1 year in weeks", "seconds in a year"]
        record(
            "answers: a year is 365 days however it is asked, with the leap year and the 365.25-day average beside it",
            yearLong.map(parts)
                == [
                    "31,536,000 seconds / 31,622,400 seconds, 31,557,600 seconds", "730 days / 730.5 days", "3,650 days / 3,652.5 days",
                    "52.1429 weeks / 52.2857 weeks, 52.1786 weeks", "31,536,000 seconds / 31,622,400 seconds, 31,557,600 seconds",
                ],
            yearLong.map(parts).joined(separator: " | "))
        let questions = [
            "when is easter", "how long since the last easter", "days until christmas", "is 2028 a leap year", "when is the next leap year",
            "what day is 4 july 2030", "how old is someone born in 1987", "what week is it", "50 as a percentage of 80", "1234 in words",
        ]
        let titled = ["last christmas", "black friday 2026", "next friday", "easter 2028", "2027 shrove tuesday", "minutes to midnight", "week number"]
        record(
            "answers: a question leads, and a bare title that names a day stays under the search row",
            questions.allSatisfy { answer($0)?.leads == true } && titled.allSatisfy { answer($0).map { !$0.leads } == true },
            "not leading: \(questions.filter { answer($0)?.leads != true }) | leading or silent: \(titled.filter { answer($0).map { !$0.leads } != true })")
        var factorCopy = ""
        if case .copy(let text)? = answer("factors of 360")?.action { factorCopy = text }
        record(
            "answers: a list of factors is the title and the copy, with the count beside it; past a hundred the count leads",
            parts("factors of 360").hasSuffix("180, 360 / 24 factors") && factorCopy.hasSuffix("180, 360")
                && parts("factors of 720720") == "240 factors / 2^4 × 3^2 × 5 × 7 × 11 × 13",
            parts("factors of 360") + " | " + parts("factors of 720720"))
        let apart = ["time difference london tokyo", "time difference between new york and paris", "tokyo time difference", "time difference india", "time difference london london"]
        let together = ["time difference", "time difference banana", "time difference calculator"]
        record(
            "answers: the hours between two places, or one place and here, lead; no place, no answer",
            titles(apart) == "9 hours ahead | 6 hours ahead | 9 hours ahead | 5.5 hours ahead | Same time" && apart.allSatisfy { answer($0)?.leads == true }
                && together.allSatisfy { answer($0) == nil },
            titles(apart) + " | " + titles(together))
        let durations = ["3h 20m + 45m", "1h30 + 15 min", "1:30:00 in seconds", "2h 30m in minutes", "2 hours and 5 minutes - 65 minutes"]
        let moved = ["90 minutes after 3pm", "8 hours before 6am", "3pm + 2 hours", "4 hours from now", "in 3 hours"]
        let unspanned = ["1h 30m", "5 minutes", "3pm - 2", "in 3 words", "after 3pm", "2 hours of sleep"]
        record(
            "answers: durations add up and convert, and a clock time moves by one; a lone duration stays a search",
            titles(durations) == "4 hours 5 minutes | 1 hour 45 minutes | 5,400 seconds | 150 minutes | 1 hour"
                && british(moved) == "16:30 | 22:00 | 17:00 | 12:00 | 11:00" && answer("8 hours before 6am")?.parts.first?.value == "Yesterday"
                && answer("in 3 hours")?.leads == false && unspanned.allSatisfy { answer($0) == nil },
            titles(durations) + " | " + british(moved) + " | " + titles(unspanned))
        let worked = [
            "working days until 1 march", "business days between 1 jan and 1 mar", "weekdays since 1 december", "how many working days until christmas",
            "10 working days from today", "5 working days before 1 march",
        ]
        let unworked = ["working days", "10 working days", "working days in a year", "0 working days from today", "working days calculator"]
        record(
            "answers: working days count Monday to Friday between two days, or step that many on from one",
            british(worked) == "31 working days | 41 working days | 33 working days | 245 working days | Friday, 29 January 2027 | Monday, 22 February 2027"
                && worked.allSatisfy { answer($0)?.leads == true } && unworked.allSatisfy { answer($0) == nil },
            british(worked) + " | " + titles(unworked))
        let eastern = ["orthodox easter 2027", "greek easter 2028", "when is orthodox good friday", "when is orthodox christmas"]
        record(
            "answers: Orthodox Easter follows the Julian reckoning, and the moon's phase today is named with its next full moon",
            british(eastern) == "Sunday, 2 May 2027 | Sunday, 16 April 2028 | Friday, 30 April 2027 | Friday, 7 January 2028"
                && parts("what phase is the moon").hasPrefix("First quarter / 50% lit, ") && answer("what phase is the moon")?.leads == true
                && answer("moon phase")?.leads == false && answer("orthodox easter") == nil,
            british(eastern) + " | " + parts("what phase is the moon"))
        let facts = [
            "what is the speed of light", "planck's constant", "atomic number of gold", "symbol for tungsten", "what is element 79", "atomic mass of iron",
            "what element is au", "aluminum atomic number",
        ]
        let unknown = ["gold", "phi", "dalton", "element 119", "atomic mass of plutonium", "element of surprise", "symbol for love", "periodic table"]
        record(
            "answers: constants and the periodic table answer by name, number or symbol; a bare constant or element number stays under the search row",
            titles(facts) == "299,792,458 m/s | 6.62607015×10⁻³⁴ J·s | 79 | W | Gold | 55.845 | Gold | 13" && unknown.allSatisfy { answer($0) == nil }
                && answer("speed of light")?.leads == false && answer("element 79")?.leads == false && answer("atomic number of gold")?.leads == true,
            titles(facts) + " | " + titles(unknown))
        record(
            "answers: a question this Mac answers is never sent to Wikipedia",
            LateAnswer("what is the speed of light", web: true, unasked: false) == nil && LateAnswer("what is element 79", web: true, unasked: false) == nil,
            "")
        let shaped = [
            "area of a circle with radius 5", "circumference of circle diameter 10", "volume of sphere radius 3", "hypotenuse 3 4", "area of triangle base 4 height 5",
            "volume of cylinder radius 2 height 5", "diagonal of rectangle 3 by 4", "what is the area of a square with sides of 7", "pi to 20 digits", "e to 10 decimal places",
        ]
        let shapeless = ["area of circle", "area of expertise", "area of triangle 3 4", "volume of sphere radius 3cm", "area 51", "pi to 101 digits", "life of pi"]
        record(
            "answers: a named shape with its sizes gives its area, perimeter or volume with the formula beside it; pi and e come to the places asked",
            titles(shaped) == "78.5398 | 31.4159 | 113.0973 | 5 | 10 | 62.8319 | 5 | 49 | 3.14159265358979323846 | 2.7182818284"
                && answer("volume of sphere radius 3")?.parts.first?.value == "4⁄3 π r³" && shapeless.allSatisfy { answer($0) == nil },
            titles(shaped) + " | " + titles(shapeless))
        let drawn = (0..<40).map { _ in ChanceAnswer.forget(); return titles(["flip a coin", "roll 2d6", "random number 5 to 9", "pick one: tea, coffee or water", "roll d20"]).components(separatedBy: " | ") }
        let chanceless = ["random number generator", "coin", "dice", "roll 99d6", "random number 5 to 5", "pick one"]
        record(
            "answers: a coin, dice, a number in a range and one of a list are drawn within bounds; a bare `uuid` stays under the search row",
            drawn.allSatisfy {
                ["Heads", "Tails"].contains($0[0]) && (2...12).contains(Int($0[1]) ?? 0) && (5...9).contains(Int($0[2]) ?? 0)
                    && ["tea", "coffee", "water"].contains($0[3]) && (1...20).contains(Int($0[4]) ?? 0)
            } && Set(drawn.map { $0[1] }).count > 1 && UUID(uuidString: answer("generate uuid")?.title ?? "") != nil && answer("uuid")?.leads == false
                && answer("random number")?.leads == false && chanceless.allSatisfy { answer($0) == nil },
            drawn.prefix(3).map { $0.joined(separator: " ") }.joined(separator: " | ") + " | " + titles(chanceless))
        ChanceAnswer.forget()
        let held = (0..<30).map { _ in titles(["random number 1 to 1000000 ", "random number 1 to 1000000"]) }
        ChanceAnswer.forget()
        record(
            "answers: a draw holds while its text sits in the bar, a trailing space included, and is made again when the bar reopens",
            Set(held).count == 1 && held[0].components(separatedBy: " | ").first == held[0].components(separatedBy: " | ").last
                && titles(["random number 1 to 1000000"]) != held[0].components(separatedBy: " | ")[0],
            held[0])
        let boxed = ["1920x1080", "5 & 3", "20% off 80", "11-2", "2026-12-04"].map { input in
            (answer(input)?.parts ?? []).map { [$0.label, $0.value].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: ", ")
        }
        record(
            "answers: a result with more to it carries each further value as its own part",
            boxed == ["Ratio 16:9", "0x1, 0b1", "Saves 16", "", "42 days ago, 2026-12-04"], boxed.joined(separator: " | "))
        let undated = ["9-1-1", "32/13/23", "1/11/123", "1-800-273-8255", "10.15.7"]
        record(
            "answers: three joined numbers that make no date with a two or four digit year stay silent",
            undated.allSatisfy { answer($0) == nil } && answer("2026-12-04")?.leads == true, titles(undated))
        let later = answer("today + 90 days")
        record(
            "answers: a date moved by days, weeks or months is named",
            later?.caption == "90 days from now" && answer("3 weeks ago")?.caption == "21 days ago"
                && answer("in 2 weeks")?.caption == "14 days from now" && answer("what day is 15 january 2027")?.title != nil,
            "\(later?.title ?? "nil"), \(later?.caption ?? "nil")")

        let orange = answer("#f80")
        var isSwatch = false
        if case .swatch(let red, _, let blue) = orange?.art { isSwatch = red == 1 && blue == 0 }
        record(
            "answers: a colour shows its swatch and its other notations",
            isSwatch && orange?.title == "rgb(255, 136, 0)" && answer("rgb(255, 136, 0)")?.title == "#FF8800"
                && answer("hsl(32, 100%, 50%)")?.title == "#FF8800" && answer("#12") == nil,
            "\(orange?.title ?? "nil"), \(orange?.caption ?? "nil")")

        let asked = ["define serendipity", "run meaning", "definition of apple", "meaning of ice cream", "define", "define 42"]
        record(
            "answers: a definition is asked for by define, meaning or definition",
            asked.map(DictionaryAnswer.word) == ["serendipity", "run", "apple", "ice cream", nil, nil],
            asked.map { DictionaryAnswer.word(in: $0) ?? "nil" }.joined(separator: " | "))
        let entry = DictionaryAnswer.parse(
            "run | rʌn | verb (runs) (, running) 1 [no object] move at a speed faster than a walk: the dog ran. • run as a sport.",
            word: "run")
        record(
            "answers: a dictionary entry becomes its headword, kind and first sense",
            entry?.title == "run" && entry?.caption == "/rʌn/ · verb" && entry?.body == "Move at a speed faster than a walk."
                && entry?.isCard == true,
            "\(entry?.caption ?? "nil"): \(entry?.body ?? "nil")")
        let apple = await DictionaryAnswer.lookup("apple")
        note("answers: this Mac's dictionary defines apple as \(apple?.body ?? "nothing")")

        let engine = CommandBarEngine(manager: manager)
        func rows(_ input: String, answer: Answer? = nil) -> [CommandItem] {
            engine.items(input: input, scope: nil, textHits: [], suggestions: ["a", "b", "c", "d"], answer: answer)
        }
        func isAnswer(_ item: CommandItem?) -> Bool {
            if case .answer = item?.kind { return true }
            return false
        }
        let sum = rows("0x10")
        record(
            "answers: an answer that could be a search sits under the typed text, which stays row 0",
            sum.first?.isSearch == true && isAnswer(sum.dropFirst().first) && sum.dropFirst().first?.title == "16"
                && !rows("zep").contains { isAnswer($0) },
            sum.prefix(2).map(\.title).joined(separator: " | "))
        let carded = rows("define a", answer: entry)
        record(
            "answers: a card counts as two rows, and the bar still holds eight",
            carded.contains { $0.rows == 2 } && carded.reduce(0) { $0 + $1.rows } <= CommandBarEngine.rowLimit
                && rows("a").reduce(0) { $0 + $1.rows } <= CommandBarEngine.rowLimit,
            "\(carded.reduce(0) { $0 + $1.rows }) rows")

        func item(_ id: String, _ kind: CommandItem.Kind) -> CommandItem {
            CommandItem(id: id, kind: kind, title: id, hint: "", ranges: [], score: 0)
        }
        let command = CommandAction(id: "x", title: "x", symbol: "command", keywords: [], run: {})
        let sections = [
            item("0", .search("q")), item("1", .action(command)), item("2", .action(command)), item("3", .suggestion("s")),
        ]
        func jump(_ from: Int, _ by: Int) -> Int { CommandBarEngine.sectionStart(from: from, by: by, in: sections) }
        record(
            "answers: ⌘↓ and ⌘↑ land on the first row of the next and previous section, wrapping",
            [jump(-1, 1), jump(0, 1), jump(1, 1), jump(3, 1), jump(2, -1), jump(1, -1), jump(0, -1)] == [0, 1, 3, 0, 1, 0, 3],
            "\([jump(-1, 1), jump(0, 1), jump(1, 1), jump(3, 1), jump(2, -1), jump(1, -1), jump(0, -1)])")

        let habits = manager.currentProfile.inputHistory
        let before = habits.searches
        for index in 0..<12 { habits.recordSearch("answers recent \(index)") }
        habits.recordSearch("Answers Recent 5")
        let listed = engine.items(input: "", scope: nil, textHits: [], suggestions: [])
        var areRecents = true
        for row in listed { if case .recent = row.kind {} else { areRecents = false } }
        record(
            "answers: the empty bar lists the last ten searches, newest first, each once",
            listed.count == 10 && areRecents && listed.first?.title == "Answers Recent 5"
                && !listed.contains { $0.title == "answers recent 5" } && listed.last?.title == "answers recent 2",
            listed.map(\.title).joined(separator: " | "))
        habits.forgetSearch("Answers Recent 5")
        record(
            "answers: a recent search can be forgotten",
            habits.searches.count == 9 && !habits.searches.contains("Answers Recent 5"))
        for text in habits.searches where !before.contains(text) { habits.forgetSearch(text) }

        func money(_ text: String, home: String = "GBP") -> String {
            CurrencyAnswer.query(in: text, home: home).map { "\(Answer.number($0.amount)) \($0.from)>\($0.to)" } ?? "nil"
        }
        let sums2 = ["20 usd in eur", "$20", "5 quid to yen", "usd to eur", "1,500 yen", "7 php", "7 php in usd", "20 km in eur", "20 gbp"]
        record(
            "answers: money is read by code, symbol or name, and goes to the home currency unless told",
            sums2.map { money($0) } == ["20 USD>EUR", "20 USD>GBP", "5 GBP>JPY", "1 USD>EUR", "1,500 JPY>GBP", "nil", "7 PHP>USD", "nil", "20 GBP>USD"],
            sums2.map { money($0) }.joined(separator: " | "))
        func place(_ text: String) -> String { WeatherAnswer.place(in: text).map { "\($0.place)/\($0.sun ?? "-")" } ?? "nil" }
        let skies = ["weather paris", "weather", "new york weather", "sunset in tokyo", "sunrise", "weather app", "sunsets", "weather in rome today"]
        record(
            "answers: weather and sun times are asked for by name, with or without a place",
            skies.map(place) == ["paris/-", "/-", "new york/-", "tokyo/sunset", "/sunrise", "nil", "nil", "rome/-"],
            skies.map(place).joined(separator: " | "))
        func past(_ text: String) -> String { WeatherAnswer.past(in: text, now: now).map { "\($0.place)/\($0.day)" } ?? "nil" }
        let pasts = [
            "weather in rome on 4 july 2025", "what was the weather like on 3/5/24 in new york", "how was the weather on christmas day",
            "weather paris yesterday", "weather on 4 july 2099", "weather on 1 jan 1900", "weather on mars",
        ]
        record(
            "answers: past weather is asked for by a day before today, with or without a place",
            Answer.$locale.withValue(Locale(identifier: "en_GB")) { pasts.map(past) } == ["rome/2025-07-04", "new york/2024-05-03", "/2026-12-25", "paris/2027-01-14", "nil", "nil", "nil"]
                && WeatherAnswer.place(in: "weather on mars") == nil,
            pasts.map(past).joined(separator: " | "))
        func air(_ text: String) -> String { WeatherAnswer.air(in: text).map { "\($0.place)/\($0.loose)" } ?? "nil" }
        let airs = ["air quality in new delhi", "london aqi", "aqi near me", "pollen count in leeds", "air quality monitor", "grass pollen", "what is aqi"]
        record(
            "answers: air quality and pollen are asked for by name, and a place without `in` must be a town of that name",
            airs.map(air) == ["new delhi/false", "london/true", "/false", "leeds/false", "nil", "nil", "nil"], airs.map(air).joined(separator: " | "))
        let topics = ["wiki alan turing", "who was ada lovelace?", "what is a monad", "turing wiki", "wiki", "alan turing"]
        record(
            "answers: wiki, who is and what is name a Wikipedia topic",
            topics.map(WikipediaAnswer.topic) == ["alan turing", "ada lovelace", "monad", "turing", nil, nil],
            topics.map { WikipediaAnswer.topic(in: $0) ?? "nil" }.joined(separator: " | "))
        let flights = ["ba117", "ba 117", "flight ba 5", "ba 5", "ai 2027", "os 26", "zz 123", "lh0400", "iphone 15"]
        let callsigns = ["ryr61fx", "ryr 61fx", "baw117", "flight ryr1", "ryr1", "ces2025", "tap123", "eth2", "lan8720", "baw2024", "ryrabc", "ryr61fxxx"]
        record(
            "answers: a callsign is an airline's ICAO prefix, a digit and two or three more characters, and no product code or year",
            callsigns.map { FlightAnswer.flight(in: $0)?.callsign } == ["RYR61FX", "RYR61FX", "BAW117", "RYR1", nil, nil, nil, nil, nil, nil, nil, nil]
                && answer("ryr61fx")?.caption == "Ryanair",
            callsigns.map { FlightAnswer.flight(in: $0)?.callsign ?? "nil" }.joined(separator: " | "))
        record(
            "answers: a flight number is an airline's code and three or four digits, or follows the word flight",
            flights.map { FlightAnswer.flight(in: $0)?.callsign } == ["BAW117", "BAW117", "BAW5", nil, nil, nil, nil, "DLH400", nil]
                && answer("ba117")?.verb == "Track",
            flights.map { FlightAnswer.flight(in: $0)?.callsign ?? "nil" }.joined(separator: " | "))
        let fleet = ["hv5123", "v7 1234", "zb401", "zb 401", "flight zb 401", "abn401", "flight abn 401", "ms365", "in2030"]
        record(
            "answers: every airline heard flying is known; a minor one needs its code typed tight or after flight",
            fleet.map { FlightAnswer.flight(in: $0)?.callsign } == ["TRA5123", "VOE1234", "ABN401", nil, "ABN401", nil, "ABN401", nil, nil]
                && FlightAnswer.flight(in: "hv5123")?.airline == "Transavia",
            fleet.map { FlightAnswer.flight(in: $0)?.callsign ?? "nil" }.joined(separator: " | "))
        let flightNumbers = ["ba117", "ba5", "flight ba 5", "lh400", "v7 1234", "ryr61fx", "cr2032", "hv5123", "ba9876", "ryr1234", "flight ryr1"]
        record(
            "answers: a number its airline flies is shown as it is typed; one it doesn't, such as a battery's, waits to be found",
            flightNumbers.map { answer($0)?.id == "flight" } == [true, false, true, true, true, true, false, false, false, true, false],
            flightNumbers.filter { answer($0)?.id == "flight" }.joined(separator: " | "))
        let parcels = ["1Z999AA10123456784", "rb123456785gb", "RB123456786GB", "9400111899223197428497", "9400111899223197428490", "123456789012345678"]
        record(
            "answers: a UPS, Royal Mail or USPS number opens its carrier's tracker, and a wrong check digit doesn't",
            parcels.map { answer($0)?.title } == ["UPS parcel", "Royal Mail parcel", nil, "USPS parcel", nil, nil],
            parcels.map { answer($0)?.title ?? "nil" }.joined(separator: " | "))
        func tongue(_ text: String) -> String { TranslateAnswer.request(in: text).map { "\($0.text)>\($0.to)" } ?? "nil" }
        let phrases = ["translate Good morning to french", "thank you in Japanese", "translate hello", "jobs in london", "12 in german"]
        record(
            "answers: a translation is asked for by translate … to, or … in a language's name",
            phrases.map(tongue) == ["Good morning>fr", "thank you>ja", "nil", "nil", "nil"], phrases.map(tongue).joined(separator: " | "))
        func spot(_ text: String) -> String { PlaceAnswer.request(in: text).map { "\($0.query)\($0.directions ? ">" : "")" } ?? "nil" }
        let places = ["map of the eiffel tower", "directions to heathrow", "coffee near me", "where is reykjavik?", "map", "mapping types"]
        record(
            "answers: a place is asked for by map, where is, directions to or near me",
            places.map(spot) == ["eiffel tower", "heathrow>", "coffee", "reykjavik", "nil", "nil"], places.map(spot).joined(separator: " | "))
        record(
            "answers: translating stays on this Mac so it needs no leave; places and flights need the web",
            LateAnswer("hello in french", web: false, unasked: false) == .translate("hello", to: "fr")
                && LateAnswer("map of paris", web: false, unasked: false) == nil
                && LateAnswer("map of paris", web: true, unasked: false) == .place("paris", directions: false)
                && LateAnswer("ba117", web: false, unasked: false) == nil)
        CurrencyAnswer.store(day: "", fetched: now, perEuro: nil)
        record(
            "answers: with the web off only the dictionary answers late, and an unasked article needs leave",
            LateAnswer("weather paris", web: false, unasked: true) == nil && LateAnswer("20 usd in eur", web: false, unasked: true) == nil
                && LateAnswer("define apple", web: false, unasked: false) == .define("apple")
                && LateAnswer("alan turing", web: true, unasked: false) == nil
                && LateAnswer("alan turing", web: true, unasked: true) == .wikipedia("alan turing", asked: false)
                && LateAnswer("2+2", web: true, unasked: true) == nil
                && LateAnswer("Weather Paris", web: true, unasked: false) == .weather(place: "paris", sun: nil))

        let regions = ["en_GB", "en_US", "de_DE", "fr_FR", "ja_JP"]
        func fires(_ query: String) -> Bool {
            answer(query) != nil || CurrencyAnswer.query(in: query) != nil || LateAnswer(query, web: true, unasked: false) != nil
        }
        let stray = regions.flatMap { region in
            Answer.$locale.withValue(Locale(identifier: region)) { AnswerCorpus.queries.filter(fires).map { "\(region) \($0)" } }
        }
        record(
            "answers: no ordinary search in the corpus gets an answer, in any of five locales",
            AnswerCorpus.queries.count >= 2000 && stray.isEmpty,
            "\(AnswerCorpus.queries.count) searches, \(stray.count) answered: \(stray.prefix(8).joined(separator: " | "))")
        let quiet = AnswerCorpus.borderline.filter { !fires($0) }
        record("answers: the searches that read both ways still answer", quiet.isEmpty, quiet.joined(separator: " | "))

        let minus = ["11-2", "100-25", "10-4", "12-25", "11 - 2", "555-1234", "1-800-273-8255", "1939-1945", "2024-25", "01-02", "9-1-1", "24-7"]
        record(
            "answers: two numbers joined by a hyphen subtract, below zero too; dates, three joined numbers, leading zeros and sayings don't",
            titles(minus) == "9 | 75 | 6 | -13 | 9 | -679 | nil | -6 | 1,999 | nil | nil | nil", titles(minus))
        let times = ["11x2", "11 x 2", "11×2", "45X8", "1.5x2", "0x10", "2x"]
        record("answers: x between numbers multiplies, and 0x stays hex", titles(times) == "22 | 22 | 22 | 360 | 3 | 16 | nil", titles(times))
        let sizes = ["1920x1080", "1920 x 1080", "1920×1080", "6x4", "3x4"]
        record(
            "answers: a width by a height gives its product, and its ratio when that reduces",
            sizes.map { answer($0).map { "\($0.title) \($0.caption)" } ?? "nil" }
                == ["2,073,600 Ratio 16:9", "2,073,600 Ratio 16:9", "2,073,600 Ratio 16:9", "24 Ratio 3:2", "12 "],
            sizes.map { answer($0).map { "\($0.title) \($0.caption)" } ?? "nil" }.joined(separator: " | "))
        let pairs = ["£33 €", "£33 euros", "33 gbp eur", "33 pounds dollars", "33 pounds swiss francs", "gbp eur", "try php", "5 pound note", "20 us dollars"]
        let pairsAsked = pairs.map { text in CurrencyAnswer.query(in: text, home: "gbp").map { "\(Answer.number($0.amount)) \($0.from)>\($0.to)" } ?? "nil" }
        record(
            "answers: a currency pair needs no joining word",
            pairsAsked == ["33 GBP>EUR", "33 GBP>EUR", "33 GBP>EUR", "33 GBP>USD", "33 GBP>CHF", "1 GBP>EUR", "nil", "nil", "20 USD>GBP"],
            pairsAsked.joined(separator: " | "))

        // row 0: what's plainly no search leads; whatever reads both ways stays under the search row
        CurrencyAnswer.store(day: "2026-12-03", fetched: Date(), perEuro: ["EUR": 1, "USD": 1.25, "GBP": 0.8, "KRW": 1500])
        func found(_ text: String) -> Answer? {
            LocalAnswers.answer(for: text, now: now, zone: utc) ?? CurrencyAnswer.answer(for: text)
        }
        let plain = [
            "45x8", "11-2", "3*(4+5)", "80 + 15%", "255 in hex", "1920x1080", "12 km in miles", "20 usd in eur", "£33 €", "ba117", "ryr61fx",
            "flight ba 5", "1Z999AA10123456784", "unix 1700000000", "4 july 2030 in unix", "10-4", "12-25", "555-1234", "6/2", "1/2", "11 x 2", "2 x 4",
        ]
        let doubtful = AnswerCorpus.borderline + ["2026-12", "0x10", "12 km", "£33", "gbp eur", "ba 117", "3pm utc in tokyo", "#ff8800", "days to christmas"]
        let unled = plain.filter { found($0)?.leads != true }
        let led = doubtful.filter { found($0)?.leads == true }
        record(
            "command bar: sums, stated conversions, sizes, tight flight codes, parcels and keyed timestamps lead; nothing that reads both ways does",
            unled.isEmpty && led.isEmpty, "not leading: \(unled.joined(separator: ", ")) | leading: \(led.joined(separator: ", "))")
        let bar = CommandBarEngine(manager: manager)
        func barRows(_ text: String, autofill: CommandAutofill? = nil) -> [CommandItem] {
            bar.items(input: text, scope: nil, textHits: [], suggestions: [], autofill: autofill)
        }
        func leadsWithAnswer(_ item: CommandItem?) -> Bool {
            if case .answer = item?.kind { return true }
            return false
        }
        func isAction(_ item: CommandItem?) -> Bool {
            if case .action = item?.kind { return true }
            return false
        }
        let product = barRows("45x8"), hex = barRows("0x10"), completed = barRows("45x8", autofill: CommandAutofill(host: "45x8.selftest.example", completion: ".selftest.example"))
        record(
            "command bar: a plain product takes row 0 with the search under it; a hex number stays under the search; a completed host outranks both",
            leadsWithAnswer(product.first) && product.dropFirst().first?.isSearch == true && hex.first?.isSearch == true && leadsWithAnswer(hex.dropFirst().first)
                && completed.first?.url?.host() == "45x8.selftest.example" && completed.dropFirst().first?.isSearch == true && leadsWithAnswer(completed.dropFirst(2).first),
            "\(product.prefix(2).map(\.id)) | \(hex.prefix(2).map(\.id)) | \(completed.prefix(3).map(\.id))")
        let behind = bar.picked(product[0], of: product, modifiers: .command), flightRows = barRows("ba117")
        record(
            "command bar: with a modifier, ↵ on a leading product runs the search under it; a leading flight keeps its own page",
            behind.isSearch && leadsWithAnswer(bar.picked(product[0], of: product, modifiers: [])) && leadsWithAnswer(flightRows.first)
                && leadsWithAnswer(bar.picked(flightRows[0], of: flightRows, modifiers: .command)),
            "⌘↵ runs \(behind.id), flight rows \(flightRows.prefix(2).map(\.id))")
        let named = barRows("toggle sidebar"), partial = barRows("toggle side"), alias = barRows("collapse")
        record(
            "command bar: a command typed by its whole name takes row 0 with the search under it; part of the name or an alias doesn't",
            isAction(named.first) && named.first?.id.hasSuffix("toggle-sidebar") == true && named.dropFirst().first?.isSearch == true
                && partial.first?.isSearch == true && partial.contains(where: isAction) && alias.first?.isSearch == true,
            "\(named.prefix(2).map(\.id)) | \(partial.prefix(2).map(\.id)) | \(alias.prefix(2).map(\.id))")
        CurrencyAnswer.store(day: "", fetched: Date(), perEuro: nil)

        func local(_ region: String, _ inputs: [String]) -> [String] {
            Answer.$locale.withValue(Locale(identifier: region)) { inputs.map { answer($0)?.title ?? "nil" } }
        }
        let figures = ["1,5 + 2", "1,500 + 1", "1.234.567 + 1", "2.5 * 2"]
        let english = ["nil", "1,501", "nil", "5"]
        record(
            "answers: the decimal comma and grouping mark are the locale's, and a lone dot is a decimal point everywhere",
            local("en_GB", figures) == english && local("en_US", figures) == english && local("ja_JP", figures) == english
                && local("de_DE", figures) == ["3,5", "2,5", "1.234.568", "5"]
                && local("fr_FR", figures).map { $0.filter { $0.isNumber || $0 == "," } } == ["3,5", "2,5", "1234568", "5"],
            regions.map { "\($0) \(local($0, figures))" }.joined(separator: " "))
        let clocks = ["time in tokyo", "3pm in tokyo"]
        record(
            "answers: the clock is 12 or 24 hour as the region writes it",
            local("en_US", clocks).map { String($0.suffix(2)) } == ["PM", "AM"]
                && ["en_GB", "de_DE", "fr_FR", "ja_JP"].allSatisfy { local($0, clocks) == ["17:00", "0:00"] },
            regions.map { "\($0) \(local($0, clocks))" }.joined(separator: " "))
        let until = regions.map { local($0, ["days until 3/4/2027"])[0] }
        record(
            "answers: 3/4 is 3 April where the day comes first and 4 March where the month does",
            until == ["78 days", "48 days", "78 days", "78 days", "48 days"], until.joined(separator: " | "))
        let typed = regions.map { region in
            Answer.$locale.withValue(Locale(identifier: region)) { answer("1/11/23")?.parts.last?.value ?? "nil" }
        }
        let fullDate = Answer.$locale.withValue(Locale(identifier: "en_GB")) { answer("1/11/23")?.title ?? "nil" }
        record(
            "answers: a typed date is named in full, its day and month read in the order the region writes them",
            typed == ["2023-11-01", "2023-01-11", "2023-11-01", "2023-11-01", "2023-01-11"] && fullDate == "Wednesday, 1 November 2023",
            typed.joined(separator: " | ") + " | " + fullDate)
        let dated = AnswerCorpus.counted.enumerated().filter { $0.offset % 9 == 0 }.map(\.element) + [
            "1/11/23", "4 july 2030 to unix", "timestamp 1893456000", "age born 1987", "weekday of 4 july 2030", "when did ww2 end", "when was ww2",
            "how long ago was the moon landing", "day of the year", "next friday", "3 weeks from today", "2 days after 4 july 2030", "days until 4 july 2030",
        ]
        func written(_ region: String) -> [String] {
            Answer.$locale.withValue(Locale(identifier: region)) {
                pasts.map(past) + dated.map { query in
                    guard let found = answer(query), found.id != "chance" else { return "nil" }
                    return ([found.title, found.caption ?? ""] + found.parts.map { $0.label + $0.value }).joined(separator: " · ")
                }
            }
        }
        let calendars = ["th_TH": "buddhist", "fa_IR": "persian", "ar_SA": "islamic-umalqura", "ja_JP": "japanese", "zh_TW": "roc", "zh_CN": "chinese"]
        let misread = calendars.flatMap { region, calendar in
            let (own, gregorian) = (written("\(region)@calendar=\(calendar)"), written("\(region)@calendar=gregorian"))
            return zip(own, gregorian).filter { $0 != $1 }.map { "\(calendar): \($0) for \($1)" }
        }
        record(
            "answers: dates are counted and written in the Gregorian calendar on a Mac that uses another",
            misread.isEmpty, "\(misread.count) of \(dated.count * calendars.count): \(misread.prefix(4).joined(separator: " | "))")
        let iran = Answer.$locale.withValue(Locale(identifier: "fa_IR@calendar=persian")) { Answer.calendar(in: utc) }
        record(
            "answers: and the week still starts, and the weekend still falls, where the person's region has them",
            iran.identifier == .gregorian && iran.firstWeekday == 7 && iran.isDateInWeekend(now) && !iran.isDateInWeekend(now + 2 * 86400),
            "\(iran.identifier), first day \(iran.firstWeekday)")
        let homes = regions.map { region in
            Answer.$locale.withValue(Locale(identifier: region)) {
                ["$20", "20 eur"].map { CurrencyAnswer.query(in: $0)?.to ?? "nil" }.joined(separator: " ")
            }
        }
        record(
            "answers: money goes to the region's own currency",
            homes == ["GBP GBP", "EUR USD", "EUR USD", "EUR USD", "JPY JPY"], homes.joined(separator: " | "))

        let phrased = [
            "percent change from 50 to 75", "50 is what percent of 200", "what percent of 200 is 50", "20% tip on 45", "20% off 80",
            "1920x1080 ratio", "16:9 ratio", "12 mod 5", "2**10", "weekday of 4 july 2030",
        ]
        record(
            "answers: percentage change, share, tip and discount, a ratio in lowest terms, mod, ** and weekday of are read",
            local("en_GB", phrased) == ["+50%", "25%", "25%", "9", "64", "16:9", "nil", "2", "1,024", "Thursday"],
            local("en_GB", phrased).joined(separator: " | "))
        let bitwise = ["0xff & 0x0f", "1 << 10", "5 xor 3", "0xf0 | 0x0f", "~5", "0xff >> 4", "1 | 2 & 3", "1 << 70", "6 and 3", "at&t"]
        record(
            "answers: bit operations bind as C's do, over whole numbers that fit",
            local("en_GB", bitwise) == ["15", "1024", "6", "255", "-6", "15", "3", "nil", "nil", "nil"]
                && answer("0xff & 0x0f")?.caption == "0xF · 0b1111",
            local("en_GB", bitwise).joined(separator: " | "))
        record(
            "answers: a long span's weeks are grouped like its days",
            answer("days between 1 january 1900 and 31 december 2099")?.caption.contains("10,435 weeks 3 days") == true,
            answer("days between 1 january 1900 and 31 december 2099")?.caption ?? "nil")
        let stamps = ["unix 1700000000", "1700000000000 unix", "unix time", "4 july 2030 in unix", "1700000000", "unix 07700900123"]
        record(
            "answers: a Unix time in seconds or milliseconds is a date, a date is its Unix time, and digits alone are neither",
            stamps.map { answer($0)?.id == "timestamp" } == [true, true, true, true, false, false]
                && answer("unix 1700000000")?.caption == "2023-11-14T22:13:20Z" && answer("1700000000000 unix")?.caption == "2023-11-14T22:13:20Z"
                && answer("unix time")?.title == "1800000000" && answer("4 july 2030 in unix")?.title == "1909353600",
            stamps.map { "\(answer($0)?.title ?? "nil") [\(answer($0)?.caption ?? "")]" }.joined(separator: " | "))

        let stub = answersStub()
        guard let stub else { return record("answers: a loopback server starts", false) }
        let findPlace = PlaceAnswer.find
        let base = "http://127.0.0.1:\(stub.port)"
        WebAnswers.stub = base
        let lastPlace = UserDefaults.standard.string(forKey: "answersWeatherPlace")
        defer {
            WebAnswers.stub = nil
            LateAnswer.keeps = 600
            PlaceAnswer.find = findPlace
            CurrencyAnswer.store(day: "", fetched: now, perEuro: nil)
            UserDefaults.standard.set(lastPlace, forKey: "answersWeatherPlace")
            stub.close()
        }
        let profile = manager.currentProfile.id
        func sent(_ part: String) -> Int { stub.heads.count { $0.contains(part) } }

        let dropped = Task { await LateAnswer.weather(place: "oslo", sun: nil).answer(profile: profile) }
        dropped.cancel()
        _ = await dropped.value
        try? await Task.sleep(for: .milliseconds(500))
        record("answers: typing on before the pause ends sends nothing", stub.heads.isEmpty, "\(stub.heads.count) requests")

        let euros = await LateAnswer("20 usd in eur", web: true, unasked: false)?.answer(profile: profile)
        var copied = ""
        if case .copy(let text) = euros?.action { copied = text }
        let cachedRow = rows("20 usd in eur").first
        record(
            "answers: currency converts at the fetched rates, says whose and when, and then needs no request",
            copied == "16" && euros?.caption.contains("ECB rate") == true && sent("/v1/latest?base=EUR") == 1
                && LateAnswer("5 gbp in usd", web: true, unasked: false) == nil && isAnswer(cachedRow)
                && cachedRow?.title == euros?.title && stub.heads.count == 1,
            "\(euros?.title ?? "nil"), \(euros?.caption ?? "nil"), \(stub.heads.count) requests")

        let paris = await LateAnswer.weather(place: "paris", sun: nil).answer(profile: profile)
        let dusk = await LateAnswer.weather(place: "", sun: "sunset").answer(profile: profile)
        record(
            "answers: weather is a card for the place named, credited, and remembers the place",
            paris?.title.hasPrefix("8°") == true && paris?.caption.hasPrefix("Paris, France · Overcast") == true
                && paris?.isCard == true && paris?.body?.contains("Open-Meteo") == true && paris?.body?.contains("Rain") == true
                && dusk?.caption.hasPrefix("Sunset in Paris, France") == true && dusk?.isCard == false
                && sent("name=paris") == 1 && sent("name=Paris") == 1,
            "\(paris?.title ?? "nil"), \(paris?.caption ?? "nil"), \(dusk?.title ?? "nil"), \(dusk?.caption ?? "nil")")
        let gb = Locale(identifier: "en_GB")
        let past = await Answer.$locale.withValue(gb) {
            await LateAnswer.pastWeather(place: "paris", day: "2025-07-04").answer(profile: profile)
        }
        let archived = stub.heads.filter { $0.contains("/v1/archive") }
        record(
            "answers: past weather is the day's ERA5 high, low and sky, and sends only the place's coordinates and the day",
            past?.title == "28° / 14°C" && past?.caption == "Paris, France · Friday, 4 July 2025 · Overcast"
                && past?.body?.contains("ERA5") == true && archived.count == 1
                && past?.body?.contains("Rain 0 mm") == true
                && archived.allSatisfy { $0.contains("latitude=48.85") && $0.contains("start_date=2025-07-04") && !$0.contains("name=") },
            "\(past?.title ?? "nil"), \(past?.caption ?? "nil"), \(archived)")
        let airCard = await Answer.$locale.withValue(gb) { await LateAnswer.air(place: "paris", loose: false).answer(profile: profile) }
        let usCard = await Answer.$locale.withValue(Locale(identifier: "en_US")) {
            await LateAnswer.air(place: "", loose: false).answer(profile: profile)
        }
        let aired = stub.heads.filter { $0.contains("/v1/air-quality") }
        record(
            "answers: air quality is the region's index and band, its pollutants and any pollen, and sends only coordinates",
            airCard?.title == "AQI 62" && airCard?.caption == "Paris, France · Poor · European index" && usCard?.title == "AQI 85"
                && usCard?.caption.contains("Moderate · US index") == true && airCard?.body?.contains("PM2.5 37") == true
                && airCard?.body?.contains("Birch 12") == true && airCard?.body?.contains("Grass") == false && aired.count == 2
                && aired.allSatisfy { $0.contains("latitude=48.85") && !$0.contains("name=") },
            "\(airCard?.title ?? "nil"), \(airCard?.caption ?? "nil"), \(usCard?.caption ?? "nil"), \(airCard?.body ?? "nil")")
        let before2 = stub.heads.count
        let again = await LateAnswer.weather(place: "paris", sun: nil).answer(profile: profile)
        record("answers: an answer is kept ten minutes, so asking again sends nothing", again?.title == paris?.title && stub.heads.count == before2)
        UserDefaults.standard.set("Oslo", forKey: "answersWeatherPlace")
        let body = LateAnswer("body temperature", web: true, unasked: false)
        let bodyCard = await body?.answer(profile: profile)
        let parisHeat = await LateAnswer("paris temperature", web: true, unasked: false)?.answer(profile: profile)
        let kept = UserDefaults.standard.string(forKey: "answersWeatherPlace")
        record(
            "answers: `body temperature` is weather only if `body` is a town by that name, and `… temperature` never becomes the remembered place",
            body?.held(in: profile) == nil && bodyCard == nil && parisHeat?.title.hasPrefix("8°") == true && kept == "Oslo",
            "\(bodyCard?.title ?? "nil"), \(parisHeat?.title ?? "nil"), kept \(kept ?? "nil")")

        LateAnswer.keeps = 2
        let flightAsk = LateAnswer("ba117", web: true, unasked: false)
        let bare = LateAnswer.weather(place: "", sun: nil)
        _ = await flightAsk?.answer(profile: profile)
        _ = await bare.answer(profile: profile)
        let elsewhere = bare.held(in: UUID())?.isPending == true
        try? await Task.sleep(for: .milliseconds(150))
        let flightAged = flightAsk?.held(in: profile)?.isPending == true
        let bareKept = bare.held(in: profile)?.isPending == false
        _ = await LateAnswer.weather(place: "lyon", sun: nil).answer(profile: profile)
        let bareDropped = bare.held(in: profile)?.isPending == true
        LateAnswer.keeps = 0.1
        try? await Task.sleep(for: .milliseconds(150))
        _ = await LateAnswer.weather(place: "nice", sun: nil).answer(profile: profile)
        let pruned = LateAnswer.found.count
        LateAnswer.keeps = 600
        record(
            "answers: kept answers are per profile and pruned, a flight's position goes stale first, and `weather` asks again once the place moves",
            elsewhere && flightAged && bareKept && bareDropped && pruned == 1,
            "other profile \(elsewhere), flight aged \(flightAged), bare kept \(bareKept), dropped \(bareDropped), \(pruned) kept")

        let people = [
            "how old is paul mccartney", "days since freddie mercury died", "how long since freddie mercury's death", "when was paul mccartney born",
            "when did freddie mercury die", "how many years ago did freddie mercury die", "freddie mercury's birthday", "how old was freddie mercury when he died",
        ]
        let nobody = [
            "how old is the earth", "how old is someone born 1990", "how old am i", "how old is my dog", "age of empires", "ice age", "when is mum's birthday",
            "days since christmas", "how old is 4chan", "when did ww2 end",
        ]
        record(
            "answers: a person's age and dates are asked of Wikidata by name only for a question about a person, and never with the switch off",
            people.allSatisfy { if case .person? = LateAnswer($0, web: true, unasked: true) { true } else { false } }
                && nobody.allSatisfy { if case .person? = LateAnswer($0, web: true, unasked: true) { false } else { true } }
                && people.allSatisfy { LateAnswer($0, web: false, unasked: true) == nil && !WebAnswers.mayAsk($0, incognito: true) },
            "\(people.filter { PersonAnswer.request(in: $0) == nil }) | \(nobody.filter { PersonAnswer.request(in: $0) != nil })")
        let personBefore = stub.heads.count
        func person(_ name: String, _ ask: PersonAnswer.Ask) async -> String {
            let found = await Answer.$locale.withValue(Locale(identifier: "en_GB")) { await PersonAnswer.lookup(name, ask: ask, profile: profile, now: now, zone: utc) }
            return found.map { $0.title + " / " + $0.parts.map(\.value).joined(separator: ", ") } ?? "nil"
        }
        let lives = [
            await person("paul mccartney", .age), await person("freddie mercury", .age), await person("freddie mercury", .since(unit: "days", death: true)),
            await person("freddie mercury", .died), await person("paul mccartney", .died), await person("nobody at all", .age),
        ]
        let personHeads = stub.heads[personBefore...]
        let piped = await LateAnswer("days since freddie mercury died", web: true, unasked: false)?.answer(profile: profile)
        record(
            "answers: the count is made here from the dates Wikidata gives, names who was matched, skips a namesake that is no person, and sends the name alone",
            lives == [
                "84 years old / Paul McCartney, Thursday, 18 June 1942, Wikidata",
                "Died aged 45 / Freddie Mercury, Thursday, 5 September 1946, Sunday, 24 November 1991, Wikidata",
                "12,836 days / Freddie Mercury, Sunday, 24 November 1991, 1,833 weeks 5 days, 35 years 1 month 22 days, Wikidata",
                "Sunday, 24 November 1991 / Freddie Mercury, Aged 45, 12,836 days ago, Wikidata", "nil", "nil",
            ] && personHeads.count == 11 && personHeads.allSatisfy { !$0.contains("died") && !$0.contains("days") && !$0.contains("old") }
                && piped?.id == "person" && piped?.parts.first?.value == "Freddie Mercury" && piped?.leads == true,
            lives.joined(separator: " | ") + " | \(personHeads.count) requests | \(piped?.title ?? "nil")")

        let turing = await LateAnswer.wikipedia("alan turing", asked: true).answer(profile: profile)
        let unasked = await LateAnswer.wikipedia("alan turing", asked: false).answer(profile: profile)
        let loose = await LateAnswer.wikipedia("turing", asked: false).answer(profile: profile)
        var opens: URL?
        if case .open(let url) = turing?.action { opens = url }
        record(
            "answers: a Wikipedia card opens its article, and comes unasked only for an exact title",
            turing?.title == "Alan Turing" && turing?.body?.hasSuffix("computer science. He formalised the concepts of algorithm and computation.") == true && turing?.thumbnail != nil && turing?.trails == false
                && opens?.host() == "en.wikipedia.org" && unasked?.trails == true && loose == nil,
            "\(turing?.title ?? "nil"), unasked \(unasked?.title ?? "nil"), loose \(loose?.title ?? "nil")")
        let airborne = await LateAnswer("ba 117", web: true, unasked: false)?.answer(profile: profile)
        let parked = await LateAnswer("lh400", web: true, unasked: false)?.answer(profile: profile)
        var spellings: [Answer?] = []
        for typed in ["BA117", "BAW117", "flight baw 117"] { spellings.append(await LateAnswer(typed, web: true, unasked: false)?.answer(profile: profile)) }
        record(
            "answers: a flight's IATA number, its ICAO number and its callsign find the same aircraft",
            spellings.allSatisfy { $0?.isLive == true && $0?.body == "38,000 ft · 480 kt · adsb.lol" && $0?.caption == "British Airways" }
                && spellings.map { $0?.title } == ["BA117", "BAW117", "BAW117"] && sent("/v2/callsign/BAW117") >= 1 && sent("/v2/callsign/BA117") == 0,
            spellings.map { "\($0?.title ?? "nil") \($0?.body ?? "nil")" }.joined(separator: " | "))
        record(
            "answers: a flight in the air says how high and fast, and one that isn't still opens its track",
            airborne?.title == "BA117" && airborne?.caption == "British Airways" && airborne?.body == "38,000 ft · 480 kt · adsb.lol"
                && airborne?.isLive == true && airborne?.leg == nil
                && parked?.title == "LH400" && parked?.body == "Not heard as DLH400" && parked?.isLive == false && sent("/v2/callsign/DLH400") == 1,
            "\(airborne?.body ?? "nil") | \(parked?.body ?? "nil")")
        var unlisted: [Answer?] = []
        for typed in ["ba9876", "ba9875", "ba9874", "cr2032"] { unlisted.append(await LateAnswer(typed, web: true, unasked: false)?.answer(profile: profile)) }
        record(
            "answers: a flight number nobody lists shows nothing while it is looked up, then comes under the other rows if it is heard or has a route, and never otherwise",
            LateAnswer("ba9876", web: true, unasked: false)?.held(in: UUID()) == nil && unlisted[0]?.isLive == true && unlisted[0]?.trails == true
                && unlisted[1]?.body == "Not heard as BAW9875" && unlisted[1]?.trails == true && unlisted[2] == nil && unlisted[3] == nil && airborne?.trails == false,
            unlisted.map { $0?.body ?? "nil" }.joined(separator: " | "))
        let routed = await LateAnswer("ryr61fx", web: true, unasked: false)?.answer(profile: profile)
        var tracker: URL?
        if case .open(let url) = routed?.action { tracker = url }
        record(
            "answers: a flight with a known route is a card: aircraft type, both airports, how far along and how long to go",
            routed?.title == "RYR61FX" && routed?.caption == "Ryanair · B38M" && routed?.leg.map { $0.from == ("ACE", "Lanzarote Island") && $0.to == ("MAN", "Manchester") && (0.85...0.95).contains($0.done) } == true
                && routed?.body?.contains(" to go · about ") == true && routed?.body?.hasSuffix(" · 36,000 ft · 440 kt · adsb.lol") == true
                && tracker?.absoluteString == "https://www.flightradar24.com/RYR61FX" && sent("/routes/RY/RYR61FX.json") == 1,
            "\(routed?.caption ?? "nil") | \(routed?.leg.map { "\($0.from.code)→\($0.to.code) \($0.done)" } ?? "no leg") | \(routed?.body ?? "nil")")
        let photos = PlanePhoto.all, pictured = Set(photos.flatMap(\.types.keys))
        record(
            "answers: a live flight of a known type shows its picture, named and credited; an unknown type and a flight that isn't live show none",
            routed?.thumbnail != nil && routed?.plane == "Boeing 737 MAX 8" && routed?.credit?.hasPrefix("Boeing 737 MAX 8. Photo: ") == true && unlisted[0]?.thumbnail == nil && unlisted[0]?.credit == nil
                && unlisted[1]?.thumbnail == nil && photos.count >= 50 && pictured.count == photos.flatMap(\.types.keys).count
                && photos.allSatisfy { $0.image != nil && !$0.author.isEmpty && $0.link.absoluteString.hasPrefix("https://commons.wikimedia.org/wiki/File:") },
            "\(routed?.credit ?? "nil"), \(photos.count) photos of \(pictured.count) types, no picture: \(photos.filter { $0.image == nil }.map(\.id))")
        var degrees: [String] = []
        for (region, place) in zip(regions, ["leeds", "boston", "bonn", "lille", "osaka"]) {
            let before = stub.heads.count
            let found = await Answer.$locale.withValue(Locale(identifier: region)) {
                await LateAnswer.weather(place: place, sun: nil).answer(profile: profile)
            }
            let asked = stub.heads.dropFirst(before).joined()
            degrees.append(
                "\(found?.title.last ?? "-") \(asked.contains("temperature_unit=fahrenheit") ? "f" : "c") \(asked.contains("wind_speed_unit=mph") ? "mph" : "kmh")")
        }
        record(
            "answers: weather is asked for and shown in the region's degrees and wind speed",
            degrees == ["C c mph", "F f mph", "C c kmh", "C c kmh", "C c kmh"], degrees.joined(separator: " | "))

        LateAnswer.keeps = 0
        let beforeStale = stub.heads.count
        let asked2 = await LateAnswer.weather(place: "paris", sun: nil).answer(profile: profile)
        LateAnswer.keeps = 600
        record(
            "answers: past its ten minutes an answer is asked for again, not shown from memory",
            asked2 != nil && stub.heads.count > beforeStale, "\(stub.heads.count - beforeStale) requests")
        if let money = CurrencyAnswer.query(in: "20 usd in eur"), let flight = FlightAnswer.flight(in: "lh400") {
            let rates: [String: Double] = ["USD": 1.25, "EUR": 1]
            CurrencyAnswer.store(day: "2026-12-03", fetched: Date().addingTimeInterval(-23 * 3600), perEuro: rates)
            let dayOld = CurrencyAnswer.answer(money)
            CurrencyAnswer.store(day: "2026-12-03", fetched: Date().addingTimeInterval(-25 * 3600), perEuro: rates)
            record(
                "answers: rates over a day old convert nothing",
                dayOld != nil && CurrencyAnswer.answer(money) == nil, "23 h \(dayOld?.title ?? "nil"), 25 h \(CurrencyAnswer.answer(money)?.title ?? "nil")")

            let faults = [("offline", "http://127.0.0.1:1", "lyon"), ("429", base + "/429", "turin"), ("503", base + "/503", "porto"), ("slow", base + "/slow", "gdansk")]
            for (fault, address, place) in faults {
                WebAnswers.stub = address
                CurrencyAnswer.store(day: "", fetched: now, perEuro: nil)
                let started = Date()
                async let converted = LateAnswer.currency(money).answer(profile: profile)
                async let sky = LateAnswer.weather(place: place, sun: nil).answer(profile: profile)
                async let article = LateAnswer.wikipedia("grace hopper", asked: true).answer(profile: profile)
                async let plane = LateAnswer.flight(flight).answer(profile: profile)
                let got = await (converted, sky, article, plane)
                let took = Date().timeIntervalSince(started)
                WebAnswers.stub = base
                let after = await LateAnswer.weather(place: place, sun: nil).answer(profile: profile)
                record(
                    "answers: \(fault), every web row goes quietly, the flight keeps its link, and nothing of it is remembered",
                    got.0 == nil && got.1 == nil && got.2 == nil && got.3?.body == "Not heard as DLH400" && took < 3 && after != nil,
                    "\([got.0, got.1, got.2].map { $0?.title ?? "nil" }) flight \(got.3?.body ?? "nil"), \(String(format: "%.1f", took)) s, after \(after?.title ?? "nil")")
            }
        } else {
            record("answers: the failure records have a currency and a flight to ask for", false)
        }

        var mapsAsked = 0
        PlaceAnswer.find = { query in
            mapsAsked += 1
            return query == "atlantis" ? nil : PlaceAnswer.Spot(name: query.capitalized, address: "Champ de Mars, Paris", latitude: 48.8584, longitude: 2.2945)
        }
        let vpn: [String: Any] = ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "https", "host": "proxy.test", "port": 443]]]
        _ = await ExtensionProxyBridge.shared.handle(["artemisCompat": "setting.set", "name": "proxy", "value": vpn], from: "selftest", in: profile)
        let proxied = await LateAnswer("map of the eiffel tower", web: true, unasked: false)?.answer(profile: profile)
        let wasProxied = ExtensionProxyBridge.shared.activeProxy(in: profile) != nil
        ExtensionProxyBridge.shared.release(owner: "selftest", in: profile)
        record(
            "answers: a profile behind a proxy asks Apple Maps nothing, since MapKit can't take the proxy",
            wasProxied && proxied == nil && mapsAsked == 0 && ExtensionProxyBridge.shared.activeProxy(in: profile) == nil,
            "proxy \(wasProxied), \(proxied?.title ?? "nil"), \(mapsAsked) asked")
        let tower = await LateAnswer("map of the eiffel tower", web: true, unasked: false)?.answer(profile: profile)
        let route = await LateAnswer("directions to heathrow", web: true, unasked: false)?.answer(profile: profile)
        let nowhere = await LateAnswer("where is atlantis", web: true, unasked: false)?.answer(profile: profile)
        var links: [String] = []
        for found in [tower, route] { if case .open(let url) = found?.action { links.append(url.absoluteString) } }
        record(
            "answers: a place is a card that opens Maps there, or directions to it, and nothing when Maps finds none",
            tower?.title == "Eiffel Tower" && tower?.body == "Champ de Mars, Paris" && tower?.verb == "Open in Maps" && route?.verb == "Directions"
                && links == ["maps://?q=Eiffel%20Tower&ll=48.8584,2.2945", "maps://?daddr=48.8584,2.2945"] && nowhere == nil,
            "\(tower?.title ?? "nil") \(links) nowhere \(nowhere?.title ?? "nil")")

        func card(_ input: String) -> String {
            Answer.$locale.withValue(Locale(identifier: "en_GB")) { answer(input) }.map { found in
                ([found.title, found.caption] + found.parts.map { $0.label.isEmpty ? $0.value : "\($0.label) \($0.value)" }).joined(separator: " / ")
            } ?? "nil"
        }
        let yearless = british(["days since 4 july", "days until 4 july"])
        record("answers: a date without a year counts back for `since` and on for `until`", yearless == "195 days | 170 days", yearless)
        let centuries = british(["4/7/76", "4/7/37", "4/7/38", "how old is someone born 4/12/90", "1/11/23"])
        record(
            "answers: a two-digit year is at most ten years ahead, so `since` and ages count back",
            centuries == "Sunday, 4 July 1976 | Saturday, 4 July 2037 | Monday, 4 July 1938 | 36 years old | Wednesday, 1 November 2023", centuries)
        let atlas = ["capital of france", "what currency does peru use", "turkiye's currency", "which side of the road does japan drive on", "capital of bolivia"]
        let languages = card("what languages are spoken in south africa"), populous = card("japan population")
        let stateless = ["capital one", "area of a circle", "money heist", "france", "population growth", "language of love"]
        record(
            "answers: a country's facts are answered from the bundled Wikidata table, the asked one first and three others labelled, and nothing is sent",
            atlas.map { card($0).split(separator: " / ").prefix(2).joined(separator: " / ") } == [
                "Paris / France · Wikidata", "Peruvian sol (PEN) / Peru · Wikidata", "Turkish lira (TRY) / Turkey · Wikidata",
                "Drives on the left / Japan · Wikidata", "Sucre and La Paz / Bolivia · Wikidata",
            ] && card("capital of france").hasSuffix(" · Wikidata / France / Population in 2025 68,605,616 / Currency Euro (EUR)")
                && languages.hasSuffix(" / South Africa / 12 official languages / Capitals Pretoria and Bloemfontein")
                && populous.contains(" / Japan in 20") && !populous.contains("Population in") && stateless.allSatisfy { answer($0) == nil }
                && (atlas + ["japan population"]).allSatisfy { answer($0)?.id == "country" && answer($0)?.leads == true && LateAnswer($0, web: true, unasked: true) == nil },
            atlas.map(card).joined(separator: " | ") + " | " + languages + " | " + populous)
        let history = [
            "when did ww2 end", "when was ww2", "how long ago was the moon landing", "next olympics", "when was the battle of hastings",
            "when did the titanic sink", "how many days since 9/11", "when did the berlin wall fall",
        ]
        let nameless = ["ww2", "world war 2 movies", "when was titanic released", "next olympics tickets", "titanic"]
        record(
            "answers: an event's date is answered from the bundled Wikidata table, counted from now, and a bare name stays a search",
            history.map(card) == [
                "Sunday, 2 September 1945 / World War II · Wikidata / World War II / Ended 81 years ago",
                "1 September 1939\u{2009}–\u{2009}2 September 1945 / World War II · Wikidata / World War II / Lasted 6 years 1 day / Ended 81 years ago",
                "57 years 5 months 26 days / Apollo 11 Moon landing · Wikidata / Apollo 11 Moon landing / Sunday, 20 July 1969 / 20,998 days / 2,999 weeks 5 days",
                "1 year 5 months 29 days / 2028 Summer Olympics · Wikidata / 2028 Summer Olympics / Begins Friday, 14 July 2028 / 546 days / 78 weeks",
                "14 October 1066 / Battle of Hastings · Wikidata / Battle of Hastings / 960 years ago",
                "14\u{2009}–\u{2009}15 April 1912 / Sinking of the RMS Titanic · Wikidata / Sinking of the RMS Titanic / Lasted 1 day / Ended 114 years ago",
                "9,257 days / September 11 attacks · Wikidata / September 11 attacks / Tuesday, 11 September 2001 / 1,322 weeks 3 days / 25 years 4 months 4 days",
                "Thursday, 9 November 1989 / Fall of the Berlin Wall · Wikidata / Fall of the Berlin Wall / 37 years ago",
            ] && nameless.allSatisfy { answer($0) == nil }
                && history.allSatisfy { answer($0)?.id == "event" && LateAnswer($0, web: true, unasked: true) == nil },
            history.map(card).joined(separator: " | "))

        let askers = [
            "weather paris", "20 usd in eur", "wiki ada lovelace", "ba117", "map of paris", "what is a monad", "alan turing", "sunset in rome",
            "how old is paul mccartney", "days since freddie mercury died", "when was paul simon born", "baw117", "hv5123", "flight zb 401",
            "weather in rome on 4 july 2025", "air quality in delhi", "pollen",
        ]
        let switchedOn = UserDefaults.standard.object(forKey: WebAnswers.enabledKey)
        CurrencyAnswer.store(day: "", fetched: now, perEuro: nil)
        /// requests the answers path sends for everything in the corpus and every search that asks the web
        func leaks(incognito: Bool) async -> (asked: Int, sent: Int) {
            let before = stub.heads.count
            var asked = 0
            for query in AnswerCorpus.queries + AnswerCorpus.borderline + askers {
                let web = WebAnswers.isEnabled && WebAnswers.mayAsk(query, incognito: incognito)
                guard let late = LateAnswer(query, web: web, unasked: true) else { continue }
                asked += 1
                _ = await late.answer(profile: profile)
            }
            try? await Task.sleep(for: .milliseconds(300))
            return (asked, stub.heads.count - before)
        }
        UserDefaults.standard.set(false, forKey: WebAnswers.enabledKey)
        let off = await leaks(incognito: false)
        UserDefaults.standard.set(true, forKey: WebAnswers.enabledKey)
        let hidden = await leaks(incognito: true)
        UserDefaults.standard.set(switchedOn, forKey: WebAnswers.enabledKey)
        let open = askers.filter { LateAnswer($0, web: WebAnswers.mayAsk($0, incognito: false), unasked: true) != nil }
        record(
            "answers: with Instant answers from the web off, the whole corpus and every web search send nothing",
            off.sent == 0, "\(off.asked) local lookups, \(off.sent) requests")
        record(
            "answers: with it on, an incognito window sends nothing, where an ordinary one would ask for every web search",
            hidden.sent == 0 && open.count == askers.count, "\(hidden.asked) local lookups, \(hidden.sent) requests, ordinary asks \(open.count) of \(askers.count)")

        func percentile(_ sorted: [Double], _ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        var path: [(String, Double)] = []
        var keystroke: [Double] = []
        for _ in 0..<2 {
            path.removeAll()
            keystroke.removeAll()
            for query in AnswerCorpus.queries + AnswerCorpus.borderline {
                let start = CACurrentMediaTime()
                _ = LocalAnswers.answer(for: query) ?? CurrencyAnswer.answer(for: query)
                _ = LateAnswer(query, web: true, unasked: true)?.held(in: profile)
                let mid = CACurrentMediaTime()
                _ = engine.items(input: query, scope: nil, textHits: [], suggestions: [], answer: nil)
                path.append((query, (mid - start) * 1000))
                keystroke.append((CACurrentMediaTime() - mid) * 1000)
            }
        }
        let costs = path.map(\.1).sorted()
        let strokes = keystroke.sorted()
        let slow = path.filter { $0.1 > 4 }.map { "\($0.0) \(String(format: "%.2f", $0.1))" }
        func table(_ sorted: [Double]) -> String {
            String(format: "p50 %.3f, p95 %.3f, p99 %.3f, max %.3f ms", percentile(sorted, 0.5), percentile(sorted, 0.95), percentile(sorted, 0.99), sorted.last ?? 0)
        }
        note("perf: answers path over \(costs.count) searches: \(table(costs)); whole keystroke (engine.items): \(table(strokes))")
        record("perf: no search in the corpus costs the answers path over 4 ms", slow.isEmpty, slow.prefix(6).joined(separator: " | "))

        let trailing = engine.items(input: "alan turing", scope: nil, textHits: [], suggestions: ["a"], answer: unasked)
        let crowded = engine.items(
            input: "alan turing", scope: nil, textHits: [], suggestions: ["a", "b", "c", "d", "e", "f", "g"], answer: unasked)
        record(
            "answers: an unasked card goes under the rows, and only into room nothing else wanted",
            isAnswer(trailing.last) && !isAnswer(trailing.dropFirst().first)
                && trailing.reduce(0) { $0 + $1.rows } <= CommandBarEngine.rowLimit
                && crowded.reduce(0) { $0 + $1.rows } <= CommandBarEngine.rowLimit,
            "\(trailing.map(\.title)) crowded \(crowded.reduce(0) { $0 + $1.rows })")

        // a slice out of range or a number too large traps, so the run ends here instead of recording a failure
        let trapping = [
            "days between tomorrow and 5 may", "factors of 999999999999", "99999999999999999999h30 + 15 min", "99999999999999999999:30:00 in seconds",
        ]
        let partials = Set(
            (dates + spans + durations + moved + worked + phrased + pairs + units + askers + trapping).flatMap { text in
                let words = text.split(separator: " ")
                return text.indices.map { String(text[...$0]) }
                    + words.indices.map { gap in words.indices.filter { $0 != gap }.map { words[$0] }.joined(separator: " ") }
            })
        let read = partials.filter(fires).count
        record(
            "answers: every question half typed, or with a word missing, is read without a crash",
            partials.contains("days between and 5 may") && answer("days between and 5 may") == nil && read > 0
                && answer("factors of 99999999999")?.title.hasSuffix(", 99999999999") == true, "\(partials.count) texts, \(read) answered")

        let misses = ["zep", "github pull requests", "how to cook rice", "weather in paris today", "the time machine"]
        _ = misses.map { answer($0) }
        let started = Date()
        for _ in 0..<200 { for miss in misses { _ = answer(miss) } }
        let perMiss = Date().timeIntervalSince(started) / 1000 * 1000
        record("perf: answers add under 0.5ms to a keystroke", perMiss < 0.5, String(format: "%.3f ms", perMiss))
    }
}
#endif
