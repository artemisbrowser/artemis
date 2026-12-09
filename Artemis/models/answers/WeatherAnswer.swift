// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// now, today and tomorrow from Open-Meteo, for a place named or the one last asked about
enum WeatherAnswer {
    /// an API's number as a whole one to show; a non-finite or absurd value can't trap the conversion
    private nonisolated static func whole(_ value: Double) -> Int { value.isFinite ? Int(min(max(value, -1e6), 1e6).rounded()) : 0 }

    private nonisolated static let leads = [
        "weather in ", "weather for ", "weather ", "forecast for ", "forecast in ", "forecast ", "temperature in ",
    ]
    private nonisolated static let tails = [" weather", " forecast", " temperature"]
    /// what follows "weather" in a search that isn't asking for one
    private nonisolated static let others: Set<String> = [
        "app", "apps", "radar", "channel", "map", "maps", "station", "widget", "api", "underground", "balloon", "vane", "band", "girls", "under",
    ]

    /// the place asked about, empty for "here", `sunrise` or `sunset` when that's the question,
    /// and whether it came before `forecast` or `temperature` (`body temperature`), so it must geocode to a town of that name
    nonisolated static func place(in text: String) -> (place: String, sun: String?, loose: Bool)? {
        var place: Substring
        var sun: String?
        var loose = false
        if let named = ["sunrise", "sunset"].first(where: text.hasPrefix) {
            sun = named
            place = text.dropFirst(named.count)
            // `sunset boulevard` names something; a place follows `in` or `at`
            guard place.isEmpty || [" in ", " at ", " time", " today", " tonight", " tomorrow"].contains(where: place.hasPrefix)
            else { return nil }
        } else if let lead = leads.first(where: text.hasPrefix) {
            place = text.dropFirst(lead.count)
        } else if let tail = tails.first(where: text.hasSuffix) {
            (place, loose) = (text.dropLast(tail.count), tail != " weather")
        } else if text == "weather" || text == "forecast" {
            place = ""
        } else {
            return nil
        }
        var words = place.split(separator: " ")
        words.removeAll { ["in", "at", "for", "time", "today", "tonight", "tomorrow", "now", "forecast", "weather", "report"].contains($0) }
        // `on` names a day, which `past(in:)` reads
        guard words.count <= 4, words.first != "on", !words.contains(where: { others.contains(String($0)) }),
            words.allSatisfy({ $0.allSatisfy { $0.isLetter || "-',.".contains($0) } })
        else { return nil }
        return (words.joined(separator: " "), sun, loose && !words.isEmpty)
    }

    private nonisolated static let pasts = ["what was the weather like", "what was the weather", "how was the weather", "weather"]

    /// `weather in paris yesterday`, `what was the weather like on 4 july 2025 in rome`: the place and the day, `yyyy-MM-dd`
    nonisolated static func past(in text: String, now: Date = Date()) -> (place: String, day: String)? {
        guard let opener = pasts.first(where: text.hasPrefix) else { return nil }
        var (place, phrase) = (" " + text.dropFirst(opener.count).trimmingCharacters(in: .whitespaces), "")
        if place.hasSuffix(" yesterday") || place.hasPrefix(" yesterday ") {
            (place, phrase) = (place.replacingOccurrences(of: " yesterday", with: ""), "yesterday")
        } else if let on = place.range(of: " on ", options: .backwards) {
            (place, phrase) = (String(place[..<on.lowerBound]), String(place[on.upperBound...]))
            if let into = phrase.range(of: " in ") { (place, phrase) = (place + " " + phrase[into.upperBound...], String(phrase[..<into.lowerBound])) }
        } else {
            return nil
        }
        let words = place.split(separator: " ").filter { !["in", "at", "for", "like"].contains($0) }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard words.count <= 4, words.allSatisfy({ $0.allSatisfy { $0.isLetter || "-',.".contains($0) } }),
            let day = DateAnswer.date(phrase, today: today, calendar: calendar, future: false), day < today,
            calendar.component(.year, from: day) >= 1940
        else { return nil }
        return (words.joined(separator: " "), day.formatted(Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()))
    }

