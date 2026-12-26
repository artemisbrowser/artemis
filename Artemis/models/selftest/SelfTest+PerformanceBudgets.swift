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

        // the bar's keystrokes over a full trail, a sixth of it from a space that then locks;
        // Debug's slow matching hides a whole-trail copy, so only Release holds this tightly
        do {
            let vault = Space(name: "SelfTest Perf Vault", icon: "lock.fill", profileID: manager.currentProfile.id)
            manager.spaces.append(vault)
            var trail = historyFixture()
            for i in trail.indices where i % 6 == 0 { trail[i].spaces = [vault.id] }
            manager.history.merge(trail)
            let engine = CommandBarEngine(manager: manager)
            let hits = trail.prefix(4).map { PageTextHit(url: $0.url, title: $0.title, visited: $0.lastVisited, snippet: "") }
            func typing(_ keystroke: (String) -> Void) -> Double {
                measure(iterations: 5) { for typed in ["g", "gi", "git", "gith"] { keystroke(typed) } }
            }
            func bar() -> Double { typing { _ = engine.items(input: $0, scope: nil, textHits: hits, suggestions: []) } }
            func lists() -> Double {
                typing {
                    let locked = SpaceLock.shared.lockedIDs
                    _ = HistoryStore.search($0, in: [manager.history], hiding: locked)
                    _ = LibrarySidebar.history(in: manager.history, matching: $0, recalled: nil, hiding: locked)
                }
            }
            // the main actor's share of a question about the past, up to its hop off it
            func asking() async -> Double {
                var asked: [Task<Void, Never>] = []
                let time = measure(iterations: 5) {
                    asked.append(Task.immediate { _ = await HistoryRecall.find("github last week", for: manager) })
                }
                for task in asked { await task.value }
                return time
            }
            let open = (bar: bar(), lists: lists(), asking: await asking())
            vault.requiresUnlock = true
            let shut = (bar: bar(), lists: lists(), asking: await asking())
            let urls = Set(trail.map(\.url))
            manager.history.forget { urls.contains($0.url) }
            manager.spaces.removeAll { $0 === vault }
            record(
                "perf: a locked space adds little to a command-bar keystroke", shut.bar < open.bar * 1.3,
                "four keystrokes \(ms(open.bar)) open, \(ms(shut.bar)) locked")
            record(
                "perf: a locked space adds little to a Quick Launch or Library keystroke", shut.lists < open.lists * 1.15,
                "four keystrokes \(ms(open.lists)) open, \(ms(shut.lists)) locked")
            record(
                "perf: a locked space adds no main-thread pass to a history question", shut.asking < open.asking + 0.0005,
                "main actor \(ms(open.asking)) open, \(ms(shut.asking)) locked")
        }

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
        let readyTime = measure(iterations: 2000) { _ = (Addons.intelligence?.isReady ?? false) }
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

        // each blocked subresource is counted on the main actor, a thousand or more on an ad-heavy page
        final class Blocked: NSObject { @objc let blockedLoad = true }
        let tab = manager.newTab(url: nil, select: false), action = Blocked()
        let urls = (0..<1800).map { URL(string: "https://ads\($0).tracker.example/pixel?slot=\($0)")! }
        func block(_ range: Range<Int>) -> Double {
            let start = Date()
            for i in range { tab.webView(tab.webView, contentRuleListWithIdentifier: "perf", performedAction: action, for: urls[i]) }
            return Date().timeIntervalSince(start) / Double(range.count)
        }
        // best of three windows each, short of the trim at 2000
        let early = (0..<3).map { block($0 * 50..<($0 + 1) * 50) }.min()!
        _ = block(150..<1500)
        let late = (0..<3).map { block(1500 + $0 * 100..<1600 + $0 * 100) }.min()!
        let counted = tab.blockedRequests.count
        manager.close(tab)
        record(
            "perf: counting a blocked request stays flat as the page's count grows",
            counted == 1800 && late < early * 2,
            "\(counted) counted, \(String(format: "%.1f", early * 1e6))µs each at first, \(String(format: "%.1f", late * 1e6))µs past 1500")

        // a password fill marks its login used, on the main actor, among an imported vault's worth
        let store = PasswordStore.shared, vault = UUID()
        let imported = (0..<1000).map {
            PasswordStore.ImportEntry(
                origin: "https://login.site\($0).example", username: "user\($0)", password: "p\($0)", code: nil, title: nil,
                notes: nil, modified: nil)
        }
        _ = await store.importEntries(imported, into: vault)
        let saved = store.logins.filter { $0.profile == vault }
        var used = 0
        let fill =
            saved.isEmpty
            ? .infinity
            : measure(iterations: 10) {
                store.markUsed(saved[used % saved.count])
                used += 1
            }
        // every keystroke in the passwords page's search field rebuilds the page's body
        let shown = store.logins(in: Profile.defaultID).count
        let page = ["", "site5"].map { typed in
            measure(iterations: 3) { _ = PasswordsSettings(profileID: Profile.defaultID, query: typed).body }
        }
        let opened = ["", "site5"].map { typed in
            measure(iterations: 1) {
                let hosting = NSHostingView(
                    rootView: PasswordsSettings(profileID: Profile.defaultID, query: typed)
                        .environment(manager).environment(ExtensionManager.shared).environment(TooltipState()))
                hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 720)
                hosting.layoutSubtreeIfNeeded()
            }
        }
        store.deleteAll(in: vault)
        #if DEBUG
            let pageBudget = 0.024
        #else
            let pageBudget = 0.008
        #endif
        record(
            "perf: the passwords page's body costs the main actor little among 1000 saved sites, searched or not",
            shown >= 1000 && page.allSatisfy { $0 < pageBudget },
            "\(shown) logins shown; body \(ms(page[0])) unsearched, \(ms(page[1])) searching")
        record(
            "perf: the passwords page lays out only the sites in view among 1000 saved, searched or not",
            shown >= 1000 && opened.allSatisfy { $0 < 0.150 },
            "laid out in \(ms(opened[0])) unsearched, \(ms(opened[1])) searching")
        #if DEBUG
            let fillBudget = 0.003
        #else
            let fillBudget = 0.001
        #endif
        record(
            "perf: a password fill costs the main actor little among 1000 saved logins",
            saved.count == 1000 && fill < fillBudget, "\(saved.count) logins, \(ms(fill)) per fill")

        // a bridged extension fetch builds its Cookie header from a full jar
        let data = ProfileStore.dataStore(for: Profile.defaultID)
        let policies: [HTTPCookieStringPolicy?] = [.sameSiteLax, .sameSiteStrict, nil]
        await data.httpCookieStore.setCookies((0..<4000).compactMap { i in
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: ".c\(i / 10).perfjar.example", .path: "/", .name: "k\(i % 10)", .value: "v\(i)",
                .expires: Date().addingTimeInterval(3600),
            ]
            properties[.sameSitePolicy] = policies[i % 3]?.rawValue
            if i % 2 == 0 { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: properties)
        })
        let jarSize = await data.httpCookieStore.allCookies().count
        let feed = URL(string: "https://c7.perfjar.example/feed")!
        let bridge = await ExtensionProxyBridge.shared.handle(
            ["artemisCompat": "fetch.needsBridge", "url": feed.absoluteString], from: "selftest", in: Profile.defaultID)
        var (carried, header) = (Double.infinity, "")
        for _ in 0..<5 {
            let start = Date()
            header = await ExtensionProxyBridge.cookieHeader(for: feed, in: Profile.defaultID) ?? ""
            carried = min(carried, -start.timeIntervalSinceNow)
        }
        let records = await data.dataRecords(ofTypes: [WKWebsiteDataTypeCookies])
        await data.removeData(ofTypes: [WKWebsiteDataTypeCookies], for: records.filter { $0.displayName.contains("perfjar") })
        let carriedCount = header.split(separator: ";").count
        record(
            "perf: a bridged extension fetch reads its own site's cookies, not the whole jar",
            jarSize >= 4000 && bridge["bridge"] as? Bool == true && carriedCount == 10 && carried < 0.002,
            "\(jarSize) cookies; Cookie header of \(carriedCount) in \(ms(carried))")

        // an extension's lookup of a page asks open tabs, one by one, whether a lock hides them
        let walls = (0..<5).map { Space(name: "SelfTest Perf Wall \($0)", icon: "square", profileID: manager.currentProfile.id) }
        manager.spaces.append(contentsOf: walls)
        var walled: [BrowserTab] = []
        func asked() -> Double {
            measure(iterations: 6000 / walled.count) { for tab in walled { _ = tab.isLockedAway } } / Double(walled.count)
        }
        let baseline = manager.allTabs.count
        var few = 0.0
        for i in 0..<300 {
            if i == 10 { few = asked() }
            walled.append(manager.newTab(select: false, in: walls[i % walls.count]))
        }
        let many = asked()
        for tab in walled { manager.close(tab) }
        manager.spaces.removeAll { space in walls.contains { $0 === space } }
        record(
            "perf: asking whether a lock hides a tab costs the same among 300 tabs as among 10",
            many < few * 1.5,
            "\(String(format: "%.3f", few * 1e6))µs a tab among 10, \(String(format: "%.3f", many * 1e6))µs among 300, \(baseline) open before")

        // every page commit drops its tab's permission questions; with none queued, no window may redraw
        let quiet = manager.newTab(select: false)
        @MainActor final class Woken { var fired = false }
        let woken = Woken()
        withObservationTracking { _ = manager.permissionQueue } onChange: { Task { @MainActor in woken.fired = true } }
        manager.denyPermissions(of: quiet)
        try? await Task.sleep(for: .milliseconds(200))
        record(
            "perf: a page commit with no permission question pending leaves every window's prompt untouched",
            !woken.fired, "windows woken \(woken.fired)")
        manager.close(quiet)

        // WebKit asks each tab whether it is selected and where it sits, for every tab on every tabs.query
        let name = "perf: whether a tab in another space is selected, and where it sits, costs the same among 300 tabs as among 10"
        guard let context = await throwawayContext([:]) else { return record(name, false, "no extension context") }
        let rooms = (0..<5).map { Space(name: "SelfTest Perf Room \($0)", icon: "square", profileID: manager.currentProfile.id) }
        manager.spaces.append(contentsOf: rooms)
        var roomed: [BrowserTab] = []
        let already = manager.allTabs.count
        func queried() -> Double {
            measure(iterations: 3000 / roomed.count) {
                for tab in roomed { _ = (tab.isSelected(for: context), tab.indexInWindow(for: context)) }
            } / Double(roomed.count)
        }
        var sparse = 0.0
        for i in 0..<300 {
            if i == 10 { sparse = queried() }
            roomed.append(manager.newTab(select: false, in: rooms[i % rooms.count]))
        }
        let crowded = queried()
        for tab in roomed { manager.close(tab) }
        manager.spaces.removeAll { space in rooms.contains { $0 === space } }
        record(
            name, crowded < sparse * 1.5,
            "\(String(format: "%.3f", sparse * 1e6))µs a tab among 10, \(String(format: "%.3f", crowded * 1e6))µs among 300, \(already) open before")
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
    static func historyFixture() -> [HistoryEntry] {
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
            // a route nobody recorded
            if path.hasPrefix("/routes/"), !["RYR61FX", "BAW9875"].contains(where: path.contains) {
                return Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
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
                            : path.hasSuffix("BAW9876") ? #"{"ac":[{"alt_baro":31000,"gs":450.0,"t":"ZZZZ"}]}"#
                            : path.hasSuffix("RYR61FX") ? #"{"ac":[{"alt_baro":36000,"gs":440.2,"lat":51.0,"lon":-4.0,"t":"B38M"}]}"# : #"{"ac":[]}"#).utf8)
                } else if path.hasPrefix("/routes/RY/RYR61FX.json") {
                    Data(
                        #"{"_airports":[{"iata":"ACE","location":"Lanzarote Island","lat":28.9455,"lon":-13.6052},{"iata":"MAN","location":"Manchester","lat":53.3537,"lon":-2.275}]}"#
                            .utf8)
                } else if path.hasPrefix("/routes/BA/BAW9875.json") {
                    Data(#"{"_airports":[]}"#.utf8)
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
