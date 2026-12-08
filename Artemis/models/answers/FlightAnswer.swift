// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreLocation
import Foundation

/// a flight number or callsign, as a card that opens its live track; airborne flights say where they are
nonisolated enum FlightAnswer {
    struct Flight: Hashable, Sendable {
        /// as typed and tidied: `BA117`, or the callsign again
        let code: String
        let callsign: String
        let airline: String
        /// typed tight or after "flight", so it's no search
        let leads: Bool
    }

    private struct Airline {
        let icao: String
        let name: String
        /// heard often enough that `ba 117` with a space means the flight
        let major: Bool
    }

    /// airlines by lowercased IATA code and by lowercased ICAO prefix, from `table`
    private static let airlines: (iata: [String: Airline], icao: [String: Airline]) = {
        var iata: [String: Airline] = [:], icao: [String: Airline] = [:]
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 3)
            guard fields.count == 4 else { continue }
            let airline = Airline(icao: String(fields[0]), name: String(fields[3]), major: fields[2] == "M")
            icao[airline.icao.lowercased()] = airline
            if fields[1] != "-" { iata[fields[1].lowercased()] = airline }
        }
        return (iata, icao)
    }()

    /// codes that with a number are more often something else: `ai 2027`, `os 26`, `to 1000`
    private static let words: Set<String> = [
        "ai", "os", "as", "la", "am", "th", "sa", "et", "ca", "mu", "ga", "tk", "sk", "az", "u2", "w6", "at", "by", "co", "de", "en", "or",
        "to", "up", "us", "ho", "hu", "oo", "ad", "ec", "fl", "pc", "st", "sc", "fx", "ds", "ix", "ts", "va", "gb", "mm", "cm", "ok", "ms",
        "no", "pt", "tv", "in", "is", "it", "me", "of", "on", "we", "he", "do", "go", "be", "id", "pm", "kb", "mb", "ed", "km", "ft", "es",
    ]

    /// callsign prefixes that with digits alone are more often something else: `ces 2027`, `asa 400`
    private static let wordy: Set<String> = [
        "fin", "lot", "tap", "bel", "ces", "mas", "eth", "lan", "sas", "ana", "ava", "uae", "sia", "kal", "tha", "asa", "aar", "gia",
        "anz", "cca", "aic", "dal",
    ]

    /// `ba117`, `flight ba 5`, `baw117` or a callsign `ryr61fx`: an airline's code, then a digit and up to three more
    /// letters or digits. without "flight" a number takes three or four digits and a callsign three or four characters,
    /// and only a major airline may be typed with a space; a minor one's digits-only callsign needs "flight"
    static func flight(in text: String) -> Flight? {
        let named = text.hasPrefix("flight ")
        let compact = String((named ? text.dropFirst(7) : Substring(text)).filter { $0 != " " })
        guard (3...7).contains(compact.utf8.count), compact.utf8.count == compact.count else { return nil }
        let tight = !text.contains(" "), leads = named || tight
        let digits = compact.dropFirst(2)
        if digits.count <= 4, digits.allSatisfy(\.isWholeNumber), let number = Int(digits), let airline = airlines.iata[String(compact.prefix(2))],
            named || (digits.count >= 3 && !words.contains(String(compact.prefix(2))) && (tight || airline.major)) {
            return Flight(code: compact.prefix(2).uppercased() + String(number), callsign: airline.icao + String(number), airline: airline.name, leads: leads)
        }
        let prefix = String(compact.prefix(3)), rest = compact.dropFirst(3)
        guard let airline = airlines.icao[prefix], rest.first?.isWholeNumber == true, rest.count <= 4,
            rest.allSatisfy({ $0.isLetter || $0.isWholeNumber }),
            named || (rest.count >= 3 && (tight || airline.major)
                && Int(rest).map({ airline.major && !wordy.contains(prefix) && !(1900...2099).contains($0) }) ?? true)
        else { return nil }
        return Flight(code: compact.uppercased(), callsign: compact.uppercased(), airline: airline.name, leads: leads)
    }

    /// `live`, `leg` and the aircraft's `type` are known once the flight is heard
    static func answer(_ flight: Flight, live: String? = nil, leg: Answer.Leg? = nil, type: String? = nil) -> Answer {
        let page = flight.code == flight.callsign ? flight.callsign : "data/flights/" + flight.code.lowercased()
        var answer = Answer(
            id: "flight", title: flight.code, caption: [flight.airline, type].compactMap(\.self).joined(separator: " · "),
            body: live ?? "Not heard as \(flight.callsign)", art: .symbol("airplane"),
            action: .open(URL(string: "https://www.flightradar24.com/" + page) ?? URL(filePath: "/")), label: "Track",
            leads: flight.leads)
        (answer.leg, answer.isLive) = (leg, live != nil)
        return answer
    }

    /// nil when the flight isn't in the air, or isn't being heard
    @MainActor static func live(_ flight: Flight, profile: Profile.ID) async -> Answer? {
        guard let reply = await WebAnswers.json(WebAnswers.flights + "/v2/callsign/" + flight.callsign, [:], profile: profile),
            let craft = (reply["ac"] as? [[String: Any]])?.first, let speed = craft["gs"] as? Double, (0...1e4).contains(speed)
        else { return nil }
        var facts = [(craft["alt_baro"] as? Double).map { "\(Answer.number($0, digits: 0)) ft" } ?? "On the ground", "\(Int(speed.rounded())) kt"]
        var leg: Answer.Leg?
        let folder = flight.callsign.prefix(2)
        if let lat = craft["lat"] as? Double, let lon = craft["lon"] as? Double,
            let route = await WebAnswers.json(WebAnswers.routes + "/routes/\(folder)/\(flight.callsign).json", [:], profile: profile),
            let stops = (route["_airports"] as? [[String: Any]])?.compactMap(Airport.init), stops.count >= 2 {
            let here = CLLocation(latitude: lat, longitude: lon)
            /// metres the plane is off the straight line between two stops
            func stray(_ from: Airport, _ to: Airport) -> Double {
                from.at.distance(from: here) + to.at.distance(from: here) - from.at.distance(from: to.at)
            }
            // a route of several stops: the plane is on the leg it strays from least
            let (from, to) = zip(stops, stops.dropFirst()).min { stray($0.0, $0.1) < stray($1.0, $1.1) } ?? (stops[0], stops[1])
            let left = to.at.distance(from: here), flown = from.at.distance(from: here)
            leg = Answer.Leg(from: (from.code, from.city), to: (to.code, to.city), done: flown / max(1, flown + left))
            let far = Measurement(value: left, unit: UnitLength.meters)
                .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0))).locale(Answer.locale))
            facts.insert("\(far) to go", at: 0)
            // a knot is 1852 m an hour
            if speed > 50 {
                let time = Duration.seconds(left / (speed * 1852) * 3600)
                    .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(Answer.locale))
                facts.insert("about \(time)", at: 1)
            }
        }
        return answer(flight, live: (facts + ["adsb.lol"]).joined(separator: " · "), leg: leg, type: craft["t"] as? String)
    }

    private struct Airport {
        let code: String
        let city: String
        let at: CLLocation

        init?(_ json: [String: Any]) {
            guard let code = json["iata"] as? String ?? json["icao"] as? String, let city = json["location"] as? String,
                let lat = json["lat"] as? Double, let lon = json["lon"] as? Double
            else { return nil }
            (self.code, self.city, at) = (code, city, CLLocation(latitude: lat, longitude: lon))
        }
    }
}