    private nonisolated static let airLeads = ["air quality in ", "air quality for ", "air quality ", "aqi in ", "aqi for ", "aqi ", "pollen count in ", "pollen in "]
    private nonisolated static let airTails = [" air quality", " aqi", " pollen count", " pollen"]
    /// words around "air quality" or "pollen" in a search that isn't asking for it
    private nonisolated static let airOthers: Set<String> = [
        "index", "monitor", "monitors", "app", "map", "maps", "forecast", "sensor", "sensors", "purifier", "level", "levels", "chart", "allergy",
        "allergies", "test", "meter", "meaning", "definition", "calculator", "scale", "what", "is", "best", "worst", "good", "bad", "indoor",
        "outdoor", "car", "home", "house", "office", "grass", "tree", "weed", "ragweed", "birch", "oak", "bees", "explained",
    ]

    /// `air quality in delhi`, `london aqi`, `pollen`: the place, empty for "here", and whether it came without `in`,
    /// so it must geocode to a town of that name as `place(in:)` has it
    nonisolated static func air(in text: String) -> (place: String, loose: Bool)? {
        var place: Substring
        var loose = false
        if let lead = airLeads.first(where: text.hasPrefix) {
            (place, loose) = (text.dropFirst(lead.count), !lead.hasSuffix("in ") && !lead.hasSuffix("for "))
        } else if let tail = airTails.first(where: text.hasSuffix) {
            (place, loose) = (text.dropLast(tail.count), true)
        } else if ["air quality", "aqi", "pollen", "pollen count"].contains(text) {
            place = ""
        } else {
            return nil
        }
        let words = place.split(separator: " ").filter { !["in", "at", "for", "today", "now", "the", "near", "me", "here"].contains($0) }
        guard words.count <= 4, !words.contains(where: { airOthers.contains(String($0)) }),
            words.allSatisfy({ $0.allSatisfy { $0.isLetter || "-',.".contains($0) } })
        else { return nil }
        return (words.joined(separator: " "), loose && !words.isEmpty)
    }

    private static let placeKey = "answersWeatherPlace"

    /// WMO weather codes
    private static func sky(_ code: Int, isDay: Bool = true) -> (name: String, symbol: String) {
        switch code {
        case 0, 1: (code == 0 ? "Clear" : "Mostly clear", isDay ? "sun.max" : "moon.stars")
        case 2: ("Partly cloudy", isDay ? "cloud.sun" : "cloud.moon")
        case 3: ("Overcast", "cloud")
        case 45, 48: ("Fog", "cloud.fog")
        case 51...57: ("Drizzle", "cloud.drizzle")
        case 61...67: ("Rain", "cloud.rain")
        case 71...77, 85, 86: ("Snow", "cloud.snow")
        case 80...82: ("Showers", "cloud.heavyrain")
        case 95...99: ("Thunderstorm", "cloud.bolt.rain")
        default: ("", "cloud")
        }
    }

