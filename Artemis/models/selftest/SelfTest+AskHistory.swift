// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Foundation

extension SelfTest {
    /// pages seeded into the lab's history and page-text index for asking about, with dates
    private struct RecallSeed {
        let lastWeek: Date
        let recipe = URL(string: "https://greenkitchen.askhistory.example/lemon-tart")!
        let oldRecipe = URL(string: "https://oldrecipes.askhistory.example/stew")!
        let textOnly = URL(string: "https://blog.askhistory.example/sunday")!
        let news = URL(string: "https://news.askhistory.example/results")!
        let freshIssue = URL(string: "https://github.com/askhistory/artemis/issues/1")!
        let oldIssue = URL(string: "https://github.com/askhistory/artemis/issues/2")!
        let vaulted = URL(string: "https://vault.askhistory.example/secret-recipe")!
        let vault: Space
        let wasIndexing: Bool
    }

    private static func seedRecall(_ manager: TabManager) async -> RecallSeed {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today)!.addingTimeInterval(12 * 3600) }
        let week = calendar.dateInterval(of: .weekOfYear, for: Date())!.start
        let vault = Space(name: "SelfTest Recall Vault", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        vault.requiresUnlock = true
        let seed = RecallSeed(
            lastWeek: week.addingTimeInterval(-4 * 86400 + 12 * 3600), vault: vault,
            wasIndexing: UserDefaults.standard.bool(forKey: FullTextIndex.enabledKey))
        UserDefaults.standard.set(true, forKey: FullTextIndex.enabledKey)
        let pages: [(URL, String, Date, String, Set<UUID>)] = [
            (seed.recipe, "Lemon Tart Recipe · Green Kitchen", seed.lastWeek, "Whisk the eggs and sugar, then fold in the lemon zest.", []),
            (seed.oldRecipe, "Beef Stew Recipe", day(-30), "Brown the beef in batches before the stock goes in.", []),
            (seed.textOnly, "My Sunday", seed.lastWeek.addingTimeInterval(3600), "We baked scones from a recipe my gran kept in a tin.", []),
            (seed.news, "Election results", seed.lastWeek.addingTimeInterval(7200), "Turnout was up on last time across the county.", []),
            (seed.freshIssue, "Tabs sleep too early · Issue #1", day(-1), "Background tabs go to sleep after a minute.", []),
            (seed.oldIssue, "Tab sleep setting ignored · Issue #2", day(-5), "The sleep timer setting has no effect.", []),
            (seed.vaulted, "Secret Recipe", seed.lastWeek, "The family recipe nobody else may read.", [vault.id]),
        ]
        _ = manager.history.merge(pages.map { HistoryEntry(url: $0.0, title: $0.1, lastVisited: $0.2, visitCount: 1, spaces: $0.4) })
        for page in pages { await manager.currentProfile.pageIndex.record(url: page.0, title: page.1, body: page.3, visited: page.2) }
        return seed
    }

    private static func unseedRecall(_ manager: TabManager, _ seed: RecallSeed) async {
        HistoryRecall.reranker = nil
        manager.history.forget { $0.url.host()?.hasSuffix("askhistory.example") == true || $0.url.path().hasPrefix("/askhistory/") }
        await manager.currentProfile.pageIndex.forget([seed.recipe, seed.oldRecipe, seed.textOnly, seed.news, seed.freshIssue, seed.oldIssue, seed.vaulted])
        UserDefaults.standard.set(seed.wasIndexing, forKey: FullTextIndex.enabledKey)
        manager.spaces.removeAll { $0 === seed.vault }
    }

    /// the reranker the model stands behind: recipes first, each with a reason
    private static func stubReranker(_: String, _ hits: [RecallHit]) async -> [RecallHit]? {
        hits.filter { $0.title.contains("Recipe") }.map { hit in
            var hit = hit
            hit.why = "A recipe you read last week"
            return hit
        }
    }

    static func testAskHistory(manager: TabManager) async {
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)

        let lastWeek = RecallQuery.parse("the recipe from last week", now: now)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)!.start
        let midLastWeek = week.addingTimeInterval(-4 * 86400)
        record(
            "ask history: \"the recipe from last week\" reads as recipe, last week",
            lastWeek?.terms == ["recipe"] && lastWeek?.range?.contains(midLastWeek) == true
                && lastWeek?.range?.contains(today.addingTimeInterval(-30 * 86400)) == false,
            "\(String(describing: lastWeek))")
        let issue = RecallQuery.parse("the github issue about tab sleep I read yesterday", now: now)
        record(
            "ask history: a question names its words and its day",
            issue?.terms == ["github", "issue", "tab", "sleep"]
                && issue?.range == calendar.date(byAdding: .day, value: -1, to: today)!..<today,
            "\(String(describing: issue))")
        let plain = [
            "github", "weather in paris", "what is march madness", "recipe", "how to fix build error", "black friday deals",
            "cyber monday laptop",
        ]
        let asked = plain.filter { RecallQuery.parse($0, now: now) != nil }
        record("ask history: a plain search isn't read as a question about the past", asked.isEmpty, "\(asked)")
        let ago = RecallQuery.parse("that pasta 3 days ago", now: now)
        let cued = RecallQuery.parse("the pasta thing i read", now: now)
        record(
            "ask history: \"3 days ago\" covers that day, and \"I read\" asks with no time",
            ago?.terms == ["pasta"] && ago?.range?.contains(today.addingTimeInterval(-3 * 86400 + 3600)) == true
                && cued?.terms == ["pasta"] && cued?.range == nil,
            "\(String(describing: ago)) / \(String(describing: cued))")

        let seed = await seedRecall(manager)
        let found = await HistoryRecall.find("the recipe from last week", for: manager)?.hits ?? []
        let urls = found.map(\.url)
        record(
            "ask history: \"the recipe from last week\" finds the recipe read last week first",
            urls.first == seed.recipe && !urls.contains(seed.oldRecipe) && !urls.contains(seed.news),
            "\(urls.map(\.absoluteString))")
        record(
            "ask history: a page whose text alone says recipe is found, with its words as the reason",
            urls.contains(seed.textOnly) && found.first { $0.url == seed.textOnly }?.why.contains("recipe") == true,
            "\(found.map(\.why))")
        let issues = await HistoryRecall.find("the github issue about tab sleep I read yesterday", for: manager)?.hits.map(\.url) ?? []
        record(
            "ask history: \"yesterday\" leaves out the older visit",
            issues.first == seed.freshIssue && !issues.contains(seed.oldIssue), "\(issues.map(\.absoluteString))")
        let lockedHits = await HistoryRecall.find("secret recipe last week", for: manager)?.hits.map(\.url) ?? []
        SpaceLock.shared.requireUnlock(for: seed.vault)  // marks it unlocked, as Touch ID would
        let openHits = await HistoryRecall.find("secret recipe last week", for: manager)?.hits.map(\.url) ?? []
        record(
            "ask history: a locked space's page is never found, by title or by text, until it's unlocked",
            !lockedHits.contains(seed.vaulted) && openHits.contains(seed.vaulted),
            "locked \(lockedHits.map(\.absoluteString)), open \(openHits.contains(seed.vaulted))")

        if let incognito = await Scripting.openWindow(incognito: true) {
            let none = await HistoryRecall.find("the recipe from last week", for: incognito)
            record("ask history: an incognito window asks nothing of history", none == nil)
            BrowserWindows.shared.window(of: incognito)?.close()
        } else {
            record("ask history: an incognito window opens", false)
        }

        // the section comes after the rows already shown, which stay where they were
        let engine = CommandBarEngine(manager: manager)
        let question = "the recipe from last week"
        let before = engine.items(input: question, scope: nil, textHits: [], suggestions: [])
        let after = engine.items(input: question, scope: nil, textHits: [], suggestions: [], recall: found)
        let first = after.firstIndex(where: \.isRecall)
        record(
            "ask history: \"From your history\" lands below the instant rows and moves none of them",
            first != nil && after.prefix(first ?? 0).map(\.id) == before.prefix(first ?? 0).map(\.id)
                && after.filter(\.isRecall).count <= CommandBarEngine.recallRows
                && after[first ?? 0].url == seed.recipe && after.first?.isSearch == true,
            "\(after.map(\.id))")

        record(
            "ask history: with no model, nothing reorders the section",
            await HistoryRecall.rerank(question, found) == nil || Addons.canRun(IntelligenceKeys.askHistory))
        HistoryRecall.reranker = stubReranker
        let picked = await HistoryRecall.rerank(question, found) ?? []
        record(
            "ask history: the reranker's order and reasons replace retrieval's",
            picked.first?.url == seed.recipe && picked.first?.why == "A recipe you read last week"
                && !picked.contains { $0.url == seed.textOnly },
            "\(picked.map(\.url.absoluteString))")
        await unseedRecall(manager, seed)

        // where a word starts, in titles a byte scan alone would misjudge
        let titles = [
            ("Crêpe recipes", true), ("Dinner–recipe", true), ("日本 recipe", true), ("\u{D4E} recipe", false), ("überrecipe", false),
            ("Precipes", false), ("Recipe\u{301}", false), ("Precipe, then a recipe", true), ("2recipe", false),
        ]
        let titled = titles.enumerated().map { i, title in
            HistoryEntry(url: URL(string: "https://words.example/\(i)")!, title: title.0, lastVisited: .now, visitCount: 1)
        }
        let worded = await HistoryRecall.find(
            RecallQuery(terms: ["recipes"], range: nil, question: ""), entries: titled, hiding: [], index: nil)
        let wrong = zip(titled, titles).filter { entry, title in worded.contains { $0.url == entry.url } != title.1 }.map(\.1.0)
        record("ask history: a word is found where one starts, whatever letters are around it", wrong.isEmpty, "\(wrong)")

        // retrieval runs per keystroke, off the main actor, over a profile-sized trail
        let trail = historyFixture()
        var slowest = 0.0
        for text in ["the recipe from last week", "that python actor issue i read", "swift release notes yesterday"] {
            for length in 1...text.count {
                let typed = String(text.prefix(length))
                let start = Date()
                if let query = RecallQuery.parse(typed) {
                    _ = await HistoryRecall.find(query, entries: trail, hiding: [], index: nil)
                }
                slowest = max(slowest, Date().timeIntervalSince(start))
            }
        }
        #if DEBUG
            let budget = 0.08
        #else
            let budget = 0.008
        #endif
        record(
            "perf: asking history keeps to the bar's keystroke budget", slowest < budget,
            "slowest keystroke \(ms(slowest)) over \(trail.count) entries, budget \(ms(budget))")
    }

    /// the bar with "From your history" under a question, light and dark
    static func testAskHistoryShots(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("ask history shots: the window is up", false)
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let folder = URL(filePath: "/private/tmp/artemis-perf/askhistoryshots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let seed = await seedRecall(manager)
        HistoryRecall.reranker = stubReranker
        let appearance = NSApp.appearance
        defer { NSApp.appearance = appearance }
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        manager.openNewTabBar()
        await settle(.seconds(2)) { window.firstResponder is NSTextView }
        let question = "the recipe from last week"
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: look)
            guard let field = window.firstResponder as? NSTextView else {
                record("ask history shots: the bar holds the keys (\(name))", false)
                continue
            }
            field.selectAll(nil)
            field.insertText(question, replacementRange: field.selectedRange())
            try? await Task.sleep(for: .milliseconds(1500))
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let path = folder.appending(path: "askhistory-\(name).png")
            let written = (try? png?.write(to: path)) != nil
            record("ask history shots: the bar draws the section (\(name))", written && field.string == question, path.path())
        }
        manager.isCommandBarVisible = false
        await unseedRecall(manager, seed)
    }
}
#endif
