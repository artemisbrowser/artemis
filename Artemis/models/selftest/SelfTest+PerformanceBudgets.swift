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
    /// budgets, not benchmarks: each of these runs on a path the user waits on,
    /// and the numbers are loose enough not to flake but tight enough that a
    /// regression (an accidental O(n²), a lost cache) trips them
    static func testPerformanceBudgets(manager: TabManager) async {
        // wait out the blocker's background compile, or the timings measure the machine
        await ContentBlocker.shared.waitForIdle()
        for _ in 0..<40 where ContentBlocker.shared.isUpdating {
            try? await Task.sleep(for: .milliseconds(250))
        }
        // and let the run loop settle after the layout passes above
        try? await Task.sleep(for: .milliseconds(500))

        // command-bar typing: history is searched and ranked on every keystroke, so each
        // keystroke of a word is timed against a profile-sized trail this test owns
        let history = HistoryStore(
            fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("selftest-perf-history.json"),
            entries: historyFixture())
        var searchTime = 0.0, rankTime = 0.0
        for length in 1...6 {
            let typed = String("github".prefix(length))
            let needle = CommandMatcher.needle(typed), mask = CommandMatcher.mask(needle)
            searchTime = max(searchTime, measure(iterations: 5) { _ = HistoryStore.search(typed, in: [history]) })
            rankTime = max(
                rankTime,
                measure(iterations: 5) { _ = history.rankedMatches(needle, mask: mask, limit: 12) })
        }
        // a Debug build runs this path many times slower; a lost cache or an O(n²) still overshoots its budget
        #if DEBUG
            let budget = 0.08
        #else
            let budget = 0.008
        #endif
        record(
            "perf: history search keeps to its keystroke budget",
            max(searchTime, rankTime) < budget,
            "slowest keystroke: search \(ms(searchTime)), ranking \(ms(rankTime)) over "
                + "\(history.entries.count) entries, budget \(ms(budget))")

        // every navigation and tab move schedules one of these
        let snapshotTime = measure(iterations: 10) { _ = manager.sessionSnapshot() }
        record("perf: session snapshot under 10ms", snapshotTime < 0.010, ms(snapshotTime))

        // sidebar rows ask for their favicon every render, so a miss must not hit disk
        let missTime = measure(iterations: 500) {
            _ = FaviconStore.shared.icon(for: "no-such-host.selftest.example")
        }
        record(
            "perf: missing favicon lookup is memory-only",
            missTime < 0.0002, "\(ms(missTime)) per lookup")

        // every sidebar row reads its tab's name on every body pass, sixty times a second in
        // an animation, so it must be a read; measured on a tab this test owns with a
        // query-bearing url, the expensive shape
        let named = BrowserTab(
            restoring: URL(string: "https://www.youtube.com/watch?v=abc&pp=x&utm_source=y")!,
            pinned: false)
        let titleTime = measure(iterations: 5000) { _ = named.displayTitle }
        // two dictionary lookups against a long url; the budget catches re-parsing the url
        // or touching disk, not the current number
        record(
            "perf: a tab's display name is a cheap read",
            titleTime < 0.00001, "\(ms(titleTime)) per read")

        // `isReady` is read from view bodies and from menu item `.disabled(…)`,
        // which macOS re-evaluates whenever a menu opens — it must not be a
        // round trip to the model framework
        let readyTime = measure(iterations: 2000) { _ = Intelligence.isReady }
        record(
            "perf: the model's readiness is a cheap read",
            readyTime < 0.00002, "\(ms(readyTime)) per read")

        // the backdrop's grain is built on the main thread when the first window draws
        let grainTime = measure(iterations: 1) { _ = NoiseTexture.grain().cgImage(forProposedRect: nil, context: nil, hints: nil) }
        record("perf: the grain tile builds under 10ms", grainTime < 0.010, ms(grainTime))

        // the blocklist converter, on a realistic chunk of filter text; it runs off the main actor
        let filters = (0..<5000).map { "||ads\($0).example.com^$third-party" }.joined(separator: "\n")
        let convertTime = measure(iterations: 1) { _ = FilterConverter.convert([filters]) }
        record("perf: converts 5k filters under 1s", convertTime < 1.0, ms(convertTime))
    }

    /// average seconds per iteration, best of three passes: the budgets assert what the
    /// code can do on a live, busy machine
    static func measure(iterations: Int, _ body: () -> Void) -> Double {
        var best = Double.infinity
        for _ in 0..<3 {
            let start = Date()
            for _ in 0..<iterations { body() }
            best = min(best, Date().timeIntervalSince(start) / Double(iterations))
        }
        return best
    }

    static func ms(_ seconds: Double) -> String {
        String(format: "%.3fms", seconds * 1000)
    }

    /// a trail shaped like a real profile, newest first: mostly short pages, a sixth of
    /// them multi-kilobyte search and sign-in urls, a fifth of the titles non-ascii
    private static func historyFixture() -> [HistoryEntry] {
        var state: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let words = """
            swift release notes how to fix build error guide best price review news update \
            install docs api video music recipe london weather football issue pull request \
            question apple developer window layout performance memory crash report browser \
            extension privacy settings account cloud storage design system font colour train \
            ticket flight hotel python rust kernel async actor sidebar tab space profile download \
            keyboard shortcut
            """.split(separator: " ").map(String.init)
        let base64 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        func blob(_ length: Int) -> String { String((0..<length).map { _ in base64[next(64)] }) }
        let now = Date()
        return (0..<5000).map { i in
            let topic = (0..<(2 + next(7))).map { _ in words[next(words.count)] }
            let slug = topic.joined(separator: "-"), heading = topic.joined(separator: " ")
            let url: String, title: String
            switch next(20) {
            case 0..<4:
                url = "https://developer.apple.com/documentation/\(topic[0])/\(slug)"
                title = "\(heading) | Apple Developer Documentation"
            case 4..<7:
                url = "https://www.\(topic[0])\(topic[1]).com/blog/\(slug)"
                title = heading
            case 7..<10:
                url =
                    "https://github.com/\(topic[0])/\(topic[1])/pull/\(next(9000))"
                    + "/files#diff-\(blob(64))"
                title = "\(heading) · Pull Request #\(next(9000)) · \(topic[0])/\(topic[1])"
            case 10..<12:
                url =
                    "https://www.youtube.com/watch?v=\(blob(11))"
                    + "&list=PL\(blob(32))&index=\(next(40))"
                title = "\(heading)\(next(2) == 0 ? " – Live in Zürich" : "") - YouTube"
            case 12..<14:
                url =
                    "https://www.theguardian.com/\(topic[0])/2026/oct/\(1 + next(28))/\(slug)"
                    + "?utm_source=newsletter&utm_medium=email&utm_campaign=\(blob(24))"
                title = "\(heading) | \(topic[0]) | The Guardian"
            case 14..<17:
                url =
                    "https://www.google.com/search?q=\(topic.joined(separator: "+"))"
                    + "&sca_esv=\(blob(16))&ei=\(blob(22))&ved=\(blob(40))"
                    + "&gs_lp=\(blob(400 + next(800)))&sclient=gws-wiz-serp"
                title = "\(heading) - Google Search"
            default:
                url =
                    "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
                    + "?client_id=\(blob(36))&redirect_uri=https%3A%2F%2F\(topic[0]).example.com"
                    + "%2Fauth&response_type=code&state=\(blob(1500 + next(4500)))"
                title = "Sign in to your account"
            }
            return HistoryEntry(
                url: URL(string: url)!, title: title, lastVisited: now - Double(i) * 1500,
                visitCount: 1 + next(next(40) + 1), typedCount: next(10) == 0 ? 1 + next(5) : 0)
        }
    }

    // MARK: - Command bar

    /// stands in for the rates, Wikipedia, geocoding, forecast, archive and air-quality services
    static func answersStub() -> LiveLoopback? {
        let picture = NSImage(size: NSSize(width: 80, height: 80), flipped: false) { rect in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 60)
            return true
        }
        let thumbnail = picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } ?? Data()
        return LiveLoopback(reply: { path, port in
            // a service address ending `/slow`, `/429` or `/503` gets that fault
            var path = path
            if path.hasPrefix("/slow/") {
                Thread.sleep(forTimeInterval: 2.5)
                path.removeFirst(5)
            }
            if let status = ["429", "503"].first(where: { path.hasPrefix("/\($0)/") }) {
                return Data("HTTP/1.1 \(status) Fault\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            let body =
                if path.hasPrefix("/thumb.png") {
                    thumbnail
                } else if path.hasPrefix("/v1/latest") {
                    Data(#"{"base":"EUR","date":"2026-12-03","rates":{"USD":1.25,"GBP":0.8}}"#.utf8)
                } else if path.contains("action=wbsearchentities") {
                    Data(
                        (path.contains("search=freddie") ? #"{"search":[{"id":"Q999"},{"id":"Q15869"}]}"# : path.contains("search=paul") ? #"{"search":[{"id":"Q2599"}]}"# : #"{"search":[]}"#)
                            .utf8)
                } else if path.contains("action=wbgetentities") {
                    // Q999 is a band of the same name: no birth, not a person
                    Data(
                        #"{"entities":{"Q999":{"labels":{"en":{"value":"Freddie Mercury (band)"}},"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q215380"}}}}]}},"Q15869":{"labels":{"en":{"value":"Freddie Mercury"}},"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q5"}}}}],"P569":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"time":"+1946-09-05T00:00:00Z","precision":11,"calendarmodel":"http://www.wikidata.org/entity/Q1985727"}}}}],"P570":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"time":"+1991-11-24T00:00:00Z","precision":11,"calendarmodel":"http://www.wikidata.org/entity/Q1985727"}}}}]}},"Q2599":{"labels":{"en":{"value":"Paul McCartney"}},"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q5"}}}}],"P569":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"time":"+1942-06-18T00:00:00Z","precision":11,"calendarmodel":"http://www.wikidata.org/entity/Q1985727"}}}}]}}}}"#
                            .utf8)
                } else if path.hasPrefix("/w/api.php") {
                    Data(
                        #"{"query":{"pages":[{"title":"Alan Turing","extract":"Alan Mathison Turing was an English mathematician and logician, widely regarded as the father of theoretical computer science.\nHe formalised the concepts of algorithm and computation.","description":"English computer scientist (1912–1954)","fullurl":"https://en.wikipedia.org/wiki/Alan_Turing","thumbnail":{"source":"http://127.0.0.1:\#(port)/thumb.png"}}]}}"#
                            .utf8)
                } else if path.hasPrefix("/v2/callsign/") {
                    Data(
                        (path.hasSuffix("BAW117")
                            ? #"{"ac":[{"alt_baro":38000,"gs":480.3}]}"#
                            : path.hasSuffix("RYR61FX") ? #"{"ac":[{"alt_baro":36000,"gs":440.2,"lat":51.0,"lon":-4.0,"t":"B38M"}]}"# : #"{"ac":[]}"#).utf8)
                } else if path.hasPrefix("/routes/RY/RYR61FX.json") {
                    Data(
                        #"{"_airports":[{"iata":"ACE","location":"Lanzarote Island","lat":28.9455,"lon":-13.6052},{"iata":"MAN","location":"Manchester","lat":53.3537,"lon":-2.275}]}"#
                            .utf8)
                } else if path.hasPrefix("/v1/archive") {
                    Data(#"{"daily":{"time":["2025-07-04"],"weather_code":[3],"temperature_2m_max":[27.7],"temperature_2m_min":[14.3],"precipitation_sum":[0.0],"wind_speed_10m_max":[11.0]}}"#.utf8)
                } else if path.hasPrefix("/v1/air-quality") {
                    Data(#"{"current":{"european_aqi":62,"us_aqi":85,"pm2_5":37.0,"pm10":42.6,"nitrogen_dioxide":63.1,"ozone":3.0,"grass_pollen":0.0,"birch_pollen":12.4}}"#.utf8)
                } else if path.hasPrefix("/v1/search") {
                    Data(#"{"results":[{"name":"Paris","latitude":48.85341,"longitude":2.3488,"country":"France","population":2138551}]}"#.utf8)
                } else {
                    Data(
                        #"{"current":{"temperature_2m":7.5,"apparent_temperature":6.2,"weather_code":3,"is_day":0,"wind_speed_10m":2.4},"daily":{"weather_code":[3,61],"temperature_2m_max":[8.3,7.4],"temperature_2m_min":[5.7,3.7],"sunrise":["2026-12-04T08:26","2026-12-05T08:27"],"sunset":["2026-12-04T16:55","2026-12-05T16:54"],"precipitation_probability_max":[8,0]}}"#
                            .utf8)
                }
            return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        })
    }
}
#endif
