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
    static func testCommandBarThroughSidebar(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager),
            let host = window.contentView.flatMap({ sidebarHost(in: $0) })
        else { return record("sidebar focus: the window and its sidebar are up", false) }
        // a hovered peek never leaves
        if let screen = window.screen?.visibleFrame, let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: screen.maxX - 60, y: primary.frame.maxY - screen.midY))
        }
        let wasCollapsed = manager.isSidebarCollapsed
        // sidebar mode: under the toolbar, ⌘L opens the centred bar and no pill moves
        let shown = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false
        becomeKey(window)
        try? await Task.sleep(for: .milliseconds(600))

        func sidebarGone() -> Bool { (sidebarLights(window).first?.convert(NSPoint.zero, to: nil).x ?? 0) < -20 }
        // hidden, pinned, hidden: the last hands over to the peek, which times out
        func toggleSidebar() async {
            for collapsed in [true, false, true] {
                manager.isSidebarCollapsed = collapsed
                try? await Task.sleep(for: .milliseconds(400))
            }
            await settle(.seconds(6)) { sidebarGone() }
            try? await Task.sleep(for: .milliseconds(300))
        }

        // a url, so no engine suggestions go out
        let query = "sidebar-focus.selftest.example"
        for (name, open) in [("⌘T", manager.openNewTabBar), ("⌘L", manager.editAddress)] {
            manager.isSidebarCollapsed = false
            window.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(500))
            open()
            await settle { window.firstResponder is NSTextView }
            if let field = window.firstResponder as? NSTextView {
                field.insertText(query, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
            }
            try? await Task.sleep(for: .milliseconds(600))
            let wasKey = window.isKeyWindow
            let typed = window.firstResponder as? NSTextView
            let caret = typed?.selectedRange()
            let text = typed?.string
            await toggleSidebar()
            let field = window.firstResponder as? NSTextView
            if name == "⌘L" {
                await settle { manager.addressBarOrigin == nil }
                record(
                    "sidebar focus: the ⌘L bar grown from the pill closes with the sidebar",
                    text == query && sidebarGone() && !manager.isCommandBarVisible
                        && manager.addressBarOrigin == nil,
                    "typed \(text ?? "-"), sidebar gone \(sidebarGone()), visible \(manager.isCommandBarVisible), "
                        + "origin \(String(describing: manager.addressBarOrigin))")
                continue
            }
            // the hiding sidebar only ever blurred the key window
            if wasKey, window.isKeyWindow {
                record(
                    "sidebar focus: the \(name) bar keeps the keyboard, text and caret",
                    typed?.string == query && sidebarGone() && manager.isCommandBarVisible
                        && field?.string == query && field?.selectedRange() == caret,
                    "typed \(typed?.string ?? "-"), responder \(String(describing: window.firstResponder.map { type(of: $0) })), "
                        + "text \(field?.string ?? "-"), sidebar gone \(sidebarGone())")
            } else {
                note("sidebar focus: skipped \(name) — the window wasn't key")
            }
            manager.isCommandBarVisible = false
            await settle { manager.addressBarOrigin == nil }
        }

        // sidebar mode grows the ⌘L bar out of the pinned sidebar's pill, over the sidebar
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(500))
        manager.editAddress()
        await settle { window.firstResponder is NSTextView }
        try? await Task.sleep(for: .milliseconds(600))
        let bar = window.firstResponder as? NSTextView
        let spot = bar.map { $0.convert($0.visibleRect, to: nil) }.map { NSPoint(x: $0.minX + 4, y: $0.midY) } ?? .zero
        let onBar = bar.map { window.contentView?.hitTest(spot)?.isDescendant(of: $0) == true } ?? false
        let overSidebar = host.superview.flatMap { host.hitTest($0.convert(spot, from: nil)) } != nil
        if window.isKeyWindow, onBar, overSidebar {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let press = NSEvent.mouseEvent(
                    with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0)
                {
                    NSApp.postEvent(press, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(400))
            record(
                "sidebar focus: a press on the ⌘L bar where it covers the sidebar keeps it open and focused",
                manager.isCommandBarVisible && window.firstResponder === bar,
                "responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
        } else {
            note(
                "sidebar focus: skipped the press on the ⌘L bar — key \(window.isKeyWindow), "
                    + "on bar \(onBar), over sidebar \(overSidebar)")
        }
        manager.isCommandBarVisible = false
        await settle { manager.addressBarOrigin == nil }

        // a bar grown from the peeked sidebar's pill stays on the pill as the sidebar pins
        manager.isSidebarCollapsed = true
        try? await Task.sleep(for: .milliseconds(500))
        manager.sidebarPeekRequest += 1
        try? await Task.sleep(for: .milliseconds(700))
        manager.editAddress()
        await settle { window.firstResponder is NSTextView }
        let peekOrigin = manager.addressBarOrigin
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))
        let pinnedPill = manager.urlPillFrame
        record(
            "sidebar focus: a bar grown from the peeked pill stays on it as the sidebar pins",
            peekOrigin.map { !$0.isEmpty } == true && manager.isCommandBarVisible
                && pinnedPill.map { !$0.isEmpty && $0.maxX > 0 } == true && manager.addressBarOrigin == pinnedPill,
            "peeked \(String(describing: peekOrigin)), origin \(String(describing: manager.addressBarOrigin)), "
                + "pill \(String(describing: pinnedPill))")
        manager.isCommandBarVisible = false
        await settle { manager.addressBarOrigin == nil }
        UserDefaults.standard.set(shown, forKey: BrowserToolbar.shownKey)

        // the inline rename fields' stand-in
        let field = NSTextField(frame: CGRect(x: 40, y: 120, width: 120, height: 22))
        host.addSubview(field)
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(500))
        window.makeFirstResponder(field)
        func sidebarHasKeyboard() -> Bool { (window.firstResponder as? NSView)?.isDescendant(of: host) == true }
        let took = sidebarHasKeyboard()
        await toggleSidebar()
        record(
            "sidebar focus: a field in the sidebar gives up the keyboard as it slides away",
            took && !sidebarHasKeyboard(),
            "took \(took), sidebar gone \(sidebarGone()), responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
        field.removeFromSuperview()
        manager.isSidebarCollapsed = wasCollapsed
        await testCommandBarHeldHint(manager: manager, window: window)
    }

    /// ⌘T's own ⌘ lifting unheard must not leave the bar's hint on ⌘↵
    private static func testCommandBarHeldHint(manager: TabManager, window: NSWindow) async {
        // a row reads "kind, …, verb": the verb is what its ↵ hint does
        func rows(in element: NSObject, depth: Int = 0) -> [NSObject] {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            let own = ax("accessibilityValue") is String && ax("accessibilityLabel") != nil ? [element] : []
            guard depth < 60 else { return own }
            return own + (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { rows(in: $0, depth: depth + 1) }
        }
        func verbs() -> [(String, NSObject)] {
            NSApp.windows.compactMap(\.contentView).flatMap { rows(in: $0) }
                .compactMap { row in (row.value(forKey: "accessibilityValue") as? String).map { ($0, row) } }
                .filter { $0.0.hasSuffix(", Open") || $0.0.hasSuffix("Open in Split") }
        }
        func send(_ event: NSEvent?) { event.map(NSApp.sendEvent) }
        becomeKey(window)
        manager.isCommandBarVisible = false
        window.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(400))
        manager.openNewTabBar()
        await settle { window.firstResponder is NSTextView }
        (window.firstResponder as? NSTextView)?.insertText("held-hint.selftest.example", replacementRange: NSRange(location: 0, length: 0))
        try? await Task.sleep(for: .milliseconds(600))
        // ⌘ goes down and its release never arrives
        send(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 55))
        try? await Task.sleep(for: .milliseconds(300))
        let stuck = verbs().first { $0.0.hasSuffix("Open in Split") }
        let row = (stuck?.1.value(forKey: "accessibilityFrame") as? NSRect).map { window.convertPoint(fromScreen: NSPoint(x: $0.midX, y: $0.midY)) }
        for dx in [0.0, -30, -60] {
            send(NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: (row?.x ?? 0) + dx, y: row?.y ?? 0), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0))
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(300))
        let after = verbs().map(\.0)
        record(
            "command bar: a ⌘ whose release went unheard leaves the hint once the pointer moves over it",
            stuck != nil && !after.isEmpty && after.allSatisfy { !$0.hasSuffix("Split") },
            "while stuck \(stuck?.0 ?? "no split row"), after \(after)")
        manager.isCommandBarVisible = false
        await settle { !manager.isCommandBarVisible }
    }

    /// what a click on `window` tells `BrowserWindows`, whether or not AppKit lets
    /// the app take focus
    static func becomeKey(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// A modified link click. WebKit's navigation actions can't be built by hand,
    /// so the route is proven on the modifier sets, then each route on the tab's wiring
    static func testLinkClicks(manager: TabManager) async {
        record(
            "links: ⇧ peeks, ⌘ opens behind, ⇧⌘ in front, ⌥ splits, ⌥⌘ opens Scout",
            LinkClick.route(.shift) == .peek && LinkClick.route(.command) == .backgroundTab
                && LinkClick.route([.shift, .command]) == .foregroundTab
                && LinkClick.route(.option) == .split && LinkClick.route([.option, .command]) == .scout)
        record(
            "links: caps lock and fn change nothing",
            LinkClick.route([.command, .capsLock, .function]) == .backgroundTab
                && LinkClick.route([.option, .capsLock]) == .split)
        record(
            "links: a plain click, ⌃ or a third key is left to the page",
            LinkClick.route([]) == nil && LinkClick.route([.control, .command]) == nil
                && LinkClick.route([.shift, .option, .command]) == nil)
        record(
            "links: a middle click opens behind, with ⇧ in front",
            LinkClick.route([], middle: true) == .backgroundTab
                && LinkClick.route(.shift, middle: true) == .foregroundTab)

        func link(_ name: String) -> URL { URL(string: "https://links.selftest.example/\(name)")! }
        func opened(_ url: URL, in m: TabManager) -> BrowserTab? {
            m.currentSpace.tabs.first { $0.lastAttemptedURL == url }
        }
        func scoutWindows() -> Set<ObjectIdentifier> {
            Set(NSApp.windows.filter { $0.title == "Scout" && $0.isVisible }.map(ObjectIdentifier.init))
        }
        func slate() -> String {
            "peek=\(manager.peekTab != nil) tabs=\(manager.spaces.map(\.tabs.count)) "
                + "splits=\(manager.spaces.map(\.splitGroups.count)) "
                + "windowPages=\(manager.core.windowLocal.allObjects.count) windows=\(BrowserWindows.shared.allManagers.count)"
        }
        let slateBefore = slate()
        let closedBefore = manager.closedTabs
        let previous = manager.selectedTabID
        let space = manager.currentSpace
        let source = manager.newTab(url: link("source"), select: true)
        var made: [BrowserTab] = [source]

        source.onOpenLink?(link("behind"), .backgroundTab)
        let behind = opened(link("behind"), in: manager)
        made += [behind].compactMap { $0 }
        record("links: ⌘ opens a tab behind", behind != nil && manager.selectedTabID == source.id)

        source.onOpenLink?(link("front"), .foregroundTab)
        let front = opened(link("front"), in: manager)
        made += [front].compactMap { $0 }
        record("links: ⇧⌘ opens a tab and shows it", front != nil && manager.selectedTabID == front?.id)
        manager.selectedTabID = source.id

        source.onOpenLink?(link("peek"), .peek)
        record("links: ⇧ opens Peek", manager.peekTab?.lastAttemptedURL == link("peek"))
        manager.closePeek()

        source.onOpenLink?(link("split"), .split)
        let pane = opened(link("split"), in: manager)
        made += [pane].compactMap { $0 }
        let group = space.splitGroup(containing: source.id)
        record(
            "links: ⌥ splits the page with the link",
            pane != nil && group?.leafCount == 2 && group?.contains(pane!.id) == true)
        for n in 3...4 {
            manager.selectedTabID = source.id
            source.onOpenLink?(link("split\(n)"), .split)
            made += [opened(link("split\(n)"), in: manager)].compactMap { $0 }
        }
        record("links: ⌥ in a split adds a pane, up to four", group?.leafCount == 4)
        manager.selectedTabID = source.id
        source.onOpenLink?(link("split5"), .split)
        let overflow = opened(link("split5"), in: manager)
        made += [overflow].compactMap { $0 }
        record(
            "links: ⌥ in a full split opens a tab behind",
            overflow != nil && group?.leafCount == 4 && space.splitGroup(containing: overflow!.id) == nil)

        let defaults = UserDefaults.standard
        let routing = defaults.string(forKey: "externalLinkRouting")
        defaults.set(ExternalLinkRouting.scout.rawValue, forKey: "externalLinkRouting")
        let before = scoutWindows()
        source.onOpenLink?(link("scout"), .scout)
        let scoutWindow = NSApp.windows.first {
            scoutWindows().subtracting(before).contains(ObjectIdentifier($0))
        }
        record(
            "links: ⌥⌘ opens Scout on the link",
            scoutWindow != nil && opened(link("scout"), in: manager) == nil)
        defaults.set(routing, forKey: "externalLinkRouting")
        // the window registers once its view is up; close it after, skipping the exit
        try? await Task.sleep(for: .milliseconds(800))
        scoutWindow?.close()

        // a Scout holds one page: its links land in the browser
        let scout = TabManager(kind: .scout)
        let page = scout.openScoutSpace(on: link("scout-page"))
        if let browser = BrowserWindows.shared.browserScope {
            let kept = browser.selectedTabID
            page.onOpenLink?(link("from-scout"), .backgroundTab)
            page.onOpenLink?(link("from-scout-split"), .split)
            let landed = [opened(link("from-scout"), in: browser), opened(link("from-scout-split"), in: browser)]
            made += landed.compactMap { $0 }
            record(
                "links: from Scout, ⌘ and ⌥ open behind in the browser",
                landed.allSatisfy { $0 != nil } && scout.currentSpace.tabs.count == 1
                    && scout.currentSpace.splitGroups.isEmpty && browser.selectedTabID == kept)
            browser.isCommandBarVisible = true
            page.onOpenLink?(link("from-scout-front"), .foregroundTab)
            let shown = opened(link("from-scout-front"), in: browser)
            made += [shown].compactMap { $0 }
            record(
                "links: from Scout, ⇧⌘ shows it in the browser",
                shown != nil && browser.selectedTabID == shown?.id && !browser.isCommandBarVisible)
            page.onOpenLink?(link("from-scout-peek"), .peek)
            record(
                "links: from Scout, ⇧ loads in place, since a Scout draws no Peek",
                scout.peekTab == nil && page.lastAttemptedURL == link("from-scout-peek"))
        } else {
            record("links: from Scout, ⌘ and ⌥ open behind in the browser", false, "no browser window")
        }
        scout.windowWillClose()

        // an incognito page's links stay in its window, and never open a Scout
        let incognito = makeIncognito(from: manager)
        if let ghost = incognito.currentSpace.tabs.first {
            let windows = scoutWindows()
            ghost.onOpenLink?(link("ghost-scout"), .scout)
            ghost.onOpenLink?(link("ghost-split"), .split)
            let kept = opened(link("ghost-scout"), in: incognito)
            let split = opened(link("ghost-split"), in: incognito)
            record(
                "links: in incognito, ⌥⌘ opens a private tab behind, never a Scout",
                kept?.isPrivate == true && scoutWindows() == windows && incognito.selectedTabID == ghost.id)
            record(
                "links: in incognito, ⌥ splits inside the window",
                split?.isPrivate == true
                    && incognito.currentSpace.splitGroup(containing: ghost.id)?.contains(split!.id) == true)
            // its popups are Scouts that load every modified click in place
            let popup = TabManager(kind: .scout)
            let page = popup.openScoutSpace(adopting: ghost.webView.configuration)
            let tabs = manager.allTabs.count
            for click in [LinkClick.backgroundTab, .foregroundTab, .split, .scout, .peek] {
                page.onOpenLink?(link("popup"), click)
            }
            record(
                "links: an incognito popup loads them in place",
                page.isPrivate && page.lastAttemptedURL == link("popup") && popup.peekTab == nil
                    && manager.allTabs.count == tabs && scoutWindows() == windows)
            popup.windowWillClose()
        } else {
            record("links: in incognito, ⌥⌘ opens a private tab behind, never a Scout", false, "no tab")
        }
        incognito.windowWillClose()

        made.forEach { tab in BrowserWindows.shared.allManagers.forEach { $0.close(tab) } }
        made = []
        manager.closedTabs = closedBefore
        manager.selectedTabID = previous
        try? await Task.sleep(for: .milliseconds(200))
        record(
            "links: leaves no tab, split, Peek, page or window behind",
            slate() == slateBefore && manager.closedTabs.map(\.id) == closedBefore.map(\.id),
            "\(slateBefore) → \(slate())")
        BrowserWindows.shared.window(of: manager).map(becomeKey)
        record(
            "links: the browser window is current again after",
            BrowserWindows.shared.current === manager && scoutWindows().isEmpty
                && defaults.string(forKey: "externalLinkRouting") == routing,
            "current \(BrowserWindows.shared.current === manager), \(scoutWindows().count) Scout windows, "
                + "key \(BrowserWindows.shared.window(of: manager)?.isKeyWindow == true) active \(NSApp.isActive)")
    }

    /// per-tab `interactionState` blobs — scroll position, form contents and the
    /// back/forward list, which the session file deliberately doesn't carry
    static func testTabStateStore(manager: TabManager) async {
        let id = UUID()
        TabStateStore.remove(id)
        record("tabstate: nothing stored for an unknown tab", TabStateStore.load(id) == nil)

        TabStateStore.save(Data("blob".utf8), for: id)
        try? await Task.sleep(for: .milliseconds(300))
        record("tabstate: a blob round-trips", TabStateStore.load(id) == Data("blob".utf8))

        // the terminate path can't wait: `immediately` must be on disk before it returns
        TabStateStore.remove(id)
        TabStateStore.save(Data("now".utf8), for: id, immediately: true)
        record(
            "tabstate: an immediate save lands before it returns",
            TabStateStore.read(id) == Data("now".utf8))

        // a queued save never brings back a removed tab's state, nor beats a newer immediate save
        let raceID = UUID()
        TabStateStore.save(Data("stale".utf8), for: raceID)
        TabStateStore.remove(raceID)
        record("tabstate: a queued save never resurrects a removed tab", TabStateStore.load(raceID) == nil)
        TabStateStore.save(Data("stale".utf8), for: raceID)
        TabStateStore.save(Data("fresh".utf8), for: raceID, immediately: true)
        record(
            "tabstate: a queued save never overwrites a newer immediate save",
            TabStateStore.read(raceID) == Data("fresh".utf8))

        // closing a tab doesn't wait behind queued writes; a privacy removal does, and is done on return
        let big = Data(repeating: 0x42, count: 500 * 1024)
        let crowd = (0..<40).map { _ in UUID() }
        for other in crowd { TabStateStore.save(big, for: other) }
        TabStateStore.save(big, for: raceID)
        let closing = ContinuousClock.now
        TabStateStore.remove(raceID)
        let closeTook = ContinuousClock.now - closing
        TabStateStore.save(big, for: raceID)
        TabStateStore.remove(raceID, immediately: true)
        let gone = !FileManager.default.fileExists(
            atPath: AppStorageLocation.directory.appendingPathComponent("tabstate/\(raceID.uuidString).state").path)
        record(
            "tabstate: a tab close returns without waiting on queued writes",
            closeTook < .milliseconds(10), "\(closeTook)")
        record("tabstate: an immediate removal has deleted the file when it returns", gone)
        for other in crowd { TabStateStore.remove(other) }

        // written states come back from memory: up to 2 MB of them, never an older one, never a card's digits
        let many = (0..<40).map { _ in UUID() }
        func onDisk(_ id: UUID) -> URL { AppStorageLocation.directory.appendingPathComponent("tabstate/\(id.uuidString).state") }
        for (i, other) in many.enumerated() { TabStateStore.save(Data(repeating: UInt8(i), count: 200 * 1024), for: other) }
        TabStateStore.save(Data("last".utf8), for: raceID, immediately: true)
        for other in many { try? FileManager.default.removeItem(at: onDisk(other)) }
        let recent = many.indices.filter { TabStateStore.load(many[$0]) == Data(repeating: UInt8($0), count: 200 * 1024) }
        record(
            "tabstate: the newest written states come back without a read, and all of them hold 2 MB at most",
            recent == Array(30..<40), "\(recent.count) of 40, \(recent)")
        for other in many { TabStateStore.remove(other) }
        TabStateStore.save(Data("newer".utf8), for: raceID)
        let atOnce = TabStateStore.load(raceID)
        TabStateStore.remove(raceID)
        TabStateStore.save(Data("again".utf8), for: raceID, immediately: true)
        let afterRemoval = TabStateStore.load(raceID)
        TabStateStore.sweep(keeping: [])
        record(
            "tabstate: a kept state never comes back once a newer save, a removal or the sweep has passed it",
            atOnce == Data("newer".utf8) && afterRemoval == Data("again".utf8) && TabStateStore.load(raceID) == nil,
            "\(atOnce.map { String(decoding: $0, as: UTF8.self) } ?? "none"), \(afterRemoval.map { String(decoding: $0, as: UTF8.self) } ?? "none")")
        let card = Data("4242424242424242".utf8)
        TabStateStore.save(withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) } + card + Data([6, 0, 0, 0]), for: raceID, immediately: true)
        let kept = TabStateStore.load(raceID), written = try? Data(contentsOf: onDisk(raceID))
        record(
            "tabstate: a state comes back as it was written, without a card's digits",
            kept != nil && kept == written && kept?.range(of: card) == nil)
        TabStateStore.remove(raceID)

        // an oversized blob is dropped rather than written; the tab still comes back at its url
        TabStateStore.save(Data(repeating: 0x41, count: 600 * 1024), for: id)
        try? await Task.sleep(for: .milliseconds(300))
        record("tabstate: an oversized blob is dropped", TabStateStore.read(id) == nil)

        TabStateStore.save(Data("keep".utf8), for: id)
        let doomed = UUID()
        TabStateStore.save(Data("gone".utf8), for: doomed)
        try? await Task.sleep(for: .milliseconds(300))
        TabStateStore.sweep(keeping: [id])
        record(
            "tabstate: the sweep drops orphans and keeps the rest",
            TabStateStore.read(id) != nil && TabStateStore.read(doomed) == nil)
        TabStateStore.remove(id)

        // end to end: a live page's state is written under the tab's own id, and
        // a tab restored with that id adopts it
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: URL(string: "https://example.com"), select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading, tab.webView.url != nil { break }
        }
        let live = tab.persistableInteractionState as? Data
        record("tabstate: a loaded tab has interaction state", live?.isEmpty == false)
        TabStateStore.save(live, for: tab.id)
        try? await Task.sleep(for: .milliseconds(300))
        record("tabstate: it is filed under the tab's id", TabStateStore.read(tab.id) != nil)

        // the restore path: a lazily-restored tab takes the blob, and waking it
        // replays the session entry instead of loading the url fresh
        let restored = BrowserTab(
            id: tab.id, restoring: URL(string: "https://example.com")!, pinned: false)
        restored.adopt(interactionState: TabStateStore.load(tab.id))
        record("tabstate: an adopted blob isn't written back unchanged", !restored.hasUnsavedState)
        restored.activateIfNeeded()
        var came = false
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if restored.webView.url != nil { came = true; break }
        }
        record("tabstate: a restored tab replays it", came, restored.webView.url?.absoluteString ?? "nothing loaded")
        restored.stopLoading()
        TabStateStore.remove(tab.id)
    }
}
#endif
