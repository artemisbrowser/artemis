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
    private static func paneTabs(_ count: Int, _ name: String, in manager: TabManager) -> [BrowserTab] {
        (0..<count).map { manager.newTab(url: URL(string: "https://\(name).selftest.example/\($0)")!, select: false) }
    }

    /// closing the focused pane of a two-pane split shows the pane that stays
    static func testSplitClose(manager: TabManager) async {
        let tabs = paneTabs(2, "splitclose", in: manager)
        defer { tabs.forEach { manager.close($0) } }
        guard manager.createSplit(tabs, anchor: tabs[0]) != nil else {
            return record("split close: the split is made", false)
        }
        manager.removeFromSplit(tabs[0])
        record(
            "split close: closing the focused pane of a pair shows the other pane",
            manager.selectedTabID == tabs[1].id && manager.currentSpace.splitGroup(containing: tabs[1].id) == nil,
            "shows pane \(tabs.firstIndex { $0.id == manager.selectedTabID } ?? -1)")

        let four = paneTabs(4, "splitreopen", in: manager)
        let ids = Set(four.map(\.id))
        defer { for tab in manager.allTabs where ids.contains(tab.id) { manager.close(tab) } }
        guard let trio = manager.createSplit(Array(four.prefix(3))) else {
            return record("split close: the second split is made", false)
        }
        manager.close(four[2])
        manager.addToSplit(trio, tab: four[3])
        manager.reopenLastClosedTab()
        let live = manager.currentSpace.splitGroup(containing: four[0].id)
        let named = (live?.tabIDs ?? []).map { id in String(four.firstIndex { $0.id == id } ?? -1) }.joined()
        record(
            "split close: ⇧⌘T puts the closed pane back and keeps one added since",
            live?.contains(four[3].id) == true && live?.contains(four[2].id) == true, "panes \(named)")
    }

    /// every way out of a split leaves the page that stays on screen, across the card
    static func testUnsplit(manager: TabManager) async {
        let paint = "document.body.style.background = ['#e01010', '#10b010', '#1010e0'][location.pathname.slice(1)]"
        guard let window = mainWindow(),
            let served = serveLoopback("<body>pane<script>\(paint)</script>")
        else { return record("unsplit: the window is up and the pages are served", false) }
        let home = manager.currentSpace, wasBar = manager.isCommandBarVisible
        let space = manager.createSpace(
            name: "Unsplit", icon: "rectangle", appearance: home.appearance, profileID: home.profileID)
        let empty = space.tabs
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.selectSpace(home)
            manager.deleteSpace(space)
            manager.isCommandBarVisible = wasBar
        }
        manager.isCommandBarVisible = false
        NSApp.activate()
        becomeKey(window)

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the colour the window shows at five points across the card: the index of the page it belongs to, or "-"
        func seen(_ manager: TabManager = manager, _ window: NSWindow = window) -> String {
            guard let card = manager.pageStack, card.window === window,
                let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            else { return "no picture" }
            let bitmap = NSBitmapImageRep(cgImage: image), rect = card.convert(card.bounds, to: nil)
            let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
            return [0.1, 0.3, 0.5, 0.7, 0.9].map { share in
                let x = rect.minX + rect.width * share, y = window.frame.height - rect.midY
                guard let colour = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return "-" }
                let parts = [colour.redComponent, colour.greenComponent, colour.blueComponent]
                let top = parts.firstIndex(of: parts.max() ?? 0) ?? 0
                return parts.enumerated().allSatisfy { $0.offset == top || $0.element < parts[top] - 0.3 } ? "\(top)" : "-"
            }.joined()
        }
        func whole(_ page: Int) -> String { String(repeating: "\(page)", count: 5) }
        func inFront() -> Bool { NSApp.isActive && window.isKeyWindow && window.occlusionState.contains(.visible) }
        func menuBar(_ title: String) -> (NSMenu, Int)? {
            func find(_ menu: NSMenu?) -> (NSMenu, Int)? {
                guard let menu else { return nil }
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
                for (index, item) in menu.items.enumerated() {
                    if item.title == title { return (menu, index) }
                    if let found = find(item.submenu) { return found }
                }
                return nil
            }
            return find(NSApp.mainMenu)
        }

        func open(_ pages: [Int]) async -> [BrowserTab] {
            var tabs: [BrowserTab] = []
            for page in pages {
                let tab = manager.newTab(url: nil, select: true, opensBar: false)
                if let url = URL(string: "http://127.0.0.1:\(served.port)/\(page)") {
                    tab.load(url)
                    await settle { tab.url == url && !tab.isLoading }
                }
                tabs.append(tab)
            }
            return tabs
        }
        /// `act` leaves the window showing `pages` within 3 s, and still a second later
        func shows(_ what: String, _ pages: String, in other: (TabManager, NSWindow)? = nil, _ act: () -> Void) async {
            let (manager, window) = other ?? (manager, window), before = seen(manager, window), start = CACurrentMediaTime()
            act()
            await settle(.seconds(3)) { seen(manager, window) == pages }
            let back = Int((CACurrentMediaTime() - start) * 1000)
            try? await Task.sleep(for: .seconds(1))
            let last = seen(manager, window)
            record(
                "unsplit: \(what)", last == pages,
                "\(before), then \(last) for \(pages), there after \(back) ms, key \(window.isKeyWindow), in front \(inFront())")
        }

        typealias Way = (name: String, panes: Int, focused: Int, stays: Int, undoneAfter: Int?, act: (SplitGroup, [BrowserTab]) -> Void)
        let row = { (title: String) in
            { (group: SplitGroup, _: [BrowserTab]) in
                let menu = NSMenu(entries: Sidebar.splitRowMenuEntries(group, in: manager))
                menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
            }
        }
        let ways: [Way] = [
            ("the menu bar's Unsplit, first pane", 2, 0, 0, 0, { _, _ in menuBar("Unsplit").map { $0.0.performActionForItem(at: $0.1) } }),
            ("the menu bar's Unsplit, second pane", 2, 1, 1, nil, { _, _ in menuBar("Unsplit").map { $0.0.performActionForItem(at: $0.1) } }),
            ("the split row's Unsplit", 2, 0, 0, nil, row("Unsplit")),
            ("Unsplit with three panes", 3, 1, 1, 0, row("Unsplit")),
            ("the focused pane's ×", 2, 0, 1, nil, { _, tabs in manager.requestClose(tabs[0]) }),
            ("the other pane's ×", 2, 0, 0, nil, { _, tabs in manager.requestClose(tabs[1]) }),
            ("Remove from Split", 2, 0, 1, nil, { _, tabs in manager.removeFromSplit(tabs[0]) }),
            ("the other pane dragged out in the sidebar", 2, 0, 0, 150, { _, tabs in
                withAnimation(Motion.pop) { manager.moveTab(tabs[1], to: .section(.today), at: 0) }
            }),
        ]
        for way in ways {
            let tabs = await open(Array(0..<way.panes))
            defer { tabs.forEach { manager.close($0) } }
            let stays = tabs[way.stays], page = stays.webView
            manager.selectedTabID = tabs[way.focused].id
            guard let group = manager.createSplit(tabs, anchor: tabs[way.focused]) else {
                record("unsplit: \(way.name): the split is made", false)
                continue
            }
            await settle { tabs.allSatisfy { $0.webView.window === window } }
            try? await Task.sleep(for: .seconds(1))
            let split = seen(), start = CACurrentMediaTime()
            way.act(group, tabs)
            await settle(.seconds(3)) { seen() == whole(way.stays) }
            let back = Int((CACurrentMediaTime() - start) * 1000)
            try? await Task.sleep(for: .seconds(1))
            let last = seen()
            record(
                "unsplit: \(way.name): the page that stays fills the card",
                manager.selectedTabID == stays.id && split != whole(way.stays) && last == whole(way.stays),
                "split \(split), then \(last), whole after \(back) ms, page in \(page.superview.map { "\(type(of: $0))" } ?? "nothing"), \(Int(page.bounds.width)) of \(Int(manager.pageStack?.bounds.width ?? 0)) pt, in front \(inFront())")
            guard let undoneAfter = way.undoneAfter else { continue }
            if undoneAfter > 0 {
                manager.undo.undo()
                await settle(.seconds(3)) { seen() == split }
                way.act(manager.displayedSplitGroup ?? group, tabs)
                try? await Task.sleep(for: .milliseconds(undoneAfter))
            }
            manager.undo.undo()
            await settle(.seconds(3)) { seen() == split }
            try? await Task.sleep(for: .seconds(1))
            record(
                "unsplit: \(way.name): undo \(undoneAfter > 0 ? "\(undoneAfter) ms in" : "once settled") puts every page back in its pane",
                seen() == split && tabs.allSatisfy { $0.webView.window === window }, "\(split), then \(seen())")
        }
        for tab in empty { manager.close(tab) }

        let tabs = await open([0, 1, 2, 2])
        manager.createSplit(Array(tabs[0...1]), anchor: tabs[0])
        await settle { seen() == "00-11" }
        await shows("a pane split again with another tab keeps its page in the new split", "00-22") {
            manager.createSplit([tabs[0], tabs[2]], anchor: tabs[0])
        }
        await shows("the pane it left shows whole", "11111") { manager.selectedTabID = tabs[1].id }
        manager.selectedTabID = tabs[0].id
        await settle { seen() == "00-22" }
        if let onward = manager.createSplit([tabs[3], tabs[1]], anchor: tabs[3]) {
            await settle { seen() == "22-11" }
            manager.selectedTabID = tabs[0].id
            await settle { seen() == "00-22" }
            await shows("a pane added to another split keeps its page there", "22100") { manager.addToSplit(onward, tab: tabs[0]) }
            await shows("the pane it left there shows whole", "22222") { manager.selectedTabID = tabs[2].id }
        } else {
            record("unsplit: a second split is made", false)
        }
        for tab in tabs { manager.close(tab) }

        let first = await open([0, 1])
        manager.createSplit(first, anchor: first[0])
        var made: [Space] = []
        for (name, pages) in [("Unsplit single", [2]), ("Unsplit split", [2, 0])] {
            let space = manager.createSpace(name: name, icon: "rectangle", appearance: home.appearance, profileID: home.profileID)
            made.append(space)
            let empty = space.tabs, tabs = await open(pages)
            if tabs.count > 1 { manager.createSplit(tabs, anchor: tabs[0]) }
            for tab in empty { manager.close(tab) }
        }
        await settle { seen() == "22-00" }
        for (what, target, pages) in [
            ("a split", space, "00-11"), ("a single page", made[0], "22222"), ("the split again", space, "00-11"),
            ("another split", made[1], "22-00"), ("a single page from it", made[0], "22222"),
        ] {
            await shows("a switch to a space with \(what) shows it", pages) { manager.selectSpace(target) }
        }
        manager.selectSpace(space)
        for made in made { manager.deleteSpace(made) }

        guard let second = await Scripting.openWindow(incognito: false, on: space.id),
            let beside = BrowserWindows.shared.window(of: second)
        else { return record("unsplit: a second window opens", false) }
        second.selectedTabID = first[0].id
        await shows("a split shown in a second window has its pages there", "00-11", in: (second, beside)) { becomeKey(beside) }
        await shows("and back in the first once that is key", "00-11") { becomeKey(window) }
        await shows("Unsplit with the split in two windows fills the first's card", "00000") {
            manager.displayedSplitGroup.map(manager.dissolveSplit)
        }
        await shows("and the second's once that is key", "00000", in: (second, beside)) { becomeKey(beside) }
        beside.close()
        await shows("and the first's again once the second closes", "00000") { becomeKey(window) }
    }

    /// a selection of more tabs than a split holds still tiles the focused one
    static func testSplitCap(manager: TabManager) async {
        let tabs = paneTabs(SplitGroup.maxPanes + 1, "splitcap", in: manager)
        defer { tabs.forEach { manager.close($0) } }
        let focused = tabs[SplitGroup.maxPanes]
        manager.selectedTabID = focused.id
        manager.selection = Set(tabs.map(\.id))
        manager.createSplitFromSelection()
        record(
            "split cap: tiling more tabs than a split holds keeps the focused one in it",
            manager.currentSpace.splitGroup(containing: focused.id) != nil && manager.selectedTabID == focused.id,
            "focused in split \(manager.currentSpace.splitGroup(containing: focused.id) != nil)")
    }

    /// ⌘1–9 on a split's row
    static func testSplitRowKey(manager: TabManager) async {
        let previous = manager.selectedTabID
        let trio = paneTabs(3, "splitrowkey", in: manager)
        let other = manager.newTab(url: nil, select: false)
        defer {
            for tab in trio + [other] { manager.close(tab) }
            manager.selectedTabID = previous
        }
        guard let group = manager.createSplit(trio) else { return record("split row key: the split is made", false) }
        manager.selectedTabID = trio[2].id
        manager.selectedTabID = other.id
        let rows = manager.essentials.count + (manager.currentSpace.visibleRows.filter {
            if case .folder = $0.kind { false } else { true }
        }.firstIndex { $0.id == "group-\(group.id)" } ?? -100)
        manager.selectSidebarItem(at: rows)
        let back = trio.firstIndex { $0.id == manager.selectedTabID } ?? -1
        manager.selectSidebarItem(at: rows)
        let again = trio.firstIndex { $0.id == manager.selectedTabID } ?? -1
        record(
            "split row key: ⌘1–9 brings a split back on its last-used pane, and leaves it there when shown",
            back == 2 && again == 2, "back on pane \(back), again on pane \(again)")
    }

    /// the split shortcut on a tab in no split pairs it without breaking up another split
    static func testSplitPartner(manager: TabManager) async {
        let home = manager.currentSpace
        let scratch = manager.createSpace(
            name: "Split Partner", icon: "rectangle.split.2x1", appearance: home.appearance, profileID: home.profileID)
        scratch.tabs.removeAll()
        defer {
            manager.isCommandBarVisible = false
            manager.selectSpace(home)
            manager.deleteSpace(scratch)
        }
        let tabs = paneTabs(4, "splitpartner", in: manager)
        guard let group = manager.createSplit([tabs[0], tabs[1]], anchor: tabs[0]) else {
            return record("split partner: the split is made", false)
        }
        manager.clearSelection()
        manager.selectedTabID = tabs[3].id
        manager.toggleSplit()
        let paired = scratch.splitGroup(containing: tabs[3].id)
        record(
            "split partner: the split shortcut on a lone tab leaves another split whole",
            scratch.splitGroups.contains { $0.id == group.id && $0.tabIDs == [tabs[0].id, tabs[1].id] }
                && paired?.tabIDs.contains(tabs[2].id) == true,
            "\(scratch.splitGroups.count) splits, paired with \(paired?.tabIDs.count ?? 0) panes")
    }

    /// the split shortcut with a favourite on screen leaves the split under it alone
    static func testSplitFavourite(manager: TabManager) async {
        let tabs = paneTabs(3, "splitfavourite", in: manager)
        let pick = tabs[2]
        defer {
            manager.removeEssential(pick)
            tabs.forEach { manager.close($0) }
        }
        guard let group = manager.createSplit([tabs[0], tabs[1]], anchor: tabs[0]) else {
            return record("split favourite: the split is made", false)
        }
        manager.toggleEssential(pick)
        manager.focus(pick)
        manager.clearSelection()
        manager.toggleSplit()
        record(
            "split favourite: the split shortcut with a favourite on screen leaves the split under it whole",
            manager.activeEssentialID == pick.id && manager.currentSpace.splitGroups.contains { $0.id == group.id && $0.leafCount == 2 },
            "favourite shown \(manager.activeEssentialID == pick.id), split \(manager.currentSpace.splitGroups.contains { $0.id == group.id })")
    }
}
#endif
