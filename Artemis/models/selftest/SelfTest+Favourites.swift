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
    /// a favourite is a record with an id and a home: closing it goes home, a relaunch keeps
    /// both, and older builds' files read and are read both ways
    static func testFavourites(manager: TabManager) async {
        let before = manager.sessionSnapshot()
        defer {
            SessionStore.save(before)
            manager.reloadFromDisk()
        }
        let profileID = manager.currentProfile.id
        let home = URL(string: "https://favourite-home.selftest.example/")!
        let away = URL(string: "https://favourite-away.selftest.example/")!
        let tab = manager.newTab(url: nil, select: false)
        tab.webView.loadHTMLString("<html><title>Home</title><body>h</body></html>", baseURL: home)
        await settle { tab.url == home && !tab.isLoading }
        manager.toggleEssential(tab)
        manager.rename(tab, to: "Named Favourite")
        tab.webView.loadHTMLString("<html><title>Away</title><body>a</body></html>", baseURL: away)
        await settle { tab.url == away && !tab.isLoading }
        record(
            "favourites: a favourite's home is the page it was added on, wherever it goes",
            tab.isEssential && tab.pinnedURL == home && tab.url == away,
            "home \(tab.pinnedURL?.absoluteString ?? "nil"), at \(tab.url?.absoluteString ?? "nil")")
        func makeHome(_ tab: BrowserTab) -> (title: String, perform: () -> Void)? {
            MenuEntryActions.actions(EssentialsGrid.menuEntries(for: tab, in: manager))
                .first { $0.title == "Make This the Favourite's Page" }
        }
        record(
            "favourites: away from its home one reads as off it, and its menu offers to make this its page",
            tab.isOffPinnedURL && makeHome(tab) != nil)

        let encoded = try? JSONEncoder().encode(manager.sessionSnapshot())
        let decoded = encoded.flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }
        let saved = decoded?.profiles.first { $0.id == profileID }?.favourites.first { $0.id == tab.id }
        record(
            "favourites: one keeps its id, home, page and name through an encode and decode",
            saved?.pinnedURL == home.absoluteString && saved?.url == away.absoluteString
                && saved?.name == "Named Favourite" && saved?.isPinned == false,
            "\(String(describing: saved))")

        struct OlderProfile: Codable {
            var id: UUID
            var essentialURLs: [String]
            var essentialNames: [String?]
        }
        struct OlderSession: Codable { var profiles: [OlderProfile] }
        let olderSession = encoded.flatMap { try? JSONDecoder().decode(OlderSession.self, from: $0) }
        let older = olderSession?.profiles.first { $0.id == profileID }
        let slot = older?.essentialURLs.firstIndex(of: home.absoluteString)
        record(
            "favourites: a file this build writes reads on an older build, names beside their homes",
            older.map { $0.essentialURLs.count == $0.essentialNames.count } == true
                && slot.map { older?.essentialNames[$0] == "Named Favourite" } == true,
            "\(older?.essentialURLs ?? [])")
        let rewritten = olderSession.flatMap { try? JSONEncoder().encode($0) }
            .flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }?
            .profiles.first { $0.id == profileID }?.favourites.first { $0.name == "Named Favourite" }
        record(
            "favourites: an older build's rewrite of the file keeps each favourite's home",
            rewritten?.pinnedURL == home.absoluteString,
            rewritten?.pinnedURL ?? "not found")

        manager.close(tab)
        record(
            "favourites: closing one sends it home and leaves it in the grid",
            manager.essentials.contains { $0 === tab } && tab.url == home && tab.pendingURL == home
                && manager.activeEssentialID != tab.id,
            tab.url?.absoluteString ?? "nil")
        record(
            "favourites: back at its home it reads as on it, and its menu offers no page to make its home",
            !tab.isOffPinnedURL && makeHome(tab) == nil)

        manager.saveNow()
        manager.reloadFromDisk()
        let restored = manager.core.profile(profileID)?.essentials.first { $0.id == tab.id }
        record(
            "favourites: a relaunch brings it back under its id, with its home and name",
            restored != nil && restored !== tab && restored?.isEssential == true && restored?.pinnedURL == home
                && restored?.customName == "Named Favourite",
            restored?.pinnedURL?.absoluteString ?? "not restored")

        if let restored { await navigate(restored, to: away) }
        let made = restored.flatMap(makeHome)
        made?.perform()
        let remade = try? JSONEncoder().encode(manager.sessionSnapshot())
        let remadeRecord = remade.flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }?
            .profiles.first { $0.id == profileID }?.favourites.first { $0.id == restored?.id }
        let remadeOlder = remade.flatMap { try? JSONDecoder().decode(OlderSession.self, from: $0) }?
            .profiles.first { $0.id == profileID }
        record(
            "favourites: Make This the Favourite's Page makes the page its home, through an encode and decode",
            made != nil && restored?.pinnedURL == away && restored?.isOffPinnedURL == false
                && remadeRecord?.pinnedURL == away.absoluteString && remadeRecord?.url == away.absoluteString
                && remadeOlder?.essentialURLs.contains(away.absoluteString) == true,
            "\(String(describing: remadeRecord))")

        let legacy = Data(
            """
            {"profiles":[{"id":"\(Profile.defaultID.uuidString)","name":"Default","icon":"person",\
            "essentialURLs":["https://old-a.selftest.example/","https://old-b.selftest.example/"],\
            "essentialNames":[null,"Old B"]}],"spaces":[]}
            """.utf8)
        let olderFile = (try? JSONDecoder().decode(BrowsingSession.self, from: legacy))?.profiles.first?.favourites
        let urls = ["https://old-a.selftest.example/", "https://old-b.selftest.example/"]
        record(
            "favourites: an older build's file loads, each page its own home, names in place, ids distinct",
            olderFile?.map(\.url) == urls && olderFile?.allSatisfy { $0.pinnedURL == $0.url } == true
                && olderFile?.map(\.name) == [nil, "Old B"] && Set(olderFile?.map(\.id) ?? []).count == 2,
            "\(olderFile?.map(\.url) ?? [])")

        // a real tile in an offscreen window, clicked through AppKit: one click never reloads,
        // a plain pair goes home or refreshes there
        let tileHome = FileManager.default.temporaryDirectory.appending(path: "selftest-favourite-tile.html")
        try? Data("<html><title>Tile Home</title><body>h</body></html>".utf8).write(to: tileHome)
        let tileAway = URL(string: "https://favourite-tile-away.selftest.example/")!
        let other = manager.newTab(select: false)
        await navigate(other, to: URL(string: "https://favourite-tile-other.selftest.example/")!)
        let favourite = manager.newTab(select: false)
        favourite.webView.loadFileURL(tileHome, allowingReadAccessTo: tileHome)
        await settle { favourite.url == tileHome && !favourite.isLoading }
        manager.toggleEssential(favourite)
        let metrics = SidebarMetrics.standard
        let size = CGSize(width: 72, height: metrics.essentialTileHeight)
        let pastIcon = size.width / 2 + metrics.essentialFaviconSize / 2 + 8
        let host = NSHostingView(
            rootView: EssentialTile(tab: favourite)
                .frame(width: size.width, height: size.height)
                .environment(manager)
                .environment(SidebarDragState())
                .environment(TooltipState()))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            try? FileManager.default.removeItem(at: tileHome)
        }
        try? await Task.sleep(for: .milliseconds(300))
        let middle = size.height / 2
        // from another tab, so the click is what selects it; load() sets lastAttemptedURL as it starts.
        // posted through NSApp, as a real click is, so the tile sees the click's own modifiers
        // `counts` [1, 2] is a double-click's pair; `from` nil clicks the tile where it is
        func click(
            at point: NSPoint, _ flags: NSEvent.ModifierFlags = [], counts: [Int] = [1], from start: BrowserTab? = other
        ) async -> Bool {
            if let start { manager.selectedTabID = start.id }
            for count in counts {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp ? 0 : 1)
                    else { continue }
                    NSApp.postEvent(event, atStart: false)
                }
            }
            await settle(.seconds(1)) { manager.selectedTabID != other.id }
            try? await Task.sleep(for: .milliseconds(200))
            return manager.activeEssentialID == favourite.id
        }
        func selectsOnly(at points: [NSPoint]) async -> (held: Bool, detail: String) {
            var held = true
            var detail: [String] = []
            for point in points {
                let selected = await click(at: point)
                held = held && selected && favourite.lastAttemptedURL == nil
                detail.append(
                    "\(point.x),\(point.y): selected \(selected), loading \(favourite.lastAttemptedURL?.absoluteString ?? "nothing")")
            }
            return (held, detail.joined(separator: "; "))
        }

        let atHome = await selectsOnly(at: [8, size.width / 2, pastIcon, size.width - 4].map { NSPoint(x: $0, y: middle) })
        record(
            "favourites: at its home, a click anywhere on its tile only selects it",
            atHome.held && favourite.url == tileHome, atHome.detail)
        func mark() async { _ = try? await favourite.webView.evaluateJavaScript("window.kept = true") }
        func pageKept() async -> Bool {
            try? await Task.sleep(for: .milliseconds(500))
            return (try? await favourite.webView.evaluateJavaScript("window.kept === true")) as? Bool == true
        }
        func loadKind() async -> String {
            let js = "performance.getEntriesByType('navigation')[0]?.type ?? 'none'"
            return (try? await favourite.webView.evaluateJavaScript(js)) as? String ?? "nil"
        }
        // the 16pt badge sits 4pt in from the top right; this point is on it
        let onBadge = NSPoint(x: size.width - 4 - 16 + 2, y: size.height - 12)
        favourite.webView.loadHTMLString("<html><title>(120) Away</title><body>a</body></html>", baseURL: tileAway)
        await settle { favourite.url == tileAway && !favourite.isLoading && favourite.unread != nil }
        await mark()
        let anywhere = await selectsOnly(at: [8, size.width / 2, pastIcon, size.width - 4].map { NSPoint(x: $0, y: middle) } + [onBadge])
        let keptAway = await pageKept()
        record(
            "favourites: off its home, a click anywhere on its tile, badge included, selects it at its page with no reload",
            favourite.isOffPinnedURL && favourite.unread != nil && anywhere.held && keptAway && favourite.url == tileAway,
            "\(anywhere.detail); page kept \(keptAway)")

        // drawn away it matches itself drawn at home; with a slash laid over, the same capture differs
        func drawn(_ view: NSView) async -> Data? {
            try? await Task.sleep(for: .milliseconds(400))
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) }
        }
        let awayDrawn = await drawn(host)
        let slashed = NSHostingView(
            rootView: EssentialTile(tab: favourite)
                .overlay { OffHomeSlash().offset(x: metrics.essentialFaviconSize / 2 + 8) }
                .frame(width: size.width, height: size.height)
                .environment(manager)
                .environment(SidebarDragState())
                .environment(TooltipState()))
        slashed.frame = host.frame
        window.contentView = slashed
        let slashedDrawn = await drawn(slashed)
        window.contentView = host
        favourite.pinnedURL = tileAway
        let homeDrawn = await drawn(host)
        favourite.pinnedURL = tileHome
        record(
            "favourites: off its home, its tile draws no slash",
            favourite.isOffPinnedURL && awayDrawn != nil && slashedDrawn != nil && awayDrawn == homeDrawn && slashedDrawn != awayDrawn,
            "away matches home \(awayDrawn == homeDrawn), a slash would show \(slashedDrawn != awayDrawn)")

        manager.selectedTabID = other.id
        manager.returnToPinnedURL(favourite)
        await settle { favourite.url == tileHome && !favourite.isLoading }
        record(
            "favourites: going back takes one off its home to that home and selects it, the home kept",
            favourite.url == tileHome && !favourite.isOffPinnedURL && favourite.pinnedURL == tileHome
                && manager.activeEssentialID == favourite.id && manager.essentials.contains { $0 === favourite },
            favourite.url?.absoluteString ?? "nil")

        func backEntry() -> (title: String, perform: () -> Void)? {
            MenuEntryActions.actions(EssentialsGrid.menuEntries(for: favourite, in: manager))
                .first { $0.title == "Back to Favourite's Page" }
        }
        await navigate(favourite, to: tileAway)
        let entry = backEntry()
        manager.selectedTabID = other.id
        entry?.perform()
        await settle { favourite.url == tileHome && !favourite.isLoading }
        record(
            "favourites: off its home, its menu's Back to Favourite's Page takes it home and selects it; at home the menu has none",
            entry != nil && favourite.url == tileHome && manager.activeEssentialID == favourite.id && backEntry() == nil,
            favourite.url?.absoluteString ?? "nil")

        func backAction() -> CommandAction? {
            let rows = CommandBarEngine(manager: manager).items(
                input: "back to favourite", scope: .actions, textHits: [], suggestions: [])
            for row in rows { if case .action(let action) = row.kind, action.id == "back-home" { return action } }
            return nil
        }
        await navigate(favourite, to: tileAway)
        manager.selectedTabID = favourite.id
        let action = backAction()
        action?.run()
        await settle { favourite.url == tileHome && !favourite.isLoading }
        record(
            "favourites: off its home, the command bar's Back to Favourite's Page takes it home; at home the bar offers none",
            action?.title == "Back to Favourite's Page" && favourite.url == tileHome && backAction() == nil,
            favourite.url?.absoluteString ?? "nil")

        await navigate(favourite, to: tileAway)
        let fromElsewhere = await click(at: NSPoint(x: size.width / 2, y: middle), counts: [1, 2])
        await settle { favourite.url == tileHome && !favourite.isLoading }
        let homeOnce = await loadKind()
        record(
            "favourites: off its home, a double-click from another tab selects it and takes it home once",
            fromElsewhere && favourite.url == tileHome && homeOnce == "navigate",
            "selected \(fromElsewhere), at \(favourite.url?.absoluteString ?? "nil"), load \(homeOnce)")

        await navigate(favourite, to: tileAway)
        let shownAway = await click(at: NSPoint(x: size.width - 4, y: middle), counts: [1, 2], from: favourite)
        await settle { favourite.url == tileHome && !favourite.isLoading }
        record(
            "favourites: off its home, a double-click on the shown tile takes it home",
            shownAway && favourite.url == tileHome, favourite.url?.absoluteString ?? "nil")

        await mark()
        let shownHome = await click(at: NSPoint(x: 8, y: middle), counts: [1, 2], from: favourite)
        await settle { !favourite.isLoading }
        let refreshed = !(await pageKept())
        let refreshKind = await loadKind()
        record(
            "favourites: at its home, a double-click on the shown tile refreshes it",
            shownHome && refreshed && refreshKind == "reload" && favourite.url == tileHome,
            "page gone \(refreshed), load \(refreshKind)")

        await mark()
        let switched = await click(at: NSPoint(x: size.width / 2, y: middle), counts: [1, 2])
        let keptSwitched = await pageKept()
        record(
            "favourites: at its home, a double-click whose first click switched to it only selects it",
            switched && keptSwitched && favourite.url == tileHome, "selected \(switched), page kept \(keptSwitched)")

        manager.close(favourite)
        let asleep = favourite.pendingURL == tileHome
        let woke = await click(at: NSPoint(x: size.width / 2, y: middle), counts: [1, 2])
        await settle { favourite.pendingURL == nil && favourite.url == tileHome && !favourite.isLoading }
        try? await Task.sleep(for: .milliseconds(300))
        let wokeKind = await loadKind()
        record(
            "favourites: asleep at its home, a double-click wakes it once with no refresh on top",
            asleep && woke && favourite.url == tileHome && wokeKind == "navigate",
            "asleep \(asleep), selected \(woke), load \(wokeKind)")

        // the shipped separation settings: the favourite stays, the page opens at the foot of Today
        let separation = [
            PinnedSeparationKeep.storageKey: PinnedSeparationKeep.pinnedStays.rawValue,
            PinnedSeparationDestination.storageKey: PinnedSeparationDestination.todayBottom.rawValue,
        ]
        let savedSeparation = separation.keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        separation.forEach { UserDefaults.standard.set($1, forKey: $0) }
        await navigate(favourite, to: tileAway)
        _ = await click(at: NSPoint(x: size.width - 4, y: middle), .command)
        await settle { favourite.url == tileHome && !favourite.isLoading }
        savedSeparation.forEach { UserDefaults.standard.set($1, forKey: $0) }
        let split = manager.selectedTab
        record(
            "favourites: off its home, a ⌘-click anywhere on its tile opens the page in a tab of its own and takes the favourite home",
            split !== favourite && split?.lastAttemptedURL == tileAway
                && split.map { manager.currentSpace.todayEntries.last == .tab($0.id) } == true
                && favourite.url == tileHome && favourite.pinnedURL == tileHome
                && manager.essentials.contains { $0 === favourite },
            "selected \(split?.lastAttemptedURL?.absoluteString ?? "nil"), at \(favourite.url?.absoluteString ?? "nil")")

        await mark()
        let selected = await click(at: NSPoint(x: size.width / 2, y: middle))
        let kept = await pageKept()
        record(
            "favourites: back at its home, a click on it only selects it again",
            selected && kept && !favourite.isOffPinnedURL, "selected \(selected), page kept \(kept)")
        manager.selectedTabID = other.id
        let tabs = manager.currentSpace.tabs.count
        manager.returnToPinnedURL(favourite)
        manager.separateFromPinned(favourite)
        let keptAtHome = await pageKept()
        record(
            "favourites: at its home, going back only selects one and splitting it off does nothing, its page left loaded",
            keptAtHome && favourite.url == tileHome && favourite.pinnedURL == tileHome
                && manager.activeEssentialID == favourite.id && manager.currentSpace.tabs.count == tabs,
            "page kept \(keptAtHome), tabs \(tabs) -> \(manager.currentSpace.tabs.count)")

        // a person's link to another site from a favourite or pinned tab opens in Peek; the rest navigate
        let linking = """
            <html><body><a id=same href="/next">same</a><a id=cross>cross</a><a id=blank target=_blank>blank</a>
            <script>for (const id of ['cross', 'blank']) document.getElementById(id).href = 'http://localhost:' + location.port + '/elsewhere'</script>
            </body></html>
            """
        if let served = serveLoopback(linking) {
            defer { close(served.socket) }
            let siteHome = URL(string: "http://127.0.0.1:\(served.port)/home")!
            let elsewhere = URL(string: "http://localhost:\(served.port)/elsewhere")!
            let linked = manager.newTab(url: siteHome, select: false)
            await settle { linked.url == siteHome && !linked.isLoading }
            manager.toggleEssential(linked)
            func follow(_ id: String, in tab: BrowserTab = linked) async {
                let js = "document.getElementById('\(id)').click(); 1"
                _ = try? await tab.webView.evaluateJavaScript(js)
                try? await Task.sleep(for: .milliseconds(800))
            }
            // a real press, so its modifiers and the popup's user gesture reach WebKit
            func press(_ id: String, _ flags: NSEvent.ModifierFlags = []) async {
                let cover = "document.getElementById('\(id)').style.cssText = 'position:fixed;inset:0;z-index:9'; 1"
                _ = try? await linked.webView.evaluateJavaScript(cover)
                SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
                manager.selectedTabID = linked.id
                await pressNatively(on: linked.webView, flags)
                try? await Task.sleep(for: .milliseconds(800))
            }
            func goHome(_ tab: BrowserTab = linked) async {
                tab.load(siteHome)
                await settle { tab.url == siteHome && !tab.isLoading }
            }
            await follow("cross")
            record(
                "favourites: a link to another site opens in Peek, the favourite left on its page",
                manager.peekTab?.lastAttemptedURL == elsewhere && linked.url == siteHome,
                "peek \(manager.peekTab?.lastAttemptedURL?.absoluteString ?? "none"), at \(linked.url?.absoluteString ?? "nil")")
            manager.closePeek()

            await follow("same")
            await settle { linked.url?.path() == "/next" && !linked.isLoading }
            record(
                "favourites: a link within its site navigates the favourite",
                linked.url?.path() == "/next" && manager.peekTab == nil, linked.url?.absoluteString ?? "nil")
            await goHome()

            let before = Set(manager.allTabs.map(\.id))
            await press("cross", .command)
            let behind = manager.allTabs.filter { !before.contains($0.id) }
            record(
                "favourites: ⌘ on a link to another site still opens it in a tab behind",
                behind.first?.lastAttemptedURL == elsewhere && manager.peekTab == nil && linked.url == siteHome,
                "new \(behind.map { $0.lastAttemptedURL?.absoluteString ?? "nil" }), peek \(manager.peekTab != nil)")
            await press("blank")
            let popups = manager.allTabs.filter { !before.contains($0.id) }
            record(
                "favourites: a link to another site that asks for a new window gets one, not Peek",
                popups.count == behind.count + 1 && manager.peekTab == nil && linked.url == siteHome,
                "\(popups.count - behind.count) opened, peek \(manager.peekTab != nil)")
            popups.forEach { manager.close($0) }
            manager.closePeek()

            _ = try? await linked.webView.evaluateJavaScript("location.href = document.getElementById('cross').href; 1")
            await settle { linked.url == elsewhere && !linked.isLoading }
            record(
                "favourites: a page moving itself to another site is left to it",
                linked.url == elsewhere && manager.peekTab == nil, linked.url?.absoluteString ?? "nil")
            await goHome()

            let savedPeek = UserDefaults.standard.object(forKey: TabManager.pinnedLinksPeekKey)
            UserDefaults.standard.set(false, forKey: TabManager.pinnedLinksPeekKey)
            await follow("cross")
            await settle { linked.url == elsewhere && !linked.isLoading }
            UserDefaults.standard.set(savedPeek, forKey: TabManager.pinnedLinksPeekKey)
            record(
                "favourites: with Open other sites in Peek off, a link to another site navigates the favourite",
                linked.url == elsewhere && manager.peekTab == nil, linked.url?.absoluteString ?? "nil")
            manager.closePeek()

            let pinned = manager.newTab(url: siteHome, select: false)
            await settle { pinned.url == siteHome && !pinned.isLoading }
            manager.togglePin(pinned)
            await follow("cross", in: pinned)
            record(
                "favourites: a pinned tab's link to another site opens in Peek too",
                pinned.isPinned && manager.peekTab?.lastAttemptedURL == elsewhere && pinned.url == siteHome,
                "peek \(manager.peekTab?.lastAttemptedURL?.absoluteString ?? "none")")
            manager.closePeek()
            manager.selectedTabID = other.id
            manager.removeEssential(linked)
        } else {
            record("favourites: serves a page with links", false)
        }

        // a home page that moves itself on loading still reads as home; a move after a press in it does not
        let rewrites = "<html><body><script>if (location.pathname == '/home') history.replaceState(null, '', '/home/inbox#mail')</script>home</body></html>"
        if let served = serveLoopback(rewrites) {
            defer { close(served.socket) }
            let movingHome = URL(string: "http://127.0.0.1:\(served.port)/home")!
            let moving = manager.newTab(url: movingHome, select: false)
            await settle { moving.url?.path() == "/home/inbox" && !moving.isLoading }
            manager.toggleEssential(moving)
            moving.pinnedURL = movingHome
            let offBefore = moving.isOffPinnedURL
            SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
            manager.returnToPinnedURL(moving)
            await settle(.seconds(5)) { moving.homeLanding != nil && !moving.isLoading }
            let landed = moving.url?.path() == "/home/inbox" && !moving.isOffPinnedURL
            let saved = manager.sessionSnapshot().profiles.flatMap(\.favourites).first { $0.id == moving.id }
            record(
                "favourites: a home page that rewrites its own address on loading reads as home, and keeps that landing saved",
                offBefore && landed && saved?.landing == moving.homeLanding?.absoluteString && saved?.landing != nil,
                "off before \(offBefore), at \(moving.url?.absoluteString ?? "nil"), landing \(saved?.landing ?? "nil")")
            await pressNatively(on: moving.webView)
            _ = try? await moving.webView.evaluateJavaScript("history.pushState(null, '', '/read')")
            await settle { moving.url?.path() == "/read" }
            record(
                "favourites: after a press in the page, its next move reads as off home",
                moving.url?.path() == "/read" && moving.isOffPinnedURL,
                "at \(moving.url?.absoluteString ?? "nil"), landing \(moving.homeLanding?.absoluteString ?? "nil")")
            manager.selectedTabID = other.id
            manager.removeEssential(moving)
        } else {
            record("favourites: serves a home page that rewrites its address", false)
        }

        // each space remembers whether it last showed a favourite or one of its own tabs
        let start = manager.currentSpace
        let elsewhere = manager.createProfile(name: "SelfTest Favourites", icon: "star")
        let sibling = Space(name: "Favourites Sibling", icon: "circle.fill", profileID: start.profileID)
        let foreign = Space(name: "Favourites Foreign", icon: "circle.fill", profileID: elsewhere.id)
        manager.spaces += [sibling, foreign]
        let siblingTab = manager.newTab(url: URL(string: "https://favourite-sibling.selftest.example/"), select: false, in: sibling)
        let foreignTab = manager.newTab(url: URL(string: "https://favourite-foreign.selftest.example/"), select: false, in: foreign)
        func shown() -> String {
            "on \(manager.currentSpace.name), favourite \(manager.activeEssentialID == favourite.id), "
                + "shows \(manager.selectedTab?.url?.host() ?? manager.selectedTab?.pendingURL?.host() ?? "nil")"
        }
        manager.selectedTabID = favourite.id
        manager.selectSpace(sibling, animatePosition: false)
        let onSibling = manager.activeEssentialID == nil && manager.selectedTab === siblingTab
        let siblingDetail = shown()
        manager.selectSpace(start, animatePosition: false)
        record(
            "favourites: another space in the profile lands on its own tab, and coming back shows the favourite again",
            onSibling && manager.selectedTab === favourite, "\(siblingDetail); \(shown())")

        manager.selectSpace(foreign, animatePosition: false)
        let onForeign = manager.activeEssentialID == nil && manager.selectedTab === foreignTab
        let foreignDetail = shown()
        manager.selectSpace(start, animatePosition: false)
        record(
            "favourites: a round trip through another profile's space comes back to the favourite",
            onForeign && manager.selectedTab === favourite, "\(foreignDetail); \(shown())")

        let siblingIndex = manager.spaces.firstIndex { $0 === sibling } ?? 0
        manager.beginContentSwitch(toSpaceAt: siblingIndex)
        let swipedOut = manager.displayedContentTab === siblingTab
        manager.endContentSwitch()
        manager.selectSpace(sibling, animatePosition: false)
        let startIndex = manager.spaces.firstIndex { $0 === start } ?? 0
        manager.beginContentSwitch(toSpaceAt: startIndex)
        let swipedBack = manager.displayedContentTab === favourite
        manager.endContentSwitch()
        record(
            "favourites: a swipe shows the page the incoming space remembers before it settles",
            swipedOut && swipedBack, "out \(swipedOut), back \(swipedBack)")

        manager.selectedTabID = favourite.id
        manager.selectSpace(start, animatePosition: false)
        let snapshot = try? JSONEncoder().encode(manager.sessionSnapshot())
        let spacesSaved = snapshot.flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }?.spaces ?? []
        let startSaved = spacesSaved.first { $0.id == start.id }?.selectedEssentialID
        let foreignSaved = spacesSaved.first { $0.id == foreign.id }
        let oldSpace = Data(#"{"id":"\#(UUID().uuidString)","name":"Old"}"#.utf8)
        let oldSaved = try? JSONDecoder().decode(SpaceData.self, from: oldSpace)
        record(
            "favourites: the session saves the favourite each space showed, and a file without one decodes with none",
            startSaved == favourite.id && foreignSaved != nil && foreignSaved?.selectedEssentialID == nil
                && oldSaved != nil && oldSaved?.selectedEssentialID == nil)

        manager.close(favourite)
        let forgotten = [start, sibling].allSatisfy { manager.essential(in: $0) == nil && $0.selectedEssentialID == nil }
        let afterClose = shown()
        manager.selectSpace(sibling, animatePosition: false)
        record(
            "favourites: closing one clears every space's memory of it",
            forgotten && manager.essentials.contains { $0 === favourite } && manager.selectedTab === siblingTab,
            "\(afterClose); \(shown())")

        manager.selectSpace(start, animatePosition: false)
        manager.deleteSpace(sibling)
        manager.deleteSpace(foreign)
        manager.deleteProfile(elsewhere)
        manager.selectedTabID = favourite.id
        manager.saveNow()
        manager.reloadFromDisk()
        record(
            "favourites: reloading the session lands the space on the favourite it showed",
            manager.selectedSpaceID == start.id && manager.activeEssentialID == favourite.id, shown())
    }
}
#endif
