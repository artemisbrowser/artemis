// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// an answer worked out after the keystroke: a dictionary lookup, or one from the web
enum LateAnswer: Hashable {
    case define(String)
    case currency(CurrencyAnswer.Query)
    /// an empty place is wherever weather was last asked for; `loose` as `WeatherAnswer.place` gives it
    case weather(place: String, sun: String?, loose: Bool = false)
    /// `day` is `yyyy-MM-dd`, before today
    case pastWeather(place: String, day: String)
    case air(place: String, loose: Bool)
    /// `asked` is false when the query only happens to name an article
    case wikipedia(String, asked: Bool)
    /// `to` is a language code
    case translate(String, to: String)
    case place(String, directions: Bool)
    case flight(FlightAnswer.Flight)
    case person(String, PersonAnswer.Ask)

    /// `web` is false where nothing may leave the Mac; `unasked` allows a Wikipedia card nobody asked for
    init?(_ typed: String, web: Bool, unasked: Bool) {
        guard typed.utf8.count <= Answer.longest else { return nil }
        let typed = typed.trimmingCharacters(in: .whitespaces)
        let text = typed.lowercased()
        if let word = DictionaryAnswer.word(in: text) {
            self = .define(word)
        } else if let asked = TranslateAnswer.request(in: typed) {
            self = .translate(asked.text, to: asked.to)
        } else if !web {
            return nil
        } else if let query = CurrencyAnswer.query(in: text) {
            guard CurrencyAnswer.isStale else { return nil }
            self = .currency(query)
        } else if let asked = WeatherAnswer.past(in: text) {
            self = .pastWeather(place: asked.place, day: asked.day)
        } else if let asked = WeatherAnswer.air(in: text) {
            self = .air(place: asked.place, loose: asked.loose)
        } else if let asked = WeatherAnswer.place(in: text) {
            self = .weather(place: asked.place, sun: asked.sun, loose: asked.loose)
        } else if let flight = FlightAnswer.flight(in: text) {
            self = .flight(flight)
        } else if let asked = PlaceAnswer.request(in: text) {
            self = .place(asked.query, directions: asked.directions)
        } else if let asked = PersonAnswer.request(in: text), LocalAnswers.answer(for: text) == nil {
            self = .person(asked.name, asked.ask)
        } else if let topic = WikipediaAnswer.topic(in: text), LocalAnswers.answer(for: text) == nil {
            self = .wikipedia(topic, asked: true)
        } else if unasked, WikipediaAnswer.couldBeTopic(text), LocalAnswers.answer(for: text) == nil {
            self = .wikipedia(text, asked: false)
        } else {
            return nil
        }
    }

    /// seconds a web answer is shown again without asking
    static var keeps: TimeInterval = 600

    struct Asked: Hashable {
        let profile: Profile.ID
        let request: LateAnswer
    }

    /// a lookup that failed isn't here, so it is asked again; nothing older than `keeps` stays
    private(set) static var found: [Asked: (at: Date, answer: Answer)] = [:]

    /// a flight's position is kept a twentieth as long: 30 s
    private func remembered(in profile: Profile.ID) -> Answer? {
        let age = if case .flight = self { Self.keeps / 20 } else { Self.keeps }
        guard let hit = Self.found[Asked(profile: profile, request: self)], hit.at.timeIntervalSinceNow > -age else { return nil }
        return hit.answer
    }

    /// what the row shows until `answer` returns
    func held(in profile: Profile.ID) -> Answer? {
        if let remembered = remembered(in: profile) { return remembered }
        switch self {
        case .define(let word): return DictionaryAnswer.pending(word)
        case .currency(let query):
            return CurrencyAnswer.answer(query)
                ?? Answer(
                    id: "currency", title: "\(Answer.number(query.amount)) \(query.from)", caption: "Getting rates…",
                    art: .symbol("banknote"), action: .copy(""), isPending: true)
        case .weather(let place, nil, false), .pastWeather(let place, _):
            return Answer(
                id: "weather", title: "Weather", caption: place.capitalized, body: "", art: .symbol("cloud.sun"),
                action: .copy(""), isPending: true)
        case .weather: return nil
        case .air(let place, let loose):
            guard !loose else { return nil }
            return Answer(id: "air", title: "Air quality", caption: place.capitalized, body: "", art: .symbol("aqi.medium"), action: .copy(""), isPending: true)
        case .translate: return nil
        case .flight(let flight):
            guard flight.isLikely else { return nil }
            var card = FlightAnswer.answer(flight)
            card.isPending = true
            return card
        case .place(let query, _):
            return Answer(
                id: "place", title: query.capitalized, caption: "", body: "", art: .symbol("mappin.and.ellipse"),
                action: .copy(""), isPending: true)
        case .person(let name, _):
            return Answer(id: "person", title: name.capitalized, caption: "Wikidata", art: .symbol("person"), action: .copy(""), isPending: true)
        case .wikipedia(let topic, let asked):
            guard asked else { return nil }
            return Answer(
                id: "wikipedia", title: topic.capitalized, caption: "Wikipedia", body: "", art: .symbol("book.closed"),
                action: .copy(""), isPending: true)
        }
    }

    /// waits out the typing pause, so a cancelled task has sent nothing
    func answer(profile: Profile.ID) async -> Answer? {
        if let remembered = remembered(in: profile) { return remembered }
        let pause =
            switch self {
            case .define: 80
            case .translate: 250
            default: 350
            }
        try? await Task.sleep(for: .milliseconds(pause))
        guard !Task.isCancelled else { return nil }
        let answer: Answer?
        switch self {
        case .define(let word): return await DictionaryAnswer.lookup(word)
        case .translate(let text, let code): return await TranslateAnswer.lookup(text, to: code)
        case .flight(let flight):
            var card = await FlightAnswer.live(flight, profile: profile)
            if !flight.isLikely {
                if card == nil, await FlightAnswer.route(flight, profile: profile) != nil { card = FlightAnswer.answer(flight) }
                // nothing was shown while asking, so it lands under the rows already there
                card?.trails = true
            }
            answer = card
        case .place(let query, let directions): answer = await PlaceAnswer.lookup(query, directions: directions, profile: profile)
        case .currency(let query):
            await CurrencyAnswer.refresh(profile: profile)
            return CurrencyAnswer.answer(query)
        case .weather(let place, let sun, let loose): answer = await WeatherAnswer.lookup(place: place, sun: sun, loose: loose, profile: profile)
        case .pastWeather(let place, let day): answer = await WeatherAnswer.lookup(place: place, day: day, profile: profile)
        case .air(let place, let loose): answer = await WeatherAnswer.air(place: place, loose: loose, profile: profile)
        case .person(let name, let ask): answer = await PersonAnswer.lookup(name, ask: ask, profile: profile)
        case .wikipedia(let topic, let asked): answer = await WikipediaAnswer.lookup(topic, asked: asked, profile: profile)
        }
        guard !Task.isCancelled else { return nil }
        if let answer {
            // a place named for weather becomes the default, so `weather` alone asks again
            let moved = if case .weather(let place, _, false) = self { !place.isEmpty } else { false }
            Self.found = Self.found.filter { asked, hit in
                if moved, case .weather("", _, _) = asked.request { return false }
                return hit.at.timeIntervalSinceNow > -Self.keeps
            }
            Self.found[Asked(profile: profile, request: self)] = (Date(), answer)
        }
        if case .flight(let flight) = self, flight.isLikely { return answer ?? FlightAnswer.answer(flight) }
        return answer
    }
}
