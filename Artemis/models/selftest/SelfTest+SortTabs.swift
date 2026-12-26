// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AVFoundation
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a scratch space holding `pages` as loose, unloaded tabs, in that order from the top of Today
    private static func sortScratch(_ manager: TabManager, _ pages: [(url: String, title: String)]) -> Space {
        let space = manager.createSpace(
            name: "Sort", icon: "folder", appearance: SpacePreset.all[0].appearance, profileID: manager.currentProfile.id)
        manager.isCommandBarVisible = false
        for page in pages {
            let tab = BrowserTab(restoring: URL(string: page.url)!, pinned: false)
            tab.adopt(restoredTitle: page.title)
            space.tabs.append(tab)
            space.todayEntries.append(.tab(tab.id))
        }
        space.normalizeTree()
        return space
    }

    private static func dropScratch(_ space: Space, from manager: TabManager, home: Space) {
        manager.selectSpace(home, animatePosition: false)
        manager.deleteSpace(space)
        manager.undo.removeAllActions()
    }

    private static func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
    /// a control says its label; a text says its value
    private static func said(_ e: NSObject) -> [String] { ["accessibilityLabel", "accessibilityValue"].compactMap { ax(e, $0) as? String } }
    /// every accessibility element under `e` that says something matching
    private static func labelled(_ match: (String) -> Bool, in e: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 60 else { return [] }
        let children = (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        return (said(e).contains(where: match) ? [e] : []) + children.flatMap { labelled(match, in: $0, depth: depth + 1) }
    }
    private static func find(_ match: (String) -> Bool, in content: NSView) async -> NSObject? {
        for _ in 0..<30 {
            if let found = labelled(match, in: content).first { return found }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
    private static func axFrame(_ e: NSObject) -> CGRect { (ax(e, "accessibilityFrame") as? NSValue)?.rectValue ?? .null }

    /// the sidebar's Tidy as a click reaches it: filed at once, put back exactly by ⌘Z or the note's Undo
    static func testTidy(manager: TabManager) async {
        let namer = SortTabs.namer
        let home = manager.currentSpace
        defer { SortTabs.namer = namer }
        SortTabs.namer = { _, _ in nil }
        let space = sortScratch(manager, [
            ("https://stay.example/alfama", "Alfama Patio Hostel, Lisbon"), ("https://code.example/atlas/pulls", "Atlas pull requests"),
            ("https://eat.example/lisbon", "Where to eat in Lisbon"), ("https://c.example/", "Weather"),
            ("https://stay.example/atlas-spec", "Atlas sync spec"), ("https://d.example/", "Radio"),
        ])
        defer { dropScratch(space, from: manager, home: home) }
        manager.selectSpace(space, animatePosition: false)
        manager.undo.removeAllActions()
        let before = space.todayEntries
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView else { return record("tidy: the window is up", false) }
        func find(_ match: (String) -> Bool) async -> NSObject? { await Self.find(match, in: content) }
        func note() -> String? { labelled({ $0.hasPrefix("Tidied ") }, in: content).first.flatMap { said($0).first { $0.hasPrefix("Tidied ") } } }
        func sorted() async -> Bool {
            guard let offer = await find({ $0 == "Tidy Tabs" }) else { return false }
            _ = offer.perform(Selector(("accessibilityPerformPress")))
            for _ in 0..<30 where space.folders.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
            return space.folders.count == 2
        }
        func restored() -> Bool { space.todayEntries == before && space.folders.isEmpty }

        let filed = await sorted()
        let shown = await find { $0.hasPrefix("Tidied ") } != nil
        record(
            "tidy: one click on the sidebar's Tidy at six loose tabs files them at once, as one ⌘Z",
            filed && manager.undo.undoActionName == "Tidy Tabs" && shown,
            "\(space.folders.count) folders · \(manager.undo.undoActionName) · \(note() ?? "no note")")
        let undo = await find { $0 == "Undo Tidy Tabs" }
        _ = undo?.perform(Selector(("accessibilityPerformPress")))
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "tidy: the note's Undo puts every tab back exactly, and the note goes",
            undo != nil && restored() && note() == nil,
            "\(space.todayEntries.count) entries · \(space.folders.count) folders · \(note() ?? "no note")")

        let again = await sorted()
        manager.undo.undo()
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "tidy: ⌘Z puts every tab back exactly, and the note goes",
            again && restored() && note() == nil,
            "\(space.todayEntries.count) entries · \(space.folders.count) folders · \(note() ?? "no note")")
    }

    /// where Tidy is offered: on the rule over Today from six loose tabs, never on the New Tab row,
    /// and only in a main window
    static func testTidyOffer(manager: TabManager) async {
        let home = manager.currentSpace
        let style = UserDefaults.standard.string(forKey: SpaceHeaderStyle.storageKey)
        UserDefaults.standard.set(SpaceHeaderStyle.name.rawValue, forKey: SpaceHeaderStyle.storageKey)
        defer { UserDefaults.standard.set(style, forKey: SpaceHeaderStyle.storageKey) }
        let space = sortScratch(manager, [])
        defer { dropScratch(space, from: manager, home: home) }
        func add(_ n: Int) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://tidy.example/\(n)")!, pinned: false)
            tab.adopt(restoredTitle: "Tidy page \(n)")
            space.tabs.append(tab)
            space.todayEntries.append(.tab(tab.id))
            return tab
        }
        var n = 0
        while space.looseTodayCount < TabManager.sortOfferCount {
            n += 1
            _ = add(n)
        }
        manager.selectSpace(space, animatePosition: false)
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView else { return record("tidy offer: the window is up", false) }
        func offers() -> [NSObject] { labelled({ $0 == "Tidy Tabs" }, in: content) }
        func absent() async -> Bool {
            try? await Task.sleep(for: .milliseconds(700))
            return offers().isEmpty
        }
        // level with an "Unpinned" heading and past its right end, and in no New Tab row, once the sidebar settles
        func onRule() async -> (Bool, String) {
            var seen = "no offer"
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                let found = offers()
                guard found.count == 1 else {
                    seen = "\(found.count) offers"
                    continue
                }
                let tidy = axFrame(found[0]), centre = CGPoint(x: tidy.midX, y: tidy.midY)
                let rules = labelled({ $0 == "Unpinned" }, in: content).map(axFrame)
                let rows = labelled({ $0.contains("New Tab") }, in: content).map(axFrame)
                seen = "tidy \(tidy.integral) · rules \(rules.map(\.integral)) · rows \(rows.map(\.integral))"
                let level = rules.contains { abs($0.midY - tidy.midY) <= 2 && tidy.minX >= $0.maxX - 1 }
                if level, !rows.isEmpty, !rows.contains(where: { $0.contains(centre) }) { return (true, seen) }
            }
            return (false, seen)
        }

        let (bare, bareSaid) = await onRule()
        record(
            "tidy offer: at six loose tabs and nothing pinned, a rule over Today carries Tidy, and the New Tab row carries none",
            bare && space.pinnedTabs.isEmpty && space.looseTodayCount == TabManager.sortOfferCount, "\(space.looseTodayCount) loose · \(bareSaid)")
        let row = CommandBarEngine(manager: manager).action("sort-tabs")?.symbol
        let item = NSMenu(entries: [.button("Tidy Tabs", Broom.name) {}]).items.first?.image
        record(
            "tidy offer: the ⌘T row and the menus draw the broom, a template that takes the ink around it",
            row == Broom.name && item === Broom.image && Broom.image.isTemplate, "row \(row ?? "none")")

        UserDefaults.standard.set(SpaceHeaderStyle.line.rawValue, forKey: SpaceHeaderStyle.storageKey)
        var lined: [NSObject] = [], header: [CGRect] = [], inHeader = false
        for _ in 0..<30 where !inHeader {
            try? await Task.sleep(for: .milliseconds(100))
            lined = offers()
            header = labelled({ $0 == space.name }, in: content).map(axFrame)
            inHeader = lined.count == 1 && header.contains { $0.contains(CGPoint(x: axFrame(lined[0]).midX, y: axFrame(lined[0]).midY)) }
        }
        record(
            "tidy offer: under a Line header with nothing pinned, Tidy sits on that line, once",
            inHeader, "\(lined.map { axFrame($0).integral }) in \(header.map(\.integral))")
        UserDefaults.standard.set(SpaceHeaderStyle.name.rawValue, forKey: SpaceHeaderStyle.storageKey)

        n += 1
        manager.togglePin(add(n))
        let (pinned, pinnedSaid) = await onRule()
        record(
            "tidy offer: with pinned tabs above it, the pinned/today rule carries Tidy at six loose tabs",
            pinned && space.pinnedTabs.count == 1 && space.looseTodayCount == TabManager.sortOfferCount,
            "\(space.looseTodayCount) loose · \(pinnedSaid)")

        if let loose = space.todayTabs.last { manager.togglePin(loose) }
        let five = await absent()
        record(
            "tidy offer: at five loose tabs no Tidy is offered",
            five && space.looseTodayCount == TabManager.sortOfferCount - 1, "\(space.looseTodayCount) loose · \(offers().count) offers")

        await testTidyOfferElsewhere()
    }

    /// the rule's Tidy, light and dark, into the bench directory's `tidyshots`
    static func stageTidyShots(manager: TabManager) async {
        let home = manager.currentSpace, hadAppearance = NSApp.appearance
        let space = sortScratch(manager, (1...TabManager.sortOfferCount).map { ("https://notes.example/\($0)", "Notes \($0)") })
        defer {
            NSApp.appearance = hadAppearance
            dropScratch(space, from: manager, home: home)
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("tidy shots: the window is up", false)
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "tidyshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        var saved = 0
        for (name, appearance, dark) in [
            ("light", SpaceAppearance.solid(RGBA(0.93, 0.93, 0.92)), false), ("dark", .solid(RGBA(0.12, 0.12, 0.14)), true),
        ] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            space.appearance = appearance
            manager.selectSpace(space, animatePosition: false)
            var tidy: NSObject?
            await settle(.seconds(6)) {
                tidy = labelled({ $0 == "Tidy Tabs" }, in: content).first { axFrame($0).width < 200 }
                return tidy != nil
            }
            try? await Task.sleep(for: .seconds(1))
            guard let tidy, let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            else { continue }
            // 196 × 44 pt ending just past the rule's right end
            let frame = axFrame(tidy), scale = CGFloat(image.width) / window.frame.width
            let crop = CGRect(x: frame.maxX - window.frame.minX - 190, y: window.frame.maxY - frame.midY - 22, width: 196, height: 44)
            guard let piece = image.cropping(to: crop.applying(.init(scaleX: scale, y: scale)).integral) else { continue }
            try? NSBitmapImageRep(cgImage: piece).representation(using: .png, properties: [:])?.write(to: out.appending(path: "\(name).png"))
            saved += 1
        }
        record("tidy shots: the rule, light and dark", saved == 2, out.path)
    }

    /// a Scout window and an incognito one, each holding six loose tabs, offer no Tidy
    private static func testTidyOfferElsewhere() async {
        let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
        IncognitoWindow.open()
        var found: [(window: NSWindow, manager: TabManager)] = []
        await settle {
            found = NSApp.windows.compactMap { w in BrowserWindows.shared.manager(for: w).map { (w, $0) } }
                .filter { $0.manager.kind != .main }
            return Set(found.map(\.manager.kind)) == [.scout, .incognito]
        }
        var seen: [(kind: WindowKind, loose: Int, offers: Int)] = []
        for (window, manager) in found {
            let space = manager.currentSpace
            for n in 0..<TabManager.sortOfferCount {
                let tab = BrowserTab(restoring: URL(string: "https://tidy.example/away/\(n)")!, pinned: false)
                space.tabs.append(tab)
                space.todayEntries.append(.tab(tab.id))
            }
            try? await Task.sleep(for: .milliseconds(700))
            seen.append((manager.kind, space.looseTodayCount, window.contentView.map { labelled({ $0 == "Tidy Tabs" }, in: $0).count } ?? -1))
        }
        record(
            "tidy offer: a Scout window and an incognito window offer no Tidy at six loose tabs",
            seen.count == 2 && seen.allSatisfy { $0.loose >= TabManager.sortOfferCount && $0.offers == 0 }, "\(seen)")
        for (window, _) in found { window.close() }
        if !found.contains(where: { $0.window === scoutWindow }) { scoutWindow.close() }
    }

    static func testSortTabs(manager: TabManager) async {
        let namer = SortTabs.namer
        let home = manager.currentSpace
        defer { SortTabs.namer = namer }
        testSortGrouping()
        let space = sortScratch(manager, [
            ("https://stay.example/alfama", "Alfama Patio Hostel, Lisbon"), ("https://code.example/atlas/pulls", "Atlas pull requests"),
            ("https://eat.example/lisbon", "Where to eat in Lisbon"), ("https://c.example/", "Weather"),
            ("https://stay.example/atlas-spec", "Atlas sync spec"), ("https://d.example/", "Radio"),
        ])
        defer { dropScratch(space, from: manager, home: home) }
        let loose = SortTabs.loose(in: space)
        let ids = loose.map(\.id)
        record("sort tabs: the scratch tabs are loose", loose.count == 6, "\(loose.count)")
        guard loose.count == 6 else { return }
        record("sort tabs: the sidebar counts the loose tabs it offers to sort", space.looseTodayCount == space.todayEntries.count && TabManager.sortOfferCount > 2, "\(space.looseTodayCount)")

        // no model: the plan still groups by subject across sites, with a name from the tabs' own words
        SortTabs.namer = { _, _ in nil }
        let plain = SortTabsPlan(space: space)
        await plain.sort()
        let plainNames = plain.folders.map(\.name).sorted()
        let plainTabs = plain.folders.sorted { $0.name < $1.name }.map { $0.tabs.map(\.id) }
        record(
            "sort tabs: without a model it groups by subject, not by site",
            plainNames == ["Atlas", "Lisbon"] && plainTabs == [[ids[1], ids[4]], [ids[0], ids[2]]], "\(plainNames) \(plainTabs.map(\.count))")

        // a model's name lands when it is built on the folder's subject and names no site
        SortTabs.namer = { shares, _ in shares.first == "Lisbon" ? "LISBON TRIP" : "Stay Pages" }
        let draft = SortTabsPlan(space: space)
        await draft.sort()
        let named = draft.folders.map(\.name).sorted()
        record("sort tabs: a fitting model name replaces the plan's, a stray one does not", named == ["Atlas", "Lisbon Trip"], "\(named)")
        record(
            "sort tabs: a name off the subject or holding a site's name is refused",
            SortTabs.accepted("Hotel Research", shares: ["Lisbon", "Hostel"], hosts: ["stay.example"]) == nil
                && SortTabs.accepted("Stay Lisbon", shares: ["Lisbon"], hosts: ["stay.example"]) == nil
                && SortTabs.accepted(" \"Lisbon Trip\" ", shares: ["Lisbon"], hosts: ["stay.example"]) == "Lisbon Trip")
        manager.undo.removeAllActions()
        try? await Task.sleep(for: .milliseconds(100))
        let before = space.todayEntries
        let moved = manager.sortTabs(draft)
        let made = space.folders.map { "\($0.name): \(space.tabIDs(under: .folder($0.id)).map { ids.firstIndex(of: $0) ?? -1 })" }.sorted()
        let onTop = space.todayEntries.prefix(2).allSatisfy { if case .folder = $0 { true } else { false } }
        record(
            "sort tabs: it files those tabs in those folders, at the top of Today, and counts them",
            made == ["Atlas: [1, 4]", "Lisbon Trip: [0, 2]"] && onTop && moved.tabs == 4 && moved.folders == 2, "\(made) \(moved)")
        record("sort tabs: a tab in no folder stays loose", space.todayEntries.contains(.tab(ids[3])))
        record("sort tabs: ⌘Z names the tidy", manager.undo.undoActionName == "Tidy Tabs", manager.undo.undoActionName)
        manager.undo.undo()
        record(
            "sort tabs: one ⌘Z restores the exact prior order",
            space.todayEntries == before && space.folders.isEmpty,
            "\(space.todayEntries.count) entries · \(space.folders.count) folders")

        await testSortAgain(manager: manager, space: space, ids: ids)

        // nothing shares a subject: one folder per site is the last resort
        let sites = sortScratch(manager, [
            ("https://a.example/1", "One"), ("https://b.example/x", "Two"), ("https://www.a.example/2", "Three"), ("https://c.example/", "Four"),
        ])
        let bySite = SortTabsPlan(space: sites)
        await bySite.sort()
        record(
            "sort tabs: tabs with nothing in common fall back to their sites",
            bySite.folders.map(\.name) == ["a.example"] && bySite.folders.first?.tabs.count == 2, "\(bySite.folders.map(\.name))")
        dropScratch(sites, from: manager, home: space)

        await testSortReadsPage(manager: manager)
        await testCloseDuplicates(manager: manager, home: home)
        await testSortTabsIncognito()
    }

    /// the grouper alone on each scenario: every wanted folder whole, nothing else filed
    private static func testSortGrouping() {
        for scenario in SortScenarios.all {
            let items = scenario.pages.map {
                SortItem(
                    title: $0.title, host: $0.host, site: PasswordStore.registrableDomain($0.host) ?? $0.host,
                    path: "\($0.path) \(SortGrouping.countries(inPath: $0.path))", about: String($0.words.prefix(300)))
            }
            let clock = ContinuousClock.now
            let groups = SortGrouping.groups(items)
            let took = ContinuousClock.now - clock
            let got = groups.map { group in Set(group.folder.members.map { scenario.pages[$0].group ?? "-" }).sorted().joined(separator: "+") + "×\(group.folder.members.count)" }.sorted()
            let wanted = Dictionary(grouping: scenario.pages.compactMap(\.group), by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted()
            let names = groups.map(\.folder.name)
            let clean = !names.contains { name in scenario.banned.contains { name.lowercased().contains($0) } }
            record("sort tabs: \(scenario.name) groups by purpose with no model", got == wanted && clean, "\(names) \(got) in \(took)")
        }
    }

    /// a second sort: filed tabs are not asked about again, and a new tab on a filed subject joins that folder
    private static func testSortAgain(manager: TabManager, space: Space, ids: [BrowserTab.ID]) async {
        SortTabs.namer = { _, _ in nil }
        let first = SortTabsPlan(space: space)
        await first.sort()
        manager.sortTabs(first)
        let late = BrowserTab(restoring: URL(string: "https://fly.example/lisbon")!, pinned: false)
        late.adopt(restoredTitle: "Flights to Lisbon")
        let twin = BrowserTab(restoring: URL(string: "https://fly.example/lisbon#fares")!, pinned: false)
        twin.adopt(restoredTitle: "Flights to Lisbon")
        for tab in [late, twin] {
            space.tabs.append(tab)
            space.todayEntries.append(.tab(tab.id))
        }
        late.lastAccessed = Date()
        twin.lastAccessed = Date(timeIntervalSinceNow: -60)
        let again = SortTabsPlan(space: space)
        await again.sort()
        let lisbon = space.folders.first { $0.name == "Lisbon" }
        let offer = again.folders.map { "\($0.name) \($0.existing == lisbon?.id) \($0.tabs.count)" }
        record("sort tabs: a second sort only sends new tabs to the folder already made", lisbon != nil && offer == ["Lisbon true 2"], "\(offer)")
        record("sort tabs: the plan finds the duplicate", again.duplicates.map(\.id) == [twin.id], "\(again.duplicates.count)")
        manager.undo.removeAllActions()
        try? await Task.sleep(for: .milliseconds(100))
        let before = space.todayEntries, folders = space.folders.count
        manager.sortTabs(again)
        let inside = lisbon.map { space.tabIDs(under: .folder($0.id)) } ?? []
        record(
            "sort tabs: it joins the existing folder and closes nothing",
            inside == [ids[0], ids[2], late.id, twin.id] && space.folders.count == folders, "\(inside.count) inside")
        manager.undo.undo()
        record("sort tabs: one ⌘Z undoes the filing", space.todayEntries == before, "\(space.todayEntries.count) of \(before.count)")
    }

    /// a live page's description and opening words reach the grouper; a private tab's never do
    private static func testSortReadsPage(manager: TabManager) async {
        let html = "<html><head><title>Stay</title><meta name=description content='A hostel in Alfama'></head><body><h1>Patio</h1><p>Lisbon, Portugal</p></body></html>"
        guard let served = serveLoopback(html, seen: { _ in }) else { return record("sort tabs: a loopback page to read", false) }
        defer { Darwin.close(served.socket) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/hotel/pt/patio")!, select: true, opensBar: false)
        await tab.settle()
        await settle(.seconds(10)) { tab.url?.scheme == "http" && !tab.webView.isLoading }
        let read = await SortTabs.items([tab], index: nil, readsPages: true)
        let kept = await SortTabs.items([tab], index: nil, readsPages: false)
        record(
            "sort tabs: a live page is read for its description, heading and opening words",
            read.first?.about == "A hostel in Alfama. Patio. Patio Lisbon, Portugal" && read.first?.path.contains("Portugal") == true,
            "\(read.first?.about ?? "nil") · \(read.first?.path ?? "")")
        record("sort tabs: a locked space's pages are not read", kept.first?.about == "")
        manager.close(tab)
    }

    private static func testCloseDuplicates(manager: TabManager, home: Space) async {
        let space = sortScratch(manager, [
            ("https://e.example/p#one", "P one"), ("https://e.example/p#two", "P two"), ("https://e.example/p", "P"),
            ("https://f.example/", "F"), ("https://e.example/q", "Q"),
        ])
        defer { dropScratch(space, from: manager, home: home) }
        let tabs = SortTabs.loose(in: space)
        guard tabs.count == 5 else { return record("sort tabs: duplicates staged", false, "\(tabs.count)") }
        for (index, tab) in tabs.enumerated() { tab.lastAccessed = Date(timeIntervalSinceNow: -Double(100 - index)) }
        tabs[1].lastAccessed = Date()
        manager.selectedTabID = space.tabs.first { !tabs.contains($0) }?.id
        record("sort tabs: Close Duplicate Tabs is offered", Sidebar.headerMenuEntries(space, in: manager).contains { $0.title == "Close Duplicate Tabs" })
        manager.undo.removeAllActions()
        try? await Task.sleep(for: .milliseconds(100))
        let before = space.todayEntries
        manager.closeDuplicateTabs()
        let left = Set(space.tabs.map(\.id))
        record(
            "sort tabs: Close Duplicates keeps the most recent one per address",
            left.contains(tabs[1].id) && !left.contains(tabs[0].id) && !left.contains(tabs[2].id)
                && left.contains(tabs[3].id) && left.contains(tabs[4].id),
            tabs.map { left.contains($0.id) ? "kept" : "closed" }.joined(separator: " "))
        record("sort tabs: nothing left to close", manager.duplicateTabs.isEmpty)
        manager.undo.undo()
        record(
            "sort tabs: ⌘Z brings the duplicates back where they were",
            space.todayEntries == before, "\(space.todayEntries.count) of \(before.count)")
    }

    private static func testSortTabsIncognito() async {
        IncognitoWindow.open()
        var window: NSWindow?
        await settle {
            window = NSApp.windows.first { BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return window != nil
        }
        guard let window, let manager = BrowserWindows.shared.manager(for: window) else {
            return record("sort tabs: an incognito window to check", false)
        }
        for url in ["https://a.example/1", "https://a.example/2", "https://a.example/2"] {
            _ = manager.newTab(url: URL(string: url), select: true, opensBar: false)
        }
        manager.tidyTabs()
        let bar = CommandBarEngine(manager: manager)
        record(
            "sort tabs: incognito has no Tidy or Close Duplicates",
            !manager.isTidying && bar.action("sort-tabs") == nil && bar.action("close-duplicates") == nil)
        window.close()
    }

    /// a scratch space of `scenario`'s pages as sleeping tabs, and an index holding their opening words
    private static func stage(_ scenario: SortScenario, _ manager: TabManager) async -> (space: Space, index: FullTextIndex, file: URL) {
        let file = FileManager.default.temporaryDirectory.appending(path: "sorttabs-\(UUID().uuidString).sqlite")
        let index = FullTextIndex(fileURL: file)
        for page in scenario.pages { await index.record(url: page.url, title: page.title, body: page.words) }
        return (sortScratch(manager, scenario.pages.map { ($0.url.absoluteString, $0.title) }), index, file)
    }

    private static func unstage(_ staged: (space: Space, index: FullTextIndex, file: URL), _ manager: TabManager, home: Space) async {
        dropScratch(staged.space, from: manager, home: home)
        await staged.index.close()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: staged.file.path + suffix) }
    }

    /// `sorttabsmodel`: each scenario sorted with the real on-device model naming, with when the plan and the names landed
    static func probeSortTabsModel(manager: TabManager) async {
        guard (Addons.intelligence?.isReady ?? false) else { return emit("note sort tabs model: the on-device model is unavailable (\(Addons.intelligence?.readinessNote ?? "no add-on"))") }
        UserDefaults.standard.set(true, forKey: IntelligenceKeys.sortTabs)
        let home = manager.currentSpace
        let mixed = SortScenario(name: "mixed", pages: SortScenarios.all.flatMap(\.pages), banned: SortScenarios.all.flatMap(\.banned))
        await Addons.intelligence?.prewarmSorting()
        try? await Task.sleep(for: .seconds(2))
        for scenario in SortScenarios.all + [mixed] {
            let staged = await stage(scenario, manager)
            let tabs = SortTabs.loose(in: staged.space)
            let draft = SortTabsPlan(space: staged.space)
            let clock = ContinuousClock.now
            let planned = Task { @MainActor in
                while draft.isSorting { try? await Task.sleep(for: .milliseconds(2)) }
                return (ContinuousClock.now - clock, draft.folders.map(\.name))
            }
            await draft.sort(index: staged.index)
            let named = ContinuousClock.now - clock
            let plan = await planned.value
            let got = draft.folders.map { folder in
                Set(folder.tabs.map { tab in scenario.pages[tabs.firstIndex { $0 === tab } ?? 0].group ?? "-" }).sorted().joined(separator: "+") + "×\(folder.tabs.count)"
            }.sorted()
            let wanted = Dictionary(grouping: scenario.pages.compactMap(\.group), by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted()
            let names = draft.folders.map(\.name)
            let clean = !names.contains { name in scenario.banned.contains { name.lowercased().contains($0) } }
            emit("note sort tabs model \(scenario.name): \(tabs.count) tabs, plan \(plan.0) \(plan.1), names \(named) \(names) \(got)")
            if scenario.name == "trips" {
                let france = draft.folders.first { $0.name.contains("France") }, italy = draft.folders.first { $0.name.contains("Ital") }
                record(
                    "sort tabs model: a France trip and an Italy trip, each whole", france?.tabs.count == 5 && italy?.tabs.count == 5 && got == wanted && clean,
                    "\(names) \(got)")
            } else if scenario.name != "mixed" {
                record("sort tabs model: \(scenario.name) is one folder named for its purpose", got == wanted && clean, "\(names) \(got)")
            }
            record("sort tabs model: \(scenario.name) shows its plan within half a second", plan.0 < .milliseconds(500), "\(plan.0)")
            await unstage(staged, manager, home: home)
        }
    }

    /// the lab window as PNG data, composited by the window server
    private static func snap(_ window: NSWindow) -> CGImage? {
        typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let create = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray").map({ unsafeBitCast($0, to: CreateFromArray.self) })
        else { return nil }
        var ids = [UnsafeRawPointer(bitPattern: window.windowNumber)]
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
        let bounds = CGRect(x: window.frame.minX, y: top, width: window.frame.width, height: window.frame.height)
        return CFArrayCreate(nil, &ids, ids.count, nil).flatMap { create(bounds, $0, 1 << 3)?.takeRetainedValue() }
    }

    /// `sorttabsshots`: the sidebar before and after a sort, light and dark
    static func stageSortTabsShots(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("sort tabs shots: a window", false) }
        let namer = SortTabs.namer, home = manager.currentSpace, look = NSApp.appearance
        let staged = await stage(SortScenarios.trips, manager)
        let space = staged.space
        SortTabs.namer = { _, _ in nil }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "sorttabsshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var missing: [String] = []
        func shoot(_ name: String) async {
            try? await Task.sleep(for: .seconds(1.5))
            let png = snap(window).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil { missing.append(name) }
        }
        await yieldScreen(emit)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let looks = [
            (NSAppearance.Name.aqua, "light", SpaceAppearance.solid(RGBA(0.93, 0.94, 0.96))),
            (.darkAqua, "dark", SpacePreset.all[0].appearance),
        ]
        for (appearance, name, theme) in looks {
            NSApp.appearance = NSAppearance(named: appearance)
            space.appearance = theme
            await shoot("sidebar-before-\(name)")
            let draft = SortTabsPlan(space: space)
            await draft.sort(index: staged.index)
            manager.sortTabs(draft)
            await shoot("sidebar-after-\(name)")
            manager.undo.undo()
        }
        record("sort tabs shots: the sidebar before and after, light and dark", missing.isEmpty, missing.joined(separator: ", "))
        SortTabs.namer = namer
        NSApp.appearance = look
        await unstage(staged, manager, home: home)
    }

    /// `sorttabsdemo`: a film of a messy Today sorted with the real model, from the window's own pixels
    static func recordSortTabsDemo(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let screen = window.screen else {
            return record("sort tabs demo: a window", false)
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: IntelligenceKeys.sortTabs)
        defaults.set(true, forKey: FullTextIndex.enabledKey)
        let home = manager.currentSpace, look = NSApp.appearance, frame = window.frame
        let pages = SortScenarios.trips.pages + SortScenarios.shopping.pages.filter { $0.group != nil }
        for page in pages { await manager.currentProfile.pageIndex.record(url: page.url, title: page.title, body: page.words) }
        let space = sortScratch(manager, pages.map { ($0.url.absoluteString, $0.title) })
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory()).appending(path: "tidytabs")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let file = out.appending(path: "sort-tabs.mp4")
        try? FileManager.default.removeItem(at: file)
        await yieldScreen(emit)
        window.setFrame(screen.visibleFrame, display: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await Addons.intelligence?.prewarmSorting()
        manager.undo.removeAllActions()
        try? await Task.sleep(for: .seconds(2))
        guard let first = snap(window), let writer = try? AVAssetWriter(outputURL: file, fileType: .mp4) else {
            return record("sort tabs demo: the window can be filmed", false)
        }
        let width = first.width & ~1, height = first.height & ~1, scale = CGFloat(first.width) / window.frame.width
        let input = AVAssetWriterInput(
            mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = true
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let clock = ContinuousClock.now
        let arrow = NSCursor.arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        // the pointer drawn into each frame, in window points from the bottom left
        var pointer: CGPoint?
        let filming = Task { @MainActor in
            while !Task.isCancelled {
                if input.isReadyForMoreMediaData, let image = snap(window), let buffer = pixels(image, width: width, height: height, arrow: pointer.flatMap { spot in arrow.map { ($0, CGPoint(x: spot.x * scale, y: spot.y * scale), scale) } }) {
                    let at = ContinuousClock.now - clock
                    frames.append(buffer, withPresentationTime: CMTime(seconds: Double(at.components.seconds) + Double(at.components.attoseconds) / 1e18, preferredTimescale: 600))
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        try? await Task.sleep(for: .seconds(3))
        let target = CGPoint(x: 232, y: window.frame.height - 152), start = CGPoint(x: 620, y: window.frame.height - 420)
        for step in 0...30 {
            let t = CGFloat(step) / 30, eased = t * t * (3 - 2 * t)
            pointer = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
            try? await Task.sleep(for: .milliseconds(30))
        }
        try? await Task.sleep(for: .milliseconds(400))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: target, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }
        let began = ContinuousClock.now
        await settle(.seconds(8)) { !space.folders.isEmpty }
        let names = space.folders.map(\.name)
        record("sort tabs demo: a click on the New Tab row's button files the tabs at once", !names.isEmpty, "\(names)")
        guard !names.isEmpty else {
            filming.cancel()
            return
        }
        emit("note sort tabs demo: filed \(ContinuousClock.now - began) after the click: \(names)")
        pointer = nil
        try? await Task.sleep(for: .seconds(3.5))
        withAnimation(Motion.pop) { manager.undo.undo() }
        try? await Task.sleep(for: .seconds(2))
        withAnimation(Motion.pop) { manager.undo.redo() }
        try? await Task.sleep(for: .seconds(3.5))
        filming.cancel()
        _ = await filming.value
        input.markAsFinished()
        await writer.finishWriting()
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        record("sort tabs demo: the film is written", writer.status == .completed && size > 50_000, "\(file.path) \(size) bytes")
        record(
            "sort tabs demo: it stayed in its space with no page loaded",
            manager.currentSpace === space && !space.tabs.contains { $0.madeWebView?.url?.host() != nil } && space.folders.count == names.count,
            "\(manager.currentSpace.name) · \(space.folders.count) folders")
        NSApp.appearance = look
        window.setFrame(frame, display: true)
        dropScratch(space, from: manager, home: home)
    }

    private static func pixels(_ image: CGImage, width: Int, height: Int, arrow: (image: CGImage, at: CGPoint, scale: CGFloat)?) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let arrow {
            // the arrow's tip sits a few points inside its image's top left
            let side = 28 * arrow.scale
            context?.draw(arrow.image, in: CGRect(x: arrow.at.x - 5 * arrow.scale, y: arrow.at.y - side + 4 * arrow.scale, width: side, height: side))
        }
        return buffer
    }
}
#endif
