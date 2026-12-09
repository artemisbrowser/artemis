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
    static func testCommandBar(manager: TabManager) async {
        // matching: the tiers the whole ranking leans on
        let git = CommandMatcher.needle("git")
        let atStart = CommandMatcher.match(git, "github")?.score ?? 0
        let atWord = CommandMatcher.match(git, "the git handbook")?.score ?? 0
        let buried = CommandMatcher.match(git, "legitimate")?.score ?? 0
        record(
            "match: a prefix beats a word start beats a buried run",
            atStart > atWord && atWord > buried, "\(atStart)/\(atWord)/\(buried)")
        record(
            "match: an exact hit tops a prefix",
            (CommandMatcher.match(git, "git")?.score ?? 0) > atStart)
        record(
            "match: letters that aren't there don't match",
            CommandMatcher.match(CommandMatcher.needle("zqx"), "github") == nil)
        record(
            "match: initials find a multi-word title",
            CommandMatcher.match(CommandMatcher.needle("so"), "stack overflow") != nil)
        record(
            "match: initials pass over punctuation and non-ascii words",
            CommandMatcher.match(CommandMatcher.needle("pl"), "pricing – linear") != nil
                && CommandMatcher.match(CommandMatcher.needle("3i"), "(3) inbox · mail") != nil)
        record(
            "match: two scattered letters are not a match",
            CommandMatcher.match(CommandMatcher.needle("ge"), "grape apple") == nil)
        record(
            "match: the matched run is reported for highlighting",
            CommandMatcher.match(git, "github")?.ranges == [0..<3])
        let hostMask = CommandMatcher.mask(CommandMatcher.needle("github"))
        record(
            "match: the letter mask rejects what can't match",
            (hostMask & ~CommandMatcher.mask(CommandMatcher.needle("gitlab"))) != 0
                && (hostMask & ~CommandMatcher.mask(CommandMatcher.needle("github.com"))) == 0)

        // bangs. the settings this block asserts against are its own — reading
        // the developer's toggle or their custom table would fail a correct build
        let bangsWere = UserDefaults.standard.object(forKey: Bangs.enabledKey)
        let previousCustom = Bangs.custom
        UserDefaults.standard.set(true, forKey: Bangs.enabledKey)
        Bangs.setCustom([])

        let leading = Bangs.split("!yt orbital mechanics")
        let trailing = Bangs.split("orbital mechanics !yt")
        record(
            "bangs: the token is found at either end",
            leading?.trigger == "yt" && leading?.query == "orbital mechanics"
                && trailing?.trigger == "yt" && trailing?.query == "orbital mechanics")
        record("bangs: a plain query has no bang", Bangs.split("orbital mechanics") == nil)
        record(
            "bangs: an unknown !word inside or after a query is just text",
            Bangs.split("css !important override") == nil && Bangs.split("css override !important") == nil
                && Bangs.split("js !== vs !=") == nil && Bangs.split("!zzq foo")?.trigger == "zzq")
        let youtube = Bangs.lookup("yt")?.url(for: "a b")?.absoluteString ?? ""
        record(
            "bangs: the query is escaped into the destination",
            youtube.contains("youtube.com") && youtube.contains("a%20b"), youtube)
        record(
            "bangs: a bang with nothing after it goes to the site itself",
            Bangs.lookup("yt")?.url(for: "")?.absoluteString == "https://www.youtube.com/")
        record(
            "bangs: an unknown trigger falls through to DuckDuckGo",
            Bangs.fallbackURL(trigger: "zzq", query: "x")?.absoluteString.contains("duckduckgo")
                == true)
        record("bangs: a partial trigger offers completions", !Bangs.matching("yt").isEmpty)
        record(
            "bangs: the url field answers them too",
            URLInput.resolve("!yt cats")?.host() == "www.youtube.com")
        record(
            "bangs: a real address is still an address",
            URLInput.resolve("https://example.com/!yt")?.host() == "example.com")
        record("bangs: ⇥ arms a trigger or a name", Bangs.tabTarget("yt")?.trigger == "yt"
            && Bangs.tabTarget("YouTube")?.trigger == "yt")
        record("bangs: ⇥ leaves one-letter triggers and phrases alone",
            Bangs.tabTarget("g") == nil && Bangs.tabTarget("x") == nil && Bangs.tabTarget("yt cats") == nil)
        Bangs.setCustom([Bang(trigger: "yt", name: "Mine", template: "https://mine.test/?q={q}")])
        record("bangs: a custom trigger beats the built-in one", Bangs.lookup("yt")?.name == "Mine")

        let plus = SearchEngine.duckduckgo.searchURL(for: "c++ x")?.absoluteString ?? ""
        record("search: a + reaches the engine as a plus, not a space", plus == "https://duckduckgo.com/?q=c%2B%2B%20x", plus)

        // what the url field reads as an address, keyed by what it should open
        func opens(_ typed: [String: String]) -> (Bool, String) {
            let wrong = typed.filter { URLInput.directURL($0.key)?.absoluteString != $0.value }
            return (wrong.isEmpty, wrong.keys.sorted().map { "\($0) → \(URLInput.directURL($0)?.absoluteString ?? "search")" }
                .joined(separator: ", "))
        }
        let idn = opens(["bücher.de": "https://xn--bcher-kva.de", "Bücher.DE/Path": "https://xn--bcher-kva.de/Path"])
        record("url input: an IDN host opens as its punycode", idn.0, idn.1)
        let nested = opens([
            "web.archive.org/web/2020/https://example.com": "https://web.archive.org/web/2020/https://example.com",
            "github.com/login?return_to=https://github.com/x": "https://github.com/login?return_to=https://github.com/x",
            "localhost:3000/cb?u=http://x": "http://localhost:3000/cb?u=http://x",
            "HTTP://Example.com": "HTTP://Example.com",
        ])
        record("url input: a :// inside the path or query isn't the scheme", nested.0, nested.1)
        let addresses = opens([
            "example.com": "https://example.com", "GitHub.com/Foo": "https://github.com/Foo",
            "my_host.example.com": "https://my_host.example.com", "1.2.3.4": "https://1.2.3.4",
            "localhost:3000": "http://localhost:3000", "192.168.1.1:8080": "http://192.168.1.1:8080",
            "10.0.0.1": "http://10.0.0.1", "app.localhost": "http://app.localhost",
        ])
        record("url input: addresses still open", addresses.0, addresses.1)
        let local = opens([
            "[::1]:3000": "http://[::1]:3000", "[FE80::1]": "http://[fe80::1]",
            "LOCALHOST:3000": "http://localhost:3000", "172.16.0.1": "http://172.16.0.1",
            "172.32.0.1": "https://172.32.0.1", "169.254.1.1": "http://169.254.1.1",
            "nas.lan:5000": "http://nas.lan:5000", "router.home.arpa": "http://router.home.arpa",
        ])
        record("url input: IPv6, LOCALHOST and private networks open over http", local.0, local.1)
        let searched = ["1.5", "3.14159", "1.2.3", "19.99*3", "user@example.com", "mailto:a@b.com",
            "report.pdf", "Notes.TXT", "index.html", "[1]", "e.g.", "a.b", "node.js", "a.out",
            "main.swift"].filter { URLInput.directURL($0) != nil }
        record(
            "url input: decimals, emails and file names are searches",
            searched.isEmpty, searched.joined(separator: ", "))
        record(
            "url input: a javascript:// address is a search",
            URLInput.directURL("javascript://x%0Avoid(0)") == nil && URLInput.directURL("JavaScript://x") == nil)

        // habit memory
        let habitFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("selftest-input-history.json")
        try? FileManager.default.removeItem(at: habitFile)
        let habits = InputHistory(fileURL: habitFile)
        habits.record(input: "gi", key: "https://github.com/")
        let exact = habits.boosts(for: "gi")["https://github.com/"] ?? 0
        let partial = habits.boosts(for: "g")["https://github.com/"] ?? 0
        record(
            "habits: what you picked comes back for the same keys",
            exact > partial && partial > 0, "\(exact)/\(partial)")
        record("habits: an unrelated query gets nothing", habits.boosts(for: "zq").isEmpty)
        habits.record(input: "gi", key: "https://github.com/")
        record(
            "habits: picking the same thing again raises it",
            (habits.boosts(for: "gi")["https://github.com/"] ?? 0) > exact)
        habits.clear()
        record("habits: clearing forgets everything", habits.boosts(for: "gi").isEmpty)
        habits.saveNow(keepsBackup: false)
        try? FileManager.default.removeItem(at: habitFile)

        // frecency
        let now = Date()
        let fresh = HistoryEntry(
            url: URL(string: "https://a.selftest.example/")!, title: "A", lastVisited: now,
            visitCount: 4)
        let stale = HistoryEntry(
            url: URL(string: "https://b.selftest.example/")!, title: "B",
            lastVisited: now.addingTimeInterval(-90 * 86400), visitCount: 4)
        record(
            "frecency: the same visits count for less when they're old",
            fresh.frecency(now: now) > stale.frecency(now: now))
        let typed = HistoryEntry(
            url: URL(string: "https://c.selftest.example/")!, title: "C", lastVisited: now,
            visitCount: 1, typedCount: 2)
        record(
            "frecency: a page you type outranks one you only clicked into",
            typed.frecency(now: now)
                > HistoryEntry(
                    url: URL(string: "https://d.selftest.example/")!, title: "D", lastVisited: now,
                    visitCount: 1
                ).frecency(now: now))

        // a store of its own, so the real trail isn't the fixture
        let historyFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("selftest-command-history.json")
        try? FileManager.default.removeItem(at: historyFile)
        let store = HistoryStore(fileURL: historyFile)
        let once = URL(string: "https://alpha.selftest.example/seen-once")!
        let often = URL(string: "https://alpha.selftest.example/lived-in")!
        store.record(url: once, title: "Alpha Notes")
        for _ in 0..<6 { store.record(url: often, title: "Alpha Dashboard") }
        let alpha = CommandMatcher.needle("alpha")
        let ranked = store.rankedMatches(alpha, mask: CommandMatcher.mask(alpha), limit: 5)
        record(
            "history: the page you live in wins over the one you saw once",
            ranked.first?.entry.url == often, ranked.first?.entry.title ?? "none")
        let missing = CommandMatcher.needle("zqxwv")
        record(
            "history: a query that matches nothing returns nothing",
            store.rankedMatches(missing, mask: CommandMatcher.mask(missing), limit: 5).isEmpty)
        store.markTyped(once)
        record(
            "history: typing a page is recorded against it",
            store.entries.first { $0.url == once }?.typedCount == 1)
        record(
            "history: hosts are offered for autofill by frecency",
            store.autofillCandidates("alpha.selftest").first?.entry.url == often)
        record(
            "history: a host nobody visited isn't autofilled",
            store.autofillCandidates("nowhere.selftest").isEmpty)
        store.saveNow()
        try? FileManager.default.removeItem(at: historyFile)

        // the bar itself
        let engine = CommandBarEngine(manager: manager)
        let tab = manager.newTab(
            url: URL(string: "https://zephyrtest.selftest.example/")!, select: false)

        func has(_ items: [CommandItem], tab id: BrowserTab.ID) -> Bool {
            items.contains { item in
                if case .tab(let found) = item.kind { return found.id == id }
                return false
            }
        }
        func isSearchRow(_ item: CommandItem?) -> Bool { item?.isSearch ?? false }

        record(
            "bar: an empty bar is only the field",
            engine.items(input: "", scope: nil, textHits: [], suggestions: []).isEmpty)
        record(
            "bar: the tabs scope opens on your tabs",
            has(engine.items(input: "", scope: .tabs, textHits: [], suggestions: []), tab: tab.id))

        let found = engine.items(input: "zephyr", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: what you typed takes the top row, never something merely matched",
            isSearchRow(found.first), found.first?.title ?? "none")
        record("bar: the matching tab is still listed below it", has(found, tab: tab.id))
        record(
            "bar: only one search row, and it's the first",
            found.filter(\.isSearch).count == 1)

        let vague = engine.items(input: "qqzz", scope: nil, textHits: [], suggestions: [])
        record("bar: with nothing to match, ↵ searches", isSearchRow(vague.first))

        let typedURL = engine.items(input: "example.com", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: a typed address opens rather than searches",
            typedURL.first?.url?.absoluteString == "https://example.com")
        record(
            "bar: a typed address isn't also offered as a search",
            !typedURL.contains(where: \.isSearch))
        let missingPath = "/definitely/not/here/\(UUID().uuidString)"
        let typedPath = engine.items(input: missingPath, scope: nil, textHits: [], suggestions: [])
        record(
            "bar: a typed path is a file row unchecked, and a missing one resolves to a search",
            typedPath.first?.url?.isFileURL == true && URLInput.resolve(missingPath)?.isFileURL == false,
            typedPath.first?.url?.absoluteString ?? "none")

        let already = engine.items(
            input: "zephyrtest.selftest.example", scope: nil, textHits: [], suggestions: [])
        var opensIt = false
        if case .openURL(let url) = already.first?.kind {
            opensIt = url.absoluteString == "https://zephyrtest.selftest.example"
        }
        record(
            "bar: a typed address opens at the top even when it's already open",
            opensIt, already.first?.hint ?? "none")
        record(
            "bar: switching to that open tab is offered underneath",
            has(Array(already.dropFirst()), tab: tab.id))

        let scopes = engine.items(input: "@", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: @ offers the scopes",
            scopes.count == CommandScope.allCases.count
                && scopes.allSatisfy { if case .scope = $0.kind { return true } else { return false } })

        let scoped = engine.items(input: "zephyr", scope: .tabs, textHits: [], suggestions: [])
        record(
            "bar: a scope answers with only that kind",
            has(scoped, tab: tab.id)
                && scoped.allSatisfy {
                    if case .tab = $0.kind { return true } else { return false }
                })

        let visited = URL(string: "https://recent.selftest.example/")!
        manager.history.record(url: visited, title: "Recent")
        let recentPages = engine.items(input: "", scope: .history, textHits: [], suggestions: [])
        record(
            "bar: the history scope with nothing typed lists pages, not tabs",
            !recentPages.isEmpty
                && recentPages.allSatisfy {
                    if case .history = $0.kind { return true } else { return false }
                },
            "\(recentPages.count) rows")
        manager.history.forget { $0.url == visited }

        let ids = engine.items(input: "e", scope: nil, textHits: [], suggestions: ["e", "e"])
            .map(\.id)
        record("bar: no two rows share an id", Set(ids).count == ids.count)

        let banged = engine.items(input: "!yt cats", scope: nil, textHits: [], suggestions: [])
        var bangLanded = false
        if case .bang(let bang, let trigger, let remainder) = banged.first?.kind {
            bangLanded = bang != nil && trigger == "yt" && remainder == "cats"
        }
        record("bar: a bang takes the top row", bangLanded, banged.first?.title ?? "none")

        // a bare trigger: what you typed leads, its completions follow, deduped
        Bangs.setCustom([Bang(trigger: "yt", name: "Mine", template: "https://mine.test/?q={q}")])
        let bare = engine.items(input: "!y", scope: nil, textHits: [], suggestions: [])
        var literalLeads = false
        if case .bang(let known, let trigger, _) = bare.first?.kind {
            literalLeads = trigger == "y" && known == nil
        }
        record(
            "bar: a bare trigger leads with what you typed, not a completion of it",
            literalLeads, bare.first?.title ?? "none")
        record(
            "bar: its completions are listed under it",
            bare.dropFirst().contains { item in
                if case .bang(_, let trigger, _) = item.kind { return trigger == "yt" }
                return false
            })
        let shadowed = engine.items(input: "!yt", scope: nil, textHits: [], suggestions: [])
            .map(\.id)
        record(
            "bar: a custom bang shadowing a built-in doesn't double the row",
            Set(shadowed).count == shadowed.count)
        let triggers = ["!", "!y", "!yt"].map { engine.items(input: $0, scope: nil, textHits: [], suggestions: []) }
        record(
            "bar: a bare trigger's list fits the bar, search row and all",
            triggers[0].count == CommandBarEngine.rowLimit
                && triggers.allSatisfy { $0.count <= CommandBarEngine.rowLimit && $0.contains(where: \.isSearch) },
            triggers.map { "\($0.count)" }.joined(separator: "/"))
        Bangs.setCustom([])

        let trailingBang = engine.items(
            input: "cats !yt", scope: nil, textHits: [], suggestions: [])
        var trailingLanded = false
        if case .bang(_, let trigger, let remainder) = trailingBang.first?.kind {
            trailingLanded = trigger == "yt" && remainder == "cats"
        }
        record("bar: the bang can trail the query", trailingLanded)

        UserDefaults.standard.set(false, forKey: Bangs.enabledKey)
        let bangsOff = engine.items(input: "!yt cats", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: with bangs switched off the text is just a search",
            isSearchRow(bangsOff.first), bangsOff.first?.title ?? "none")
        UserDefaults.standard.set(true, forKey: Bangs.enabledKey)

        // the host the field completes the typing into
        record(
            "bar: a worn-in host is offered for completion",
            engine.autofill(for: "zephyrtest")?.completion == ".selftest.example",
            engine.autofill(for: "zephyrtest")?.host ?? "none")
        record(
            "bar: a host already spelled out has nothing left to complete",
            engine.autofill(for: "zephyrtest.selftest.example") == nil)
        let lookalike = URL(string: "https://zephyrtest.selftest.example.lookalike.net/")!
        for _ in 0..<12 { manager.history.record(url: lookalike, title: "Sign in") }
        manager.history.record(url: URL(string: "https://zephyrtest.selftest.example/")!, title: "Zephyr")
        let hijacked = engine.autofill(for: "zephyrtest.selftest.example")
        manager.history.forget { $0.url == lookalike }
        record(
            "bar: a known site typed in full is never completed into a longer host",
            hijacked == nil, hijacked?.host ?? "none")
        record("bar: a bang is never completed as a host", engine.autofill(for: "!ze") == nil)
        let filled = engine.items(
            input: "zephyrtest", scope: nil, textHits: [], suggestions: [],
            autofill: engine.autofill(for: "zephyrtest"))
        record(
            "bar: a completed host opens from row 0, what you typed is searched from row 1",
            filled.first?.url?.host() == "zephyrtest.selftest.example" && isSearchRow(filled.dropFirst().first),
            filled.prefix(2).map(\.title).joined(separator: " / "))

        // a page you live in is the strongest thing the ranking can produce, and
        // it still doesn't get row 0
        let seeded = URL(string: "https://zephyrdupe.selftest.example/")!
        for _ in 0..<8 { manager.history.record(url: seeded, title: "Zephyrdupe Handbook") }
        func listsSeeded(_ items: [CommandItem]) -> Bool {
            items.contains { item in
                if case .history(let entry) = item.kind { return entry.url == seeded }
                return false
            }
        }
        let lived = engine.items(input: "zephyrdupe", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: a page you live in still can't take the top row",
            isSearchRow(lived.first), lived.first?.title ?? "none")
        record("bar: it is listed under it", listsSeeded(Array(lived.dropFirst())))
        record(
            "bar: the head's own history twin is deduped away, trailing slash and all",
            !listsSeeded(
                engine.items(
                    input: "zephyrdupe.selftest.example", scope: nil, textHits: [],
                    suggestions: [])))
        record(
            "bar: a capitalised address is the same page, not a second one",
            !listsSeeded(
                engine.items(
                    input: "Zephyrdupe.Selftest.example", scope: nil, textHits: [],
                    suggestions: [])))

        // both sources that arrive after the keystroke obey the rule too
        let hit = PageTextHit(
            url: URL(string: "https://zephyrtext.selftest.example/")!, title: "Zephyr Text",
            visited: Date(), snippet: "…zephyr…")
        let late = engine.items(
            input: "zephyr", scope: nil, textHits: [hit], suggestions: ["zephyr knight"])
        record(
            "bar: late text hits and engine suggestions rank below what you typed",
            isSearchRow(late.first)
                && late.contains { if case .pageText = $0.kind { return true } else { return false } }
                && late.contains {
                    if case .suggestion = $0.kind { return true } else { return false }
                }, late.first?.title ?? "none")

        record(
            "bar: an @ that names no scope is just text",
            isSearchRow(
                engine.items(input: "@zz", scope: nil, textHits: [], suggestions: []).first))
        record(
            "bar: @ narrows as you type",
            engine.items(input: "@h", scope: nil, textHits: [], suggestions: []).count == 1)


        let commands = engine.items(input: "settings", scope: nil, textHits: [], suggestions: [])
        record("bar: a named command is offered", commands.contains { item in
            if case .action(let action) = item.kind { return action.id == "settings" }
            return false
        })
        let unfinished = engine.items(input: "setting", scope: nil, textHits: [], suggestions: [])
        record(
            "bar: a command takes the top row from the search only once its whole name is typed",
            !isSearchRow(commands.first) && isSearchRow(commands.dropFirst().first) && isSearchRow(unfinished.first),
            "\(commands.first?.title ?? "none") | \(unfinished.first?.title ?? "none")")

        // "sein" is a subsequence of "settings" but starts no word in it: the
        // gate that keeps scattered letters from summoning every command
        func actions(_ items: [CommandItem]) -> [String] {
            items.compactMap { item in
                if case .action(let action) = item.kind { return action.id }
                return nil
            }
        }
        record(
            "bar: a scatter of letters doesn't summon a command",
            !actions(engine.items(input: "sein", scope: nil, textHits: [], suggestions: []))
                .contains("settings"))
        record(
            "bar: the actions scope takes the looser match",
            actions(engine.items(input: "sein", scope: .actions, textHits: [], suggestions: []))
                .contains("settings"))

        let hosting = NSHostingView(
            rootView: CommandBar()
                .environment(manager)
                .environment(ExtensionManager.shared)
                .environment(TooltipState()))
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        hosting.layoutSubtreeIfNeeded()
        record(
            "bar: the bar builds and lays out to a real height",
            hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0,
            "\(Int(hosting.fittingSize.height)) pt")

        func disc(_ fill: NSColor, on ground: NSColor = .clear) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
                ground.setFill()
                rect.fill()
                fill.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 8, dy: 8)).fill()
                return true
            }
        }
        record(
            "bar: a white logo reads as light; a dark, coloured or white-backed one doesn't",
            FaviconStore.isLight(disc(.white)) && !FaviconStore.isLight(disc(.black))
                && !FaviconStore.isLight(disc(.orange)) && !FaviconStore.isLight(disc(.black, on: .white)))

        func inline(_ image: NSImage) -> URL? {
            image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
                .representation(using: .png, properties: [:])
                .flatMap { URL(string: "data:image/png;base64,\($0.base64EncodedString())") }
        }
        let toneHost = "favicon-tone.selftest.example"
        FaviconStore.shared.update(
            host: toneHost, declared: .init(icon: inline(disc(.white))), profile: Profile.defaultID, isPrivate: true)
        await settle { FaviconStore.shared.icon(for: toneHost) != nil }
        let whiteIcon = FaviconStore.shared.icon(for: toneHost)
        let wasLight = FaviconStore.shared.isLightIcon(for: toneHost)
        FaviconStore.shared.update(
            host: toneHost, declared: .init(icon: inline(disc(.black))), profile: Profile.defaultID, isPrivate: true)
        await settle { FaviconStore.shared.icon(for: toneHost) !== whiteIcon }
        let isLight = FaviconStore.shared.isLightIcon(for: toneHost)
        record(
            "bar: a host's light tone follows a fetched icon that replaces it",
            whiteIcon != nil && wasLight && !isLight, "white \(wasLight), then dark \(isLight)")

        // a saved icon's write is queued off the main thread; a clear waits for it, so none lands after
        let savedHost = "favicon-saved-\(UUID().uuidString.prefix(8).lowercased()).selftest.example"
        let savedFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(AppStorageLocation.folderName)/Favicons/\(savedHost).png")
        let clearedFrom = Date()
        FaviconStore.shared.update(
            host: savedHost, declared: .init(icon: inline(disc(.orange))), profile: Profile.defaultID, isPrivate: false)
        await settle { FileManager.default.fileExists(atPath: savedFile.path) }
        let landed = FileManager.default.fileExists(atPath: savedFile.path)
        let racedHost = "favicon-raced-\(UUID().uuidString.prefix(8).lowercased()).selftest.example"
        let racedFile = savedFile.deletingLastPathComponent().appendingPathComponent("\(racedHost).png")
        FaviconStore.shared.update(
            host: racedHost, declared: .init(icon: inline(disc(.orange))), profile: Profile.defaultID, isPrivate: false)
        await settle { FaviconStore.shared.icon(for: racedHost) != nil }
        FaviconStore.shared.removeIcons(since: clearedFrom)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "favicons: a saved icon reaches disk, and a clear leaves none behind, even one whose write was queued",
            landed && !FileManager.default.fileExists(atPath: savedFile.path)
                && !FileManager.default.fileExists(atPath: racedFile.path),
            "landed \(landed)")

        // a keystroke's whole result list, over the trail the user actually has
        let started = Date()
        for _ in 0..<20 {
            _ = engine.items(input: "zep", scope: nil, textHits: [], suggestions: [])
        }
        let perKeystroke = Date().timeIntervalSince(started) / 20 * 1000
        record(
            "perf: a keystroke's results under 12ms",
            perKeystroke < 12, String(format: "%.2f ms", perKeystroke))

        manager.close(tab)
        manager.history.forget { $0.url == seeded }
        Bangs.setCustom(previousCustom)
        if let bangsWere {
            UserDefaults.standard.set(bangsWere, forKey: Bangs.enabledKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Bangs.enabledKey)
        }
    }
}
#endif
