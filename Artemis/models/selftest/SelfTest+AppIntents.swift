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
    /// Every intent and entity query, performed in-process against live spaces and
    /// tabs. Incognito must never surface in any of them.
    static func testAppIntents(manager: TabManager) async {
        func value<V: _IntentValue>(_ result: some IntentResult, _: V.Type) -> V? {
            (result as Any as? IntentResultContainer<V, Never, Never, Never>)?.value
        }
        func fails(_ body: () async throws -> Void) async -> Bool {
            do { try await body() } catch { return true }
            return false
        }
        func load(_ tab: BrowserTab, _ html: String, at url: String) async {
            tab.webView.loadHTMLString(html, baseURL: URL(string: url)!)
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                if !tab.webView.isLoading, tab.url != nil { break }
            }
        }
        let windows = BrowserWindows.shared
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let home = manager.currentSpace
        let profile = manager.currentProfile
        let work = manager.createSpace(
            name: "Intents SelfTest", icon: "star.fill", appearance: SpacePreset.all[1].appearance,
            profileID: profile.id)
        let focus = manager.createSpace(
            name: "Intents Focus", icon: "moon.fill", appearance: SpacePreset.all[2].appearance,
            profileID: profile.id)
        var opened: [NSWindow] = []
        defer {
            for window in opened { window.close() }
            defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
            manager.selectSpace(home)
            manager.deleteSpace(work)
            manager.deleteSpace(focus)
            if let main = mainWindow() { becomeKey(main) }
        }

        manager.selectSpace(work)
        let article = work.tabs[0]
        let filler = String(repeating: "Shortcuts reads this page as plain prose, sentence after sentence. ", count: 20)
        await load(
            article, """
            <html><head><title>qqintentsfixture page</title></head><body><nav><a href="/x">Menu</a></nav>
            <article><h1>Intents Fixture</h1><p>Some <strong>bold words</strong> and <a href="/linked">a link</a>.</p>
            <h2>Second Section</h2><ul><li>first</li><li>second</li></ul><p>\(filler)</p></article></body></html>
            """, at: "https://intents.selftest.example/article")

        // incognito: opened by its intent, then looked for everywhere
        let before = Set(windows.allManagers.map(ObjectIdentifier.init))
        let openedIncognito = await !fails { _ = try await OpenIncognitoWindowIntent().perform() }
        let incognito = windows.allManagers.first { $0.kind == .incognito && !before.contains(ObjectIdentifier($0)) }
        record("intents: Open Incognito Window opens one", openedIncognito && incognito != nil)
        if let incognito {
            let secret = incognito.newTab()
            windows.window(of: incognito).map { opened.append($0) }
            await load(
                secret, "<html><head><title>zzsecretintents</title></head><body>private</body></html>",
                at: "https://secret-intents.selftest.example/")
            let space = incognito.currentSpace
            let tabsSeen =
                ((try? await TabQuery().entities(matching: "zzsecretintents")) ?? [])
                + ((try? await TabQuery().entities(matching: "secret-intents")) ?? [])
                + ((try? await TabQuery().entities(for: [secret.id])) ?? [])
                + ((try? await TabQuery().suggestedEntities()) ?? [])
            record(
                "intents: no tab query finds an incognito tab",
                !tabsSeen.contains { $0.id == secret.id }, secret.displayTitle)
            let spacesSeen =
                ((try? await SpaceQuery().entities(for: [space.id])) ?? [])
                + ((try? await SpaceQuery().allEntities()) ?? [])
                + ((try? await SpaceQuery().entities(matching: space.name)) ?? [])
            record(
                "intents: no space query finds the incognito space", !spacesSeen.contains { $0.id == space.id })
            record(
                "intents: Spotlight's copy leaves incognito out",
                !SpotlightIndex.entries.contains { $0.id == secret.id || $0.id == space.id })
            let find = FindTabIntent()
            find.text = "zzsecretintents"
            let close = CloseTabIntent()
            close.target = TabEntity(secret)
            let show = ShowTabIntent()
            show.target = TabEntity(secret)
            let read = GetCurrentPageIntent()
            read.tab = TabEntity(secret)
            let refused = await (
                fails { _ = try await find.perform() }, fails { _ = try await close.perform() },
                fails { _ = try await show.perform() }, fails { _ = try await read.perform() })
            record(
                "intents: Find, Close, Show and Get Page refuse an incognito tab",
                refused == (true, true, true, true) && space.tabs.contains { $0 === secret }, "\(refused)")
            if let window = windows.window(of: incognito) { becomeKey(window) }
            let front = try? await GetCurrentPageIntent().perform()
            let frontURL = front.flatMap { value($0, PageEntity.self) }?.url
            record(
                "intents: Get Current Page reads a browser window, never the incognito one in front",
                frontURL != nil && frontURL?.host() != "secret-intents.selftest.example",
                frontURL?.absoluteString ?? "nothing")
            let history = SearchHistoryIntent()
            history.text = "secret-intents"
            let leaked = (try? await history.perform()).flatMap { value($0, [HistoryEntryEntity].self) } ?? []
            record("intents: history holds nothing incognito", leaked.isEmpty)
            record(
                "intents: AppleScript still sees incognito by default",
                Scripting.tabs(incognito: true).contains { $0 === secret })
            windows.window(of: incognito)?.close()
            opened.removeAll()
        }
        if let main = mainWindow() { becomeKey(main) }
        try? await Task.sleep(for: .milliseconds(300))

        let scoutWindow = ScoutWindow.open(URL(string: "https://scout.intents.selftest.example/")!)
        var scoutSpace: Space?
        for _ in 0..<30 where scoutSpace == nil {
            try? await Task.sleep(for: .milliseconds(50))
            scoutSpace = windows.allManagers.first { $0.kind == .scout }?.privateSpace
        }
        if let scoutSpace {
            let listed = ((try? await SpaceQuery().allEntities()) ?? []).contains { $0.id == scoutSpace.id }
            let into = NewTabIntent()
            into.space = SpaceEntity(scoutSpace)
            let openedInto = await !fails { _ = try await into.perform() }
            record(
                "intents: a Scout window's space is never offered or opened into",
                !listed && !openedInto && scoutSpace.tabs.count == 1, "listed \(listed), opened \(openedInto)")
            let shown = manager.selectedSpaceID
            manager.selectSpace(scoutSpace)
            record("spaces: a browser window never selects another window's own space", manager.selectedSpaceID == shown)
        } else {
            record("intents: a Scout window's space is never offered or opened into", false, "no Scout window")
        }
        scoutWindow.close()
        if let main = mainWindow() { becomeKey(main) }
        try? await Task.sleep(for: .milliseconds(300))

        // entities
        let spaceEntity = ((try? await SpaceQuery().entities(matching: "intents selftest")) ?? []).first
        record(
            "intents: a space by name, with its colour and profile",
            spaceEntity?.id == work.id && spaceEntity?.colour.count == 7 && spaceEntity?.colour.hasPrefix("#") == true
                && spaceEntity?.profile.id == profile.id && spaceEntity?.icon == "star.fill",
            "\(spaceEntity?.name ?? "nil") \(spaceEntity?.colour ?? "")")
        let allProfiles = (try? await ProfileQuery().allEntities()) ?? []
        let namedProfiles = (try? await ProfileQuery().entities(matching: profile.name)) ?? []
        record(
            "intents: profiles enumerate and search",
            allProfiles.count == manager.profiles.count && namedProfiles.contains { $0.id == profile.id })
        let tabEntity = ((try? await TabQuery().entities(for: [article.id])) ?? []).first
        record(
            "intents: a tab by its stable id, with title, url and space",
            tabEntity?.title == article.displayTitle && tabEntity?.url?.host() == "intents.selftest.example"
                && tabEntity?.space?.id == work.id, tabEntity?.title ?? "nil")
        let domains = Dictionary(SpotlightIndex.entries.map { ($0.id, $0.entry.domain) }) { first, _ in first }
        record(
            "intents: Spotlight's copy holds the space and its tab, under their profile's domain",
            domains[work.id] == profile.id.uuidString && domains[article.id] == profile.id.uuidString)
        await testSpotlightCleanup(manager: manager, space: work)

        // Open URL
        let workCount = work.tabs.count
        let open = OpenURLIntent()
        open.space = SpaceEntity(work)
        open.newWindow = false
        var rejected: [String] = []
        for bad in ["javascript:alert(1)", "data:text/html,<b>x</b>", "about:blank"] {
            open.url = URL(string: bad)!
            if await fails({ _ = try await open.perform() }) { rejected.append(bad) }
        }
        record(
            "intents: Open URL refuses javascript:, data: and about: addresses",
            rejected.count == 3 && work.tabs.count == workCount, rejected.joined(separator: " "))
        manager.selectSpace(home)
        open.url = URL(string: "https://open.intents.selftest.example/")!
        let openedTab = (try? await open.perform()).flatMap { value($0, TabEntity.self) }
        let live = work.tabs.first { $0.id == openedTab?.id }
        record(
            "intents: Open URL opens a tab in the chosen space and shows it",
            live?.lastAttemptedURL?.host() == "open.intents.selftest.example" && manager.currentSpace === work
                && manager.selectedTab === live)
        if let live { manager.close(live) }
        open.space = nil
        open.profile = ProfileEntity(profile)
        open.url = URL(string: "https://profile.intents.selftest.example/")!
        let byProfile = (try? await open.perform()).flatMap { value($0, TabEntity.self) }
        let profileSpace = manager.spaces.first { $0.profileID == profile.id }
        let profileTab = profileSpace?.tabs.first { $0.id == byProfile?.id }
        record("intents: Open URL with a profile lands in its first space", profileTab != nil)
        if let profileTab { manager.close(profileTab) }
        open.profile = nil
        open.space = SpaceEntity(work)
        open.newWindow = true
        open.url = URL(string: "https://window.intents.selftest.example/")!
        let mainsBefore = Set(windows.mainManagers.map(ObjectIdentifier.init))
        let windowTab = (try? await open.perform()).flatMap { value($0, TabEntity.self) }
        let newWindow = windows.mainManagers.first { !mainsBefore.contains(ObjectIdentifier($0)) }
        record(
            "intents: Open URL in a new window opens it on the space",
            newWindow?.currentSpace === work && newWindow?.selectedTab?.id == windowTab?.id && windowTab != nil)
        if let newWindow, let window = windows.window(of: newWindow) {
            if let tab = work.tabs.first(where: { $0.id == windowTab?.id }) { newWindow.close(tab) }
            window.close()
        }
        if let main = mainWindow() { becomeKey(main) }
        try? await Task.sleep(for: .milliseconds(300))

        // New Tab, Switch, Find, Show, Close
        manager.selectSpace(home)
        let newTab = NewTabIntent()
        newTab.space = SpaceEntity(work)
        let blank = (try? await newTab.perform()).flatMap { value($0, TabEntity.self) }
        let blankTab = work.tabs.first { $0.id == blank?.id }
        record(
            "intents: New Tab in Space opens a tab there and switches to it",
            blankTab != nil && manager.currentSpace === work && manager.selectedTab === blankTab)
        newTab.url = URL(string: "javascript:alert(1)")
        record("intents: New Tab refuses a javascript: address", await fails { _ = try await newTab.perform() })

        let switchTo = SwitchSpaceIntent()
        switchTo.target = SpaceEntity(home)
        _ = try? await switchTo.perform()
        record("intents: Switch to Space", manager.selectedSpaceID == home.id)
        let spotlightBefore = defaults.object(forKey: SpotlightIndex.enabledKey)
        defaults.set(false, forKey: SpotlightIndex.enabledKey)
        let unnamed = ((try? await SpaceQuery().suggestedEntities()) ?? []).isEmpty
        record("intents: Siri's phrases name no space while spaces stay out of Spotlight", unnamed)
        defaults.set(true, forKey: SpotlightIndex.enabledKey)
        let named = ((try? await SpaceQuery().suggestedEntities()) ?? []).contains { $0.id == home.id }
        work.requiresUnlock = true
        let suggested = ((try? await SpaceQuery().suggestedEntities()) ?? []).contains { $0.id == work.id }
        defaults.set(spotlightBefore, forKey: SpotlightIndex.enabledKey)
        let pickable = ((try? await SpaceQuery().allEntities()) ?? []).contains { $0.id == work.id }
        record(
            "intents: Siri's phrases never suggest a locked space, which can still be picked",
            named && !suggested && pickable)
        switchTo.target = SpaceEntity(work)
        let lockedRefused = await fails { _ = try await switchTo.perform() }
        let lockedHidden = ((try? await TabQuery().entities(matching: "qqintentsfixture")) ?? []).isEmpty
        work.requiresUnlock = false
        record(
            "intents: a locked space can't be switched to and shows no tabs",
            lockedRefused && lockedHidden && manager.selectedSpaceID == home.id)

        let find = FindTabIntent()
        find.text = "QQIntentsFixture"
        let found = (try? await find.perform()).flatMap { value($0, TabEntity.self) }
        find.space = SpaceEntity(home)
        record(
            "intents: Find Tab matches a title, within a space if given",
            found?.id == article.id, found?.title ?? "nothing")
        record("intents: and finds nothing in another space", await fails { _ = try await find.perform() })

        let show = ShowTabIntent()
        show.target = TabEntity(article)
        _ = try? await show.perform()
        record("intents: Show Tab switches to its space and selects it", manager.selectedTab === article)

        let page = (try? await GetCurrentPageIntent().perform()).flatMap { value($0, PageEntity.self) }
        let markdown = page?.markdown ?? ""
        record(
            "intents: Get Current Page returns the front page as Markdown",
            page?.url?.absoluteString == "https://intents.selftest.example/article"
                && page?.title == article.displayTitle
                && markdown.hasPrefix("# qqintentsfixture page\n\n## Intents Fixture") && markdown.contains("## Second Section")
                && markdown.contains("**bold words**")
                && markdown.contains("[a link](https://intents.selftest.example/linked)")
                && markdown.contains("- first\n- second") && !markdown.contains("Menu"),
            String(markdown.prefix(240)).replacingOccurrences(of: "\n", with: "⏎"))
        let lazyPage = FileManager.default.temporaryDirectory
            .appendingPathComponent("intents-lazy-\(UUID().uuidString).html")
        try? Data("<html><head><title>Lazy</title></head><body><p>qqwokenbyintent</p></body></html>".utf8)
            .write(to: lazyPage)
        let lazy = BrowserTab(restoring: lazyPage, pinned: false, lastAccessed: .now)
        work.tabs.append(lazy)
        work.normalizeTree()
        let readLazy = GetCurrentPageIntent()
        readLazy.tab = TabEntity(lazy)
        let woken = (try? await readLazy.perform()).flatMap { value($0, PageEntity.self) }
        record(
            "intents: Get Current Page wakes a tab not yet loaded",
            woken?.markdown.contains("qqwokenbyintent") == true && woken?.url?.lastPathComponent == lazyPage.lastPathComponent,
            woken?.markdown.replacingOccurrences(of: "\n", with: "⏎") ?? "nothing")
        manager.close(lazy)
        let racing = BrowserTab(restoring: lazyPage, pinned: false, lastAccessed: .now)
        work.tabs.append(racing)
        work.normalizeTree()
        let readRacing = GetCurrentPageIntent()
        readRacing.tab = TabEntity(racing)
        let reading = Task { _ = try await readRacing.perform() }
        for _ in 0..<500 where racing.pendingURL != nil { try? await Task.sleep(for: .milliseconds(10)) }
        work.requiresUnlock = true
        let lockedMeanwhile = await fails { try await reading.value }
        work.requiresUnlock = false
        record("intents: Get Current Page refuses a tab whose space locked while it woke", lockedMeanwhile)
        manager.close(racing)
        try? FileManager.default.removeItem(at: lazyPage)
        let nested = await ReaderMode.markdown(
            for: .init(
                title: "t", html: "<ol><li>one<ul><li>inner</li></ul></li></ol><blockquote><p>said</p></blockquote>"
                    + "<pre><code>let x = 1</code></pre><p><img src=\"/i.png\" alt=\"pic\" /></p>",
                url: URL(string: "https://intents.selftest.example/a/")!, wordCount: 0))
        record(
            "intents: Markdown nests lists and keeps quotes, code and images",
            nested == "1. one\n  - inner\n\n> said\n\n```\nlet x = 1\n```\n\n![pic](https://intents.selftest.example/i.png)",
            nested.replacingOccurrences(of: "\n", with: "⏎"))

        if let blankTab {
            let close = CloseTabIntent()
            close.target = TabEntity(blankTab)
            _ = try? await close.perform()
            record("intents: Close Tab closes it", !work.tabs.contains { $0 === blankTab })
        }

        // Search History
        let visit = URL(string: "https://intents-history.selftest.example/page")!
        profile.history.record(url: visit, title: "Intents History Page")
        let history = SearchHistoryIntent()
        history.text = "intents-history"
        history.limit = 5
        let hits = (try? await history.perform()).flatMap { value($0, [HistoryEntryEntity].self) } ?? []
        record(
            "intents: Search History returns urls and titles",
            hits.contains { $0.url == visit && $0.title == "Intents History Page" }, "\(hits.count) hits")
        history.limit = -1
        let unlimited = (try? await history.perform()).flatMap { value($0, [HistoryEntryEntity].self) }
        record("intents: Search History with a negative limit finds nothing", unlimited?.isEmpty == true)
        profile.history.forget { $0.url == visit }
        let crowded = BrowserCore.shared.profiles[0]
        let later = manager.createProfile(name: "Intents History SelfTest", icon: "clock")
        let crowd = (0..<3).map { URL(string: "https://intents-crowd.selftest.example/\($0)")! }
        for url in crowd { crowded.history.record(url: url, title: "Crowd") }
        let best = URL(string: "https://intents-crowd.selftest.example/best")!
        later.history.record(url: best, title: "intents-crowd best")
        history.text = "intents-crowd"
        history.limit = 3
        let merged = (try? await history.perform()).flatMap { value($0, [HistoryEntryEntity].self) } ?? []
        record(
            "intents: Search History ranks every profile's pages as one list",
            merged.count == 3 && merged.first?.url == best, merged.map(\.url.path).joined(separator: " "))
        crowded.history.forget { crowd.contains($0.url) }
        manager.deleteProfile(later)

        // Focus filter
        manager.selectSpace(home)
        let on = SpaceFocusFilter()
        on.space = SpaceEntity(focus)
        let off = SpaceFocusFilter()
        _ = try? await on.perform()
        let switched = manager.selectedSpaceID == focus.id
        _ = try? await off.perform()
        record(
            "focus: the Focus switches the front window to its space, and back when it ends",
            switched && manager.selectedSpaceID == home.id)
        _ = try? await on.perform()
        manager.selectSpace(work)
        _ = try? await off.perform()
        record("focus: a space you moved to yourself stays when the Focus ends", manager.selectedSpaceID == work.id)
        let byProfile2 = SpaceFocusFilter()
        byProfile2.profile = ProfileEntity(profile)
        _ = try? await byProfile2.perform()
        let profileFirst = manager.spaces.first { $0.profileID == profile.id }
        let wentToProfile = manager.selectedSpaceID == profileFirst?.id
        _ = try? await off.perform()
        record(
            "focus: a profile picks its first space, and the Focus ending goes back",
            wentToProfile && manager.selectedSpaceID == work.id)

        // the build's App Intents metadata lists them
        let metadata = Bundle.main.url(forResource: "Metadata", withExtension: "appintents")
            .flatMap { try? Data(contentsOf: $0.appendingPathComponent("extract.actionsdata")) }
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let listed = [
            "OpenURLIntent", "NewTabIntent", "SwitchSpaceIntent", "FindTabIntent", "ShowTabIntent",
            "CloseTabIntent", "GetCurrentPageIntent", "SearchHistoryIntent", "OpenIncognitoWindowIntent",
            "SpaceFocusFilter",
        ]
        let missing = listed.filter { !metadata.contains($0) }
        record("intents: the bundle's App Intents metadata lists every intent", missing.isEmpty, missing.joined(separator: " "))
    }

    /// What Spotlight is told to forget on each deletion, read at the index's own
    /// sink. Self-test runs never index, so nothing reaches the real Spotlight.
    private static func testSpotlightCleanup(manager: TabManager, space: Space) async {
        var removals: [SpotlightIndex.Removal] = []
        let liveSink = SpotlightIndex.sink
        SpotlightIndex.sink = { removals.append($0) }
        let defaults = UserDefaults.standard
        let setting = defaults.object(forKey: SpotlightIndex.enabledKey)
        defer {
            SpotlightIndex.sink = liveSink
            defaults.set(setting, forKey: SpotlightIndex.enabledKey)
        }

        let closing = manager.newTab(select: false, in: space)
        manager.close(closing)
        record("spotlight: closing a tab forgets it", removals.last == .items([closing.id]), "\(removals)")

        let scratch = manager.createProfile(name: "Spotlight SelfTest", icon: "magnifyingglass")
        let scratchSpace = manager.createSpace(
            name: "Spotlight Scratch", icon: "star", appearance: SpacePreset.all[1].appearance, profileID: scratch.id)
        manager.selectSpace(space)
        scratch.archiveAfterHours = 1
        let stale = BrowserTab(
            restoring: URL(string: "https://stale.intents.selftest.example/")!, pinned: false, lastAccessed: .distantPast)
        stale.customName = "SelfTest Stale"
        scratchSpace.tabs.append(stale)
        scratchSpace.normalizeTree()
        removals = []
        manager.archiveStaleTabs()
        record(
            "spotlight: archiving a stale tab forgets it",
            removals.contains(.items([stale.id])) && !scratchSpace.tabs.contains { $0 === stale }, "\(removals)")
        record(
            "archive: a stale tab is filed with the name you gave it",
            scratch.archive.entries.contains { $0.name == "SelfTest Stale" })

        let doomedTabs = Set(scratchSpace.tabs.map(\.id))
        manager.deleteSpace(scratchSpace)
        record(
            "spotlight: deleting a space forgets it and its tabs",
            removals.last == .items(doomedTabs.union([scratchSpace.id])), "\(removals)")

        await PrivacyCleaner.clear(.history, range: .hour, in: scratch, manager: manager)
        record("spotlight: clearing history forgets the profile's domain", removals.last == .profile(scratch.id))
        removals = []
        await PrivacyCleaner.clear(.cache, range: .all, in: scratch, manager: manager)
        record("spotlight: Clear Browsing Data forgets the profile's domain", removals == [.profile(scratch.id)])
        manager.deleteProfile(scratch)
        record("spotlight: deleting a profile forgets its domain", removals.last == .profile(scratch.id))

        let favourite = manager.newTab(select: false, in: space)
        manager.toggleEssential(favourite)
        manager.removeEssential(favourite)
        record("spotlight: removing a favourite forgets it", removals.last == .items([favourite.id]))

        removals = []
        defaults.set(false, forKey: SpotlightIndex.enabledKey)
        SpotlightIndex.enabledDidChange()
        record(
            "spotlight: switching the setting off forgets everything",
            removals == [.everything] && !SpotlightIndex.isEnabled)
        defaults.set(true, forKey: SpotlightIndex.enabledKey)
        SpotlightIndex.enabledDidChange()
        record("spotlight: switching it back on forgets nothing", removals == [.everything])
    }

    @concurrent
    nonisolated static func osascript(_ source: String) async -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return "osascript did not start" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
