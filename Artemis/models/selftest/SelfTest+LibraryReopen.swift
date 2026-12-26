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
    /// the Library's list is on screen after every open, reopened across the slide out's settle and mid space switch;
    /// `widen` instead checks its panel widens over the page rather than jumping. both pinned and peeked
    static func testLibraryReopen(manager: TabManager, widen: Bool) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        func scrollViews(_ view: NSView) -> [NSView] {
            (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews)
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content), let card = host.superview?.subviews.first(where: { $0 !== host })
        else { return record("library reopen: the window and its sidebar are up", false) }
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: LibraryMode.storageKey), defaults.object(forKey: "sidebarWidth"))
        let savedKind = defaults.object(forKey: ArchiveKind.storageKey)
        let wasCollapsed = manager.isSidebarCollapsed, wasSelected = manager.selectedTabID, frame = window.frame
        defaults.set(LibraryMode.archive.rawValue, forKey: LibraryMode.storageKey)
        defaults.set(ArchiveKind.history.rawValue, forKey: ArchiveKind.storageKey)
        defaults.set(250.0, forKey: "sidebarWidth")
        let seedURL = URL(string: "https://library-reopen.selftest.example/row")!
        manager.history.record(url: seedURL, title: "selftest-reopen")
        let page = manager.newTab(url: nil, opensBar: false)
        let url = URL(string: "https://library-reopen.selftest.example/page")!
        page.webView.loadSimulatedRequest(
            URLRequest(url: url),
            responseHTML: "<title>Reopen</title><script>window.__resizes = 0; addEventListener('resize', () => window.__resizes++)</script>")
        await settle { !page.webView.isLoading && page.url == url }
        let extra = manager.stripSpaces.count > 1 ? nil : manager.createSpace(
            name: "Reopen", icon: "circle", appearance: SpaceAppearance(fill: .glass), profileID: manager.currentSpace.profileID)
        manager.selectedTabID = page.id
        manager.isCommandBarVisible = false
        let visible = window.screen?.visibleFrame ?? frame
        window.setFrame(NSRect(x: visible.minX + 60, y: visible.minY + 60, width: 900, height: 600), display: true)
        defer {
            manager.isLibraryOpen = false
            manager.isSidebarCollapsed = wasCollapsed
            manager.close(page)
            if let extra { manager.deleteSpace(extra) }
            manager.selectedTabID = wasSelected
            manager.history.forget { $0.url == seedURL }
            defaults.set(saved.0, forKey: LibraryMode.storageKey)
            defaults.set(savedKind, forKey: ArchiveKind.storageKey)
            defaults.set(saved.1, forKey: "sidebarWidth")
            window.setFrame(frame, display: true)
        }
        func rect(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }
        func lists() -> [CGRect] { scrollViews(host).filter { $0.window != nil }.map(rect) }
        func rest() async {
            var last: [CGRect] = [], held = 0
            await settle(.seconds(5)) {
                let now = lists() + [rect(card)]
                held = now == last ? held + 1 : 0
                last = now
                return held == 10
            }
        }
        /// a list in the Library's column that the spaces did not have
        func libraryShown(besides spaces: Set<ObjectIdentifier>) -> Bool {
            scrollViews(host).contains {
                $0.window != nil && !spaces.contains(ObjectIdentifier($0)) && rect($0).minX < LibrarySidebar.sidebarWidth / 2
                    && rect($0).maxX > 0 && rect($0).width > 100
            }
        }

        func sweep(_ label: String, peek: Bool) async {
            if peek { manager.sidebarPeekRequest += 1 }
            await rest()
            var spaces = Set(scrollViews(host).map(ObjectIdentifier.init))
            manager.isLibraryOpen = true
            await rest()
            let opened = libraryShown(besides: spaces)
            // how long the slide out holds the list before it unmounts
            manager.isLibraryOpen = false
            let start = ContinuousClock.now
            var settleMs = 0
            while ContinuousClock.now - start < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(2))
                if !libraryShown(besides: spaces) && scrollViews(host).count <= spaces.count {
                    settleMs = Int((ContinuousClock.now - start) / .milliseconds(1))
                    break
                }
            }
            await rest()
            var blank: [Int] = [], why: [String] = []
            for _ in 0..<3 {
                for delay in stride(from: max(settleMs - 60, 0), through: settleMs + 24, by: 3) {
                    manager.isLibraryOpen = true
                    await rest()
                    manager.isLibraryOpen = false
                    try? await Task.sleep(for: .milliseconds(delay))
                    manager.isLibraryOpen = true
                    await rest()
                    if !libraryShown(besides: spaces) {
                        blank.append(delay)
                        try? await Task.sleep(for: .seconds(1))
                        why.append("\(delay): host \(Int(host.frame.minX)) lists \(lists().map { [Int($0.minX), Int($0.width)] }) later \(libraryShown(besides: spaces))")
                    }
                    manager.isLibraryOpen = false
                    await rest()
                }
            }
            // opened mid space switch
            var midBlank: [String] = []
            if manager.stripSpaces.count > 1 {
                let home = manager.currentSpace, other = manager.stripSpaces.first { $0.id != home.id }!
                manager.selectSpace(other)
                await rest()
                spaces.formUnion(scrollViews(host).map(ObjectIdentifier.init))
                manager.selectSpace(home)
                await rest()
                for wait in [0, 30, 90] {
                    manager.selectSpace(other)
                    try? await Task.sleep(for: .milliseconds(wait))
                    manager.isLibraryOpen = true
                    await rest()
                    if !libraryShown(besides: spaces) {
                        midBlank.append("switch+\(wait)ms")
                    }
                    manager.isLibraryOpen = false
                    manager.selectSpace(home)
                    await rest()
                }
            }
            record(
                "library reopen (\(label)): the Library's list shows after every open, however soon after a close",
                opened && settleMs > 0 && blank.isEmpty && midBlank.isEmpty,
                "first open \(opened), unmounts \(settleMs) ms after close; blank on reopen at \(blank) ms; \(midBlank) \(why)")
        }

        /// the sidebar's top-row drag strip spans the rig: its trailing edge in window points
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func panelEdge() -> CGFloat? {
            views(host).filter { "\(type(of: $0))".contains("DragView") }.map(rect).max { $0.width < $1.width }?.maxX
        }
        func widens(_ label: String, peek: Bool) async {
            if peek { manager.sidebarPeekRequest += 1 }
            await rest()
            // a peeked lens is sampled on a warm open: its first one mounts the Library on the main thread
            if peek {
                manager.isLibraryOpen = true
                await rest()
                manager.isLibraryOpen = false
                await rest()
            }
            _ = try? await page.webView.evaluateJavaScript("window.__resizes = 0")
            let still = rect(card)
            // a floating glass lens slides in SwiftUI; every other panel's edge is the host's masked spring
            let masked = !peek || manager.currentSpace.appearance.fill != .glass
            // each open from a settled close that has unmounted the Library
            var slid = true, opens: [String] = []
            for _ in 0..<(masked ? 1 : 12) {
                try? await Task.sleep(for: .seconds(Motion.librarySpring.settlingDuration + 0.5))
                let shut = panelEdge() ?? -1
                var edges: [Int] = []
                var spring: (from: CGFloat, to: CGFloat)?
                // read on each display frame, so only a frame the app failed to draw goes missing
                let ticks = Bench.FrameCounter()
                ticks.onTick = { _ in
                    if let edge = panelEdge() { edges.append(Int(edge.rounded())) }
                    if spring == nil, let mask = host.layer?.mask,
                        let slide = mask.animationKeys()?.first.flatMap(mask.animation(forKey:)) as? CASpringAnimation,
                        let from = slide.fromValue as? CGFloat, let to = slide.toValue as? CGFloat
                    {
                        spring = (from, to)
                    }
                }
                ticks.start(in: content)
                manager.isLibraryOpen = true
                try? await Task.sleep(for: .milliseconds(900))
                ticks.stop()
                await rest()
                let open = panelEdge() ?? -1
                let between = edges.filter { CGFloat($0) > shut + 6 && CGFloat($0) < open - 6 }
                let mechanism =
                    masked
                    ? spring.map { abs($0.from - (shut - open)) <= 1 && $0.to == 0 } == true && host.layer?.mask == nil
                    : spring == nil
                // a masked edge is a spring in the render server, drawn however busy the main thread is
                let ok = open - shut > 100 && (masked || between.count >= 3) && mechanism
                slid = slid && ok
                opens.append(
                    "\(Int(shut)) → \(Int(open)), \(between.count) between, spring "
                        + (spring.map { "\(Int($0.from)) → \(Int($0.to))" } ?? "none")
                        + (ok ? "" : " \(edges.prefix(12))"))
                manager.isLibraryOpen = false
                await rest()
            }
            // eight more opens, timed on the display link and the main run loop without probes
            let counter = Bench.FrameCounter(), busy = Bench.BusyMeter()
            for _ in 0..<8 {
                counter.start(in: content)
                busy.start()
                manager.isLibraryOpen = true
                try? await Task.sleep(for: .milliseconds(600))
                busy.stop()
                counter.stop()
                await rest()
                manager.isLibraryOpen = false
                await rest()
            }
            let resized = (try? await page.webView.evaluateJavaScript("window.__resizes")) as? Int ?? -1
            record(
                "library widen (\(label)): the panel widens from the sidebar to the Library over frames, and the page never moves",
                slid && rect(card) == still && resized == 0,
                "\(masked ? "masked" : "SwiftUI") edge: \(opens.joined(separator: "; ")); page resizes \(resized); "
                    + "8 opens: \(counter.frames) frames, \(counter.longFrames) long, main busy \(Int(busy.busy * 1000 / 8)) ms per open")
        }

        manager.selectedTabID = page.id
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))
        if widen { await widens("pinned", peek: false) } else { await sweep("pinned", peek: false) }
        manager.isSidebarCollapsed = true
        // a pointer left where a closing Library shrinks the rig from under it dismisses the peek
        if let screen = window.screen?.visibleFrame, let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: screen.maxX - 60, y: primary.frame.maxY - screen.midY))
        }
        await settle(.seconds(3)) { host.frame.maxX <= 0 }
        try? await Task.sleep(for: .milliseconds(600))
        if widen { return await widens("peeked", peek: true) }
        let retracted = Int(host.frame.maxX)
        let hidden = Set(scrollViews(host).map(ObjectIdentifier.init))
        manager.openLibrary(.archive)
        await rest()
        let inView = libraryShown(besides: hidden), hostX = Int(host.frame.minX)
        manager.isLibraryOpen = false
        await settle(.seconds(2)) { host.frame.maxX <= 0 }
        let gone = Int(host.frame.maxX)
        record(
            "library reopen: opened while the collapsed sidebar is out of sight, the Library comes into view and leaves with its close",
            retracted <= 0 && inView && gone <= 0,
            "sidebar host's right edge at \(retracted), then x \(hostX) while open, then right edge \(gone) once closed")
        // open while the sidebar collapses away from the pointer, so the Library stays open out of sight
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))
        manager.openLibrary(.archive)
        await rest()
        manager.isSidebarCollapsed = true
        await settle(.seconds(3)) { host.frame.maxX <= 0 }
        let away = Int(host.frame.maxX), stillOpen = manager.isLibraryOpen
        manager.openLibrary(.archive)
        await rest()
        let back = Int(host.frame.maxX)
        manager.isLibraryOpen = false
        await settle(.seconds(2)) { host.frame.maxX <= 0 }
        record(
            "library reopen: asked for again while open out of sight, the Library comes back into view",
            stillOpen && away <= 0 && back > 0, "sidebar host's right edge at \(away) while open out of sight, then \(back) once asked")
        // a peek the Library asked for outlasts releases that are not its close
        manager.openLibrary(.archive)
        await rest()
        manager.isDraggingWindow = true
        try? await Task.sleep(for: .milliseconds(100))
        manager.isDraggingWindow = false
        try? await Task.sleep(for: .milliseconds(800))
        let afterDrag = Int(host.frame.maxX)
        manager.isLibraryOpen = false
        await settle(.seconds(2)) { host.frame.maxX <= 0 }
        manager.sidebarGlanceRequest += 1
        try? await Task.sleep(for: .milliseconds(300))
        manager.openLibrary(.archive)
        try? await Task.sleep(for: .seconds(2.5))
        let afterGlance = Int(host.frame.maxX), glanceOpen = manager.isLibraryOpen
        manager.isLibraryOpen = false
        await settle(.seconds(2)) { host.frame.maxX <= 0 }
        record(
            "library reopen: a peek the Library asked for stays while it is open, through a window drag's end and a glance's timer",
            afterDrag > 0 && afterGlance > 0 && glanceOpen,
            "sidebar host's right edge \(afterDrag) after the drag ended, \(afterGlance) after the glance ran out")
        // asked for just after the Library shuts, a peek or glance is the request's own: the close slide's rest leaves it up
        var stayed: [Bool] = []
        for ask in [{ manager.sidebarPeekRequest += 1 }, { manager.sidebarGlanceRequest += 1 }] {
            manager.openLibrary(.archive)
            await rest()
            manager.isLibraryOpen = false
            try? await Task.sleep(for: .milliseconds(50))
            ask()
            try? await Task.sleep(for: .milliseconds(1500))
            stayed.append(manager.isSidebarInSight)
            manager.isSidebarCollapsed = false
            try? await Task.sleep(for: .milliseconds(300))
            manager.isSidebarCollapsed = true
            await settle(.seconds(2)) { host.frame.maxX <= 0 }
        }
        record(
            "library reopen: a peek or glance asked for as the Library shuts stays up once its close slide has rested",
            stayed == [true, true], "in sight 1.5 s on: peek \(stayed[0]), glance \(stayed[1])")
        // the menu item closes a Library whose peek is still sliding in
        func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
        NSApp.mainMenu.map(AppDelegate.refresh)
        let item = walk(NSApp.mainMenu).first { $0.title == "Library" && $0.submenu == nil && $0.action != nil }
        manager.openLibrary(.archive)
        try? await Task.sleep(for: .milliseconds(250))
        let settled = manager.isSidebarSettled, inSight = manager.isSidebarInSight
        if let item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        await settle { !manager.isLibraryOpen }
        record(
            "library reopen: the menu's Library item closes a Library in a peek still sliding in",
            item != nil && !manager.isLibraryOpen,
            "item \(item != nil), settled \(settled), in sight \(inSight), key \(window.isKeyWindow), open after \(manager.isLibraryOpen)")
        manager.isLibraryOpen = false
        await settle(.seconds(2)) { host.frame.maxX <= 0 }
        window.setFrame(NSRect(x: visible.minX + 60, y: visible.minY + 60, width: 390, height: 600), display: true)
        await sweep("peeked, 390pt window", peek: true)
        // a private window has no Library, so with tabs on top its toolbar offers none
        let topKey = defaults.object(forKey: WindowChrome.tabsOnTopKey), offered = WindowChrome.offersTop
        let locking = defaults.object(forKey: SpaceLock.incognitoRequiresUnlockKey)
        WindowChrome.offersTop = true
        defaults.set(true, forKey: WindowChrome.tabsOnTopKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        IncognitoWindow.open()
        var privateWindow: NSWindow?
        await settle(.seconds(5)) {
            privateWindow = NSApp.windows.first { BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return privateWindow != nil
        }
        func labels(_ element: NSObject, _ depth: Int = 0) -> [String] {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            guard depth < 40 else { return [] }
            let children = (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
            return [ax("accessibilityLabel") as? String].compactMap { $0 } + children.flatMap { labels($0, depth + 1) }
        }
        await settle(.seconds(3)) { privateWindow.map { labels($0).contains("Back") } ?? false }
        let seen = privateWindow.map { labels($0) } ?? []
        privateWindow?.close()
        WindowChrome.offersTop = offered
        defaults.set(topKey, forKey: WindowChrome.tabsOnTopKey)
        defaults.set(locking, forKey: SpaceLock.incognitoRequiresUnlockKey)
        // the deferred unpin is a no-op until this window leaves tabs on top
        await settle(.seconds(3)) { manager.tabsOnTop == WindowChrome.allowsTop(defaults.bool(forKey: WindowChrome.tabsOnTopKey)) }
        record(
            "library reopen: with tabs on top, a private window's toolbar offers no Library",
            seen.contains("Back") && !seen.contains("Library"),
            "private window \(privateWindow != nil), toolbar \(seen.contains("Back")), Library \(seen.contains("Library"))")
    }
}
#endif
