// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// visited pages and archived tabs as one Archive list, the shortcuts that open it, typing that lands in its
    /// search, and every closed tab filed with how it was closed
    static func testLibraryArchive(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("library archive: the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labels(in e: NSObject, depth: Int = 0) -> [(String, NSObject)] {
            guard depth < 60 else { return [] }
            let children = (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap {
                ($0 as? NSObject).map { labels(in: $0, depth: depth + 1) } ?? []
            }
            return ((ax(e, "accessibilityLabel") as? String).map { [($0, e)] } ?? []) + children
        }
        func row(_ text: String) -> NSObject? { labels(in: content).first { $0.0.contains(text) }?.1 }
        func top(_ e: NSObject?) -> CGFloat? { e.flatMap { (ax($0, "accessibilityFrame") as? NSValue)?.rectValue.maxY } }
        func field() -> NSTextField? {
            func walk(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable,
                    (field.placeholderString ?? field.placeholderAttributedString?.string ?? "").hasPrefix("Search ")
                {
                    return field
                }
                return view.subviews.lazy.compactMap(walk).first
            }
            return walk(content)
        }
        /// the search is on screen and has stopped sliding: where a person starts typing
        func landed() async -> Bool {
            var last: NSRect?, held = 0
            await settle(.seconds(6)) {
                let now = field().map { $0.convert($0.bounds, to: nil) }
                held = now != nil && now == last ? held + 1 : 0
                last = now
                return held == 5
            }
            return held == 5
        }
        /// `text` typed into the window a key at a time, and where it went
        func typed(_ text: String) async -> String {
            for character in text {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: String(character),
                        charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0
                    ).map(window.sendEvent)
                }
            }
            let editor = { window.firstResponder as? NSTextView }
            await settle(.seconds(1)) { editor()?.string == text }
            guard let editor = editor() else { return "typed into \(window.firstResponder.map { "\(type(of: $0))" } ?? "nothing")" }
            return editor.delegate === field() ? editor.string : "typed into another field: \(editor.string)"
        }
        func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
        func choose(_ title: String) {
            NSApp.mainMenu.map(AppDelegate.refresh)
            let item = walk(NSApp.mainMenu).first { $0.title == title && $0.submenu == nil && $0.action != nil }
            if let item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }

        let defaults = UserDefaults.standard
        let kindKey = "libraryArchiveKind"
        let saved = (defaults.object(forKey: "libraryLastMode"), defaults.object(forKey: kindKey))
        let wasCollapsed = manager.isSidebarCollapsed, home = manager.currentSpace, shown = manager.selectedTabID
        let profile = manager.currentProfile
        let visited = URL(string: "https://visited.libraryarchive.selftest.example/")!
        manager.history.record(url: visited, title: "selftest-archive-visited")
        let filedID = UUID()
        profile.archive.add(
            id: filedID, url: URL(string: "https://filed.libraryarchive.selftest.example/")!, title: "selftest-archive-filed",
            spaceName: home.name, space: home.id, name: nil)
        var made: [UUID] = [filedID]
        defer {
            manager.isLibraryOpen = false
            defaults.set(saved.0, forKey: "libraryLastMode")
            defaults.set(saved.1, forKey: kindKey)
            manager.isSidebarCollapsed = wasCollapsed
            manager.history.forget { $0.url.host()?.hasSuffix("libraryarchive.selftest.example") == true }
            for profile in manager.profiles { profile.archive.forget { made.contains($0.id) } }
        }
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = false
        await settle { field() == nil }

        choose("History")
        let first = await landed() ? await typed("selftest-archive") : "no search field"
        await settle(.seconds(3)) { row("selftest-archive-visited") != nil }
        let rail = labels(in: content).map(\.0)
        record(
            "library archive: ⌘Y opens the Archive on its visited pages, and the rail has no History",
            manager.isLibraryOpen && rail.contains("Archive") && !rail.contains("History")
                && row("selftest-archive-visited") != nil && row("selftest-archive-filed") == nil,
            "rail \(rail.filter { ["Archive", "History", "Downloads"].contains($0) })")
        record(
            "library archive: typing as soon as ⌘Y opened the Library lands in its search, no click",
            first == "selftest-archive", first)

        choose("Archive")
        await settle(.seconds(3)) { row("selftest-archive-filed") != nil && row("selftest-archive-visited") == nil }
        record(
            "library archive: ⇧⌘Y opens the Archive on archived tabs",
            row("selftest-archive-filed") != nil && row("selftest-archive-visited") == nil)

        defaults.set("All", forKey: kindKey)
        await settle(.seconds(3)) { row("selftest-archive-filed") != nil && row("selftest-archive-visited") != nil }
        let (filedTop, visitedTop) = (top(row("selftest-archive-filed")), top(row("selftest-archive-visited")))
        record(
            "library archive: All lists archived tabs and visited pages as one list, newest first",
            filedTop != nil && visitedTop != nil && filedTop! > visitedTop!,
            "archived row's top \(filedTop.map { "\(Int($0))" } ?? "missing"), visited row's \(visitedTop.map { "\(Int($0))" } ?? "missing")")

        let pressed = row("selftest-archive-visited")?.perform(Selector(("accessibilityPerformPress"))) != nil
        await settle { manager.selectedTab.map { [$0.url, $0.pendingURL, $0.lastAttemptedURL].contains(visited) } == true }
        let opened = manager.selectedTab
        record(
            "library archive: a visited page in the Archive opens in a new tab",
            pressed && opened?.id != shown && opened.map { [$0.url, $0.pendingURL, $0.lastAttemptedURL].contains(visited) } == true)
        if let opened, opened.id != shown { manager.close(opened, files: false) }
        manager.selectedTabID = shown

        manager.isLibraryOpen = true
        let railDownloads = { labels(in: content).first { $0.0 == "Downloads" }?.1 }
        await settle { railDownloads() != nil }
        // the caret the opening put in the search leaves first, so only the pick can bring it back
        await settle { window.firstResponder is NSTextView }
        try? await Task.sleep(for: .milliseconds(300))
        window.makeFirstResponder(nil)
        _ = railDownloads()?.perform(Selector(("accessibilityPerformPress")))
        let switched = await landed() ? await typed("file") : "no search field"
        record("library archive: a section picked in the rail takes typing in its search at once", switched == "file", switched)
        manager.isLibraryOpen = false

        // the filter narrows tabs by how they were closed, and tabs and pages by where from
        do {
            let spaceID = UUID(), link = URL(string: "https://filter.libraryarchive.selftest.example/")!
            func entry(_ byHand: Bool?, in space: UUID?, named name: String) -> ArchiveEntry {
                var entry = ArchiveEntry(url: link, title: "", spaceName: name, isManual: byHand)
                entry.space = space
                return entry
            }
            let shut = entry(true, in: spaceID, named: "Here"), aged = entry(false, in: spaceID, named: "Here")
            let scout = entry(true, in: nil, named: "Scout"), old = entry(nil, in: nil, named: "Gone")
            let tabs = [shut, aged, scout, old]
            let pages = [spaceID, UUID()].map { HistoryEntry(url: link, title: "", lastVisited: Date(), visitCount: 1, spaces: [$0]) }
            func kept(_ filter: ArchiveFilter) -> [UUID] { tabs.filter { filter.keeps($0, among: []) }.map(\.id) }
            let byHand = kept(ArchiveFilter(closedByHand: true)), agedOut = kept(ArchiveFilter(closedByHand: false))
            let here = ArchiveFilter(place: spaceID.uuidString)
            let places = ArchiveFilter.places(of: tabs + [scout], spaces: []).map(\.name)
            record(
                "library archive: the filter keeps tabs by how they closed, and tabs and pages by where from",
                byHand == [shut.id, scout.id] && agedOut == [aged.id] && kept(here) == [shut.id, aged.id]
                    && kept(ArchiveFilter(place: "Scout")) == [scout.id]
                    && pages.map(here.keeps) == [true, false] && places == ["Here", "Scout", "Gone"],
                "places \(places)")
        }
        do {
            let home = Space(name: "SelfTest Filed Home", icon: "star", profileID: manager.currentProfile.id)
            let link = URL(string: "https://legacy.libraryarchive.selftest.example/")!
            let before = ArchiveEntry(url: link, title: "", spaceName: home.name, isManual: true)
            var since = ArchiveEntry(url: link, title: "", spaceName: home.name, isManual: true)
            since.space = home.id
            let places = ArchiveFilter.places(of: [before, since], spaces: [home]).map(\.name)
            let here = ArchiveFilter(place: home.id.uuidString)
            let kept = [before, since].filter { here.keeps($0, among: [home]) }.count
            let twin = Space(name: home.name, icon: "star", profileID: manager.currentProfile.id)
            let unsure = ArchiveFilter.place(of: before, among: [home, twin])
            record(
                "library archive: a tab filed before spaces were recorded is listed under its space once, and its filter keeps it",
                places == [home.name] && kept == 2 && unsure == home.name, "places \(places), kept \(kept) of 2, two of its name: \(unsure)")
        }

        // how each tab was closed is filed with it
        func entry(_ id: UUID) -> ArchiveEntry? { manager.profiles.lazy.compactMap { $0.archive.entries.first { $0.id == id } }.first }
        func filed(_ id: UUID) -> Bool?? { entry(id).map(\.isManual) }
        func describe(_ id: UUID) -> String { filed(id).map { $0.map { "\($0)" } ?? "nil" } ?? "unfiled" }
        func page(_ name: String, in space: Space? = nil) -> BrowserTab {
            let tab = manager.newTab(
                url: URL(string: "https://\(name).libraryarchive.selftest.example/")!, select: false, in: space, opensBar: false)
            made.append(tab.id)
            return tab
        }
        let hours = profile.archiveAfterHours
        profile.archiveAfterHours = 1
        let aged = page("aged")
        aged.lastAccessed = .distantPast
        manager.archiveStaleTabs()
        profile.archiveAfterHours = hours
        let pinned = page("pinned")
        manager.togglePin(pinned)
        manager.close(pinned)
        let scratch = manager.createSpace(name: "SelfTest Archive", icon: "star", appearance: SpaceAppearance(), profileID: profile.id)
        manager.isCommandBarVisible = false
        let cleared = page("cleared", in: scratch)
        manager.clearTodayTabs()
        record(
            "library archive: an archived tab is filed as aged out, or as closed by hand",
            filed(aged.id) == .some(false) && filed(pinned.id) == .some(true) && filed(cleared.id) == .some(true),
            "aged \(describe(aged.id)), pinned ✕ \(describe(pinned.id)), Clear Today \(describe(cleared.id))")

        // every close by hand is filed, but never a page-less tab
        let crossed = page("crossed", in: scratch)
        manager.closeRow(crossed)
        await settle(.seconds(4)) { filed(crossed.id) != nil }
        record("library archive: a Today tab's ✕ files it, closed by hand", filed(crossed.id) == .some(true), describe(crossed.id))

        let shut = page("shut", in: scratch)
        manager.selectedTabID = shut.id
        manager.closeSelectedTab()
        await settle(.seconds(4)) { filed(shut.id) != nil }
        record("library archive: ⌘W files the tab, closed by hand", filed(shut.id) == .some(true), describe(shut.id))

        let kept = page("kept", in: scratch), others = [page("other-one", in: scratch), page("other-two", in: scratch)]
        let blank = manager.newTab(url: nil, select: false, in: scratch, opensBar: false)
        made.append(blank.id)
        manager.closeTodayTabs(besides: kept, onlyBelow: false)
        await settle(.seconds(4)) { others.allSatisfy { filed($0.id) != nil } }
        record(
            "library archive: Close Other Tabs files each, closed by hand, and a tab with no page not at all",
            others.allSatisfy { filed($0.id) == .some(true) } && filed(blank.id) == nil,
            others.map { describe($0.id) }.joined(separator: ", ") + "; blank \(describe(blank.id))")

        let back = page("back", in: scratch)
        manager.closeRow(back)
        await settle(.seconds(4)) { filed(back.id) != nil }
        let wasFiled = filed(back.id) != nil
        let reopened = manager.reopenLastClosedTab()
        record(
            "library archive: ⇧⌘T takes a reopened tab back out of the Archive",
            wasFiled && reopened?.id == back.id && filed(back.id) == nil,
            "filed \(wasFiled), reopened \(reopened?.id == back.id), still filed \(filed(back.id) != nil)")
        let selfShut = page("self-shut", in: scratch)
        selfShut.onRequestClose?()
        record(
            "library archive: a page that closes itself files nothing",
            filed(selfShut.id) == nil && !manager.allTabs.contains { $0 === selfShut }, describe(selfShut.id))
        manager.selectSpace(home)
        manager.deleteSpace(scratch)
        manager.selectedTabID = shown

        if let incognito = await Scripting.openWindow(incognito: true) {
            let hidden = incognito.newTab(url: URL(string: "https://incognito.libraryarchive.selftest.example/")!, opensBar: false)
            made.append(hidden.id)
            incognito.close(hidden)
            try? await Task.sleep(for: .milliseconds(300))
            record("library archive: an incognito tab's close files nothing", filed(hidden.id) == nil, describe(hidden.id))
            BrowserWindows.shared.window(of: incognito)?.close()
        } else {
            record("library archive: an incognito window opens", false)
        }

        func scoutTab(in window: NSWindow) async -> BrowserTab? {
            let windows = BrowserWindows.shared
            var found: BrowserTab?
            await settle {
                found = windows.allManagers.first { windows.window(of: $0) === window }?.privateSpace?.tabs.first
                return found != nil
            }
            return found
        }
        let scoutWindow = ScoutWindow.open(URL(string: "https://scout.libraryarchive.selftest.example/")!)
        let scoutPage = await scoutTab(in: scoutWindow)
        if let id = scoutPage?.id { made.append(id) }
        scoutWindow.performClose(nil)
        await settle(.seconds(4)) { scoutPage.map { filed($0.id) != nil } == true }
        let scoutEntry = scoutPage.flatMap { entry($0.id) }
        record(
            "library archive: closing a Scout window files its page under Scout, closed by hand",
            scoutEntry?.isManual == true && scoutEntry?.spaceName == "Scout" && scoutEntry?.space == nil,
            scoutEntry.map { "\($0.spaceName) \(String(describing: $0.space)) \(String(describing: $0.isManual))" } ?? "unfiled")

        let sentURL = URL(string: "https://sent.libraryarchive.selftest.example/")!
        let sentWindow = ScoutWindow.open(sentURL)
        let sent = await scoutTab(in: sentWindow)
        if let id = sent?.id { made.append(id) }
        let scoutLabels = { sentWindow.contentView.map { labels(in: $0) } ?? [] }
        let promote = { scoutLabels().first { $0.0.hasPrefix("Open this page as a tab in ") }?.1 }
        await settle { promote() != nil }
        let button = promote() != nil ? "pressed" : "no button in \(scoutLabels().map(\.0).prefix(12))"
        _ = promote()?.perform(Selector(("accessibilityPerformPress")))
        let arrived = {
            manager.spaces.lazy.flatMap(\.tabs).first {
                $0.id != sent?.id && [$0.url, $0.pendingURL, $0.lastAttemptedURL].contains(sentURL)
            }
        }
        await settle(.seconds(4)) { arrived() != nil && !sentWindow.isVisible }
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "library archive: a Scout page sent to the browser files nothing",
            arrived() != nil && !sentWindow.isVisible && sent.map { filed($0.id) == nil } == true,
            "\(button), in the browser \(arrived() != nil), Scout open \(sentWindow.isVisible), "
                + "filed \(sent.map { describe($0.id) } ?? "none")")
        if let copy = arrived() { manager.close(copy, files: false) }
        if sentWindow.isVisible { sentWindow.close() }

        // the search's keys follow every change to the list
        let heap = (0..<4000).map { i in
            ArchiveEntry(
                url: URL(string: "https://heap.libraryarchive.selftest.example/item/\(i)")!, title: "Heap item \(i * 7919 % 100_000)",
                archivedAt: .distantPast + Double(i), spaceName: home.name)
        }
        _ = profile.archive.merge(heap)
        let clock = ContinuousClock()
        var found = 0
        let took = clock.measure { found = profile.archive.search("item 4").count }
        let warm = clock.measure { found = profile.archive.search("item 49").count }
        let late = page("late-searchable")
        manager.close(late)
        await settle(.seconds(4)) { filed(late.id) != nil }
        let afterAdd = profile.archive.search("late-searchable").map(\.id)
        profile.archive.forget { $0.id == late.id }
        let afterRemove = profile.archive.search("late-searchable").count
        profile.archive.forget { $0.url.host() == "heap.libraryarchive.selftest.example" }
        record(
            "library archive: the search finds a tab filed after an earlier search, and not one since removed",
            afterAdd == [late.id] && afterRemove == 0 && found > 0,
            "after filing \(afterAdd.count), after removing \(afterRemove); 4000 more entries: first search \(took), next \(warm)")
        manager.selectSpace(home)
        manager.selectedTabID = shown
        becomeKey(window)
    }
}
#endif