    /// `2026-12-04T08:26`, local to the place, as the user's clock would show it
    private static func clock(_ stamp: String?) -> String {
        guard let stamp, let date = try? Date(stamp + ":00Z", strategy: .iso8601) else { return "" }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Answer.locale, timeZone: .gmt))
    }

    private struct Spot {
        let name: String
        /// the name and its country
        let full: String
        let latitude: String
        let longitude: String
    }

    /// the place named, or the one weather was last asked for; a `loose` one must be a town of that very name
    private static func locate(_ place: String, loose: Bool, profile: Profile.ID) async -> Spot? {
        let asked = place.isEmpty
            ? UserDefaults.standard.string(forKey: placeKey)
                ?? TimeZone.current.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? ""
            : place
        guard !asked.isEmpty,
            let found = await WebAnswers.json(
                WebAnswers.geocoding + "/v1/search", ["name": asked, "count": "1", "language": "en", "format": "json"],
                profile: profile),
            let spot = (found["results"] as? [[String: Any]])?.first,
            let name = spot["name"] as? String, let latitude = spot["latitude"] as? Double,
            let longitude = spot["longitude"] as? Double,
            !loose || name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) == asked && spot["population"] as? Int ?? 0 >= 10_000
        else { return nil }
        return Spot(
            name: name, full: [name, spot["country"] as? String].compactMap { $0 }.joined(separator: ", "),
            latitude: String(format: "%.2f", latitude), longitude: String(format: "%.2f", longitude))
    }

    static func lookup(place: String, sun: String?, loose: Bool, profile: Profile.ID) async -> Answer? {
        guard let spot = await locate(place, loose: loose, profile: profile) else { return nil }
        let fahrenheit = UnitTemperature(forLocale: Answer.locale) == .fahrenheit
        let miles = Answer.locale.measurementSystem != .metric
        guard
            let reply = await WebAnswers.json(
                WebAnswers.forecast + "/v1/forecast",
                [
                    "latitude": spot.latitude, "longitude": spot.longitude,
                    "current": "temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m",
                    "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,precipitation_probability_max",
                    "timezone": "auto", "forecast_days": "2", "temperature_unit": fahrenheit ? "fahrenheit" : "celsius",
                    "wind_speed_unit": miles ? "mph" : "kmh",
                ], profile: profile),
            let current = reply["current"] as? [String: Any], let daily = reply["daily"] as? [String: Any],
            let now = current["temperature_2m"] as? Double, let code = current["weather_code"] as? Int,
            let highs = daily["temperature_2m_max"] as? [Double], let lows = daily["temperature_2m_min"] as? [Double],
            let codes = daily["weather_code"] as? [Int], highs.count == 2, lows.count == 2, codes.count == 2,
            let url = URL(string: "https://weather.com/weather/today/l/\(spot.latitude),\(spot.longitude)")
        else { return nil }
        if !place.isEmpty, !loose { UserDefaults.standard.set(spot.name, forKey: placeKey) }

        func degrees(_ value: Double?) -> String { value.map { "\(whole($0))°" } ?? "" }
        let sunrise = clock((daily["sunrise"] as? [String])?.first), sunset = clock((daily["sunset"] as? [String])?.first)
        if let sun {
            let rises = sun == "sunrise"
            return Answer(
                id: "weather", title: rises ? sunrise : sunset,
                caption: "\(rises ? "Sunrise" : "Sunset") in \(spot.full) · \(rises ? "sunset \(sunset)" : "sunrise \(sunrise)") · Open-Meteo",
                art: .symbol(rises ? "sunrise" : "sunset"), action: .open(url))
        }
        let sky = sky(code, isDay: current["is_day"] as? Int != 0)
        let rain = (daily["precipitation_probability_max"] as? [Int])?.first
        let wind = (current["wind_speed_10m"] as? Double).map { "Wind \(whole($0)) \(miles ? "mph" : "km/h")" }
        let today = ["High \(degrees(highs[0]))", "Low \(degrees(lows[0]))", rain.map { "Rain \($0)%" }, wind]
        let later = ["Tomorrow \(degrees(highs[1])) / \(degrees(lows[1])) \(Self.sky(codes[1]).name)", "Sunset \(sunset)", "Open-Meteo"]
        return Answer(
            id: "weather", title: degrees(now) + (fahrenheit ? "F" : "C"),
            caption: [spot.full, sky.name, "feels \(degrees(current["apparent_temperature"] as? Double))"]
                .filter { !$0.isEmpty }.joined(separator: " · "),
            body: today.compactMap { $0 }.joined(separator: " · ") + "\n" + later.joined(separator: " · "),
            art: .symbol(sky.symbol), action: .open(url))
    }
    /// a past day's high, low, sky, rain and wind from the ERA5 reanalysis
    static func lookup(place: String, day: String, profile: Profile.ID) async -> Answer? {
        guard let spot = await locate(place, loose: false, profile: profile) else { return nil }
        let fahrenheit = UnitTemperature(forLocale: Answer.locale) == .fahrenheit
        let miles = Answer.locale.measurementSystem != .metric
        let inches = Answer.locale.measurementSystem == .us
        guard
            let reply = await WebAnswers.json(
                WebAnswers.archive + "/v1/archive",
                [
                    "latitude": spot.latitude, "longitude": spot.longitude, "start_date": day, "end_date": day,
                    "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,wind_speed_10m_max",
                    "timezone": "auto", "temperature_unit": fahrenheit ? "fahrenheit" : "celsius",
                    "wind_speed_unit": miles ? "mph" : "kmh", "precipitation_unit": inches ? "inch" : "mm",
                ], profile: profile),
            let daily = reply["daily"] as? [String: Any],
            let high = (daily["temperature_2m_max"] as? [Double])?.first, let low = (daily["temperature_2m_min"] as? [Double])?.first,
            let code = (daily["weather_code"] as? [Int])?.first,
            let date = try? Date(day + "T12:00:00Z", strategy: .iso8601)
        else { return nil }
        let sky = sky(code)
        let title = "\(whole(high))° / \(whole(low))°" + (fahrenheit ? "F" : "C")
        let rain = (daily["precipitation_sum"] as? [Double])?.first.map { "Rain \(Answer.number($0, digits: inches ? 2 : 1)) \(inches ? "in" : "mm")" }
        let wind = (daily["wind_speed_10m_max"] as? [Double])?.first.map { "Wind up to \(whole($0)) \(miles ? "mph" : "km/h")" }
        let spoken = date.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.wide).day().month(.wide).year().locale(Answer.locale))
        return Answer(
            id: "weather", title: title, caption: [spot.full, spoken, sky.name].filter { !$0.isEmpty }.joined(separator: " · "),
            body: ["High \(whole(high))°", "Low \(whole(low))°", rain, wind].compactMap { $0 }.joined(separator: " · ")
                + "\nERA5 reanalysis · Open-Meteo",
            art: .symbol(sky.symbol), action: .copy(title))
    }

    /// the air now: the region's index and its band, the pollutants behind it, and pollen where it's measured
    static func air(place: String, loose: Bool, profile: Profile.ID) async -> Answer? {
        guard let spot = await locate(place, loose: loose, profile: profile) else { return nil }
        let american = Answer.locale.region == .unitedStates
        let pollens = ["grass_pollen": "Grass", "birch_pollen": "Birch", "ragweed_pollen": "Ragweed", "olive_pollen": "Olive"]
        guard
            let reply = await WebAnswers.json(
                WebAnswers.air + "/v1/air-quality",
                [
                    "latitude": spot.latitude, "longitude": spot.longitude, "timezone": "auto",
                    "current": "european_aqi,us_aqi,pm2_5,pm10,nitrogen_dioxide,ozone," + pollens.keys.sorted().joined(separator: ","),
                ], profile: profile),
            let current = reply["current"] as? [String: Any],
            let index = current[american ? "us_aqi" : "european_aqi"] as? Double
        else { return nil }
        // US EPA and European Environment Agency bands
        let bands =
            american
            ? [(50.0, "Good", "aqi.low"), (100, "Moderate", "aqi.medium"), (150, "Unhealthy for sensitive groups", "aqi.medium"),
                (200, "Unhealthy", "aqi.high"), (300, "Very unhealthy", "aqi.high"), (.infinity, "Hazardous", "aqi.high")]
            : [(20.0, "Good", "aqi.low"), (40, "Fair", "aqi.low"), (60, "Moderate", "aqi.medium"), (80, "Poor", "aqi.medium"),
                (100, "Very poor", "aqi.high"), (.infinity, "Extremely poor", "aqi.high")]
        guard let band = bands.first(where: { index <= $0.0 }) else { return nil }
        let title = "AQI \(whole(index))"
        let gases = [("pm2_5", "PM2.5"), ("pm10", "PM10"), ("nitrogen_dioxide", "NO₂"), ("ozone", "Ozone")].compactMap { key, name in
            (current[key] as? Double).map { "\(name) \(whole($0))" }
        }
        let pollen = pollens.sorted { $0.key < $1.key }.compactMap { key, name in
            (current[key] as? Double).flatMap { $0 > 0 ? "\(name) \(whole($0))" : nil }
        }
        return Answer(
            id: "air", title: title, caption: [spot.full, band.1, american ? "US index" : "European index"].joined(separator: " · "),
            body: (gases.isEmpty ? "" : gases.joined(separator: " · ") + " µg/m³\n")
                + (pollen.isEmpty ? "" : "Pollen " + pollen.joined(separator: " · ") + " grains/m³ · ") + "CAMS · Open-Meteo",
            art: .symbol(band.2), action: .copy(title))
    }
}
