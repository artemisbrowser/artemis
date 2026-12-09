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
        let wasCollapsed = manager.isSidebarCollapsed, wasSelected = manager.selectedTabID, frame = window.frame
        defaults.set(LibraryMode.history.rawValue, forKey: LibraryMode.storageKey)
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
            _ = try? await page.webView.evaluateJavaScript("window.__resizes = 0")
            let still = rect(card), shut = panelEdge() ?? -1
            // a floating glass lens slides in SwiftUI; every other panel's edge is the host's masked spring
            let masked = !peek || manager.currentSpace.appearance.fill != .glass
            manager.isLibraryOpen = true
            var edges: [Int] = []
            var spring: (from: CGFloat, to: CGFloat)?
            let start = ContinuousClock.now
            while ContinuousClock.now - start < .milliseconds(900) {
                if let edge = panelEdge() { edges.append(Int(edge.rounded())) }
                if spring == nil, let mask = host.layer?.mask,
                    let slide = mask.animationKeys()?.first.flatMap(mask.animation(forKey:)) as? CASpringAnimation,
                    let from = slide.fromValue as? CGFloat, let to = slide.toValue as? CGFloat
                {
                    spring = (from, to)
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            await rest()
            let open = panelEdge() ?? -1
            let between = edges.filter { CGFloat($0) > shut + 6 && CGFloat($0) < open - 6 }
            let mechanism =
                masked
                ? spring.map { abs($0.from - (shut - open)) <= 1 && $0.to == 0 } == true && host.layer?.mask == nil
                : spring == nil
            manager.isLibraryOpen = false
            await rest()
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
                open - shut > 100 && between.count >= 3 && rect(card) == still && resized == 0 && mechanism,
                "edge \(Int(shut)) → \(Int(open)), \(between.count) frames between: \(edges); page resizes \(resized); "
                    + "\(masked ? "masked" : "SwiftUI") edge, spring \(spring.map { "\(Int($0.from)) → \(Int($0.to))" } ?? "none"); "
                    + "8 opens: \(counter.frames) frames, \(counter.longFrames) long, main busy \(Int(busy.busy * 1000 / 8)) ms per open")
        }

        manager.selectedTabID = page.id
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))
        if widen { await widens("pinned", peek: false) } else { await sweep("pinned", peek: false) }
        manager.isSidebarCollapsed = true
        await settle(.seconds(3)) { host.frame.maxX <= 0 }
        try? await Task.sleep(for: .milliseconds(600))
        if widen { return await widens("peeked", peek: true) }
        window.setFrame(NSRect(x: visible.minX + 60, y: visible.minY + 60, width: 390, height: 600), display: true)
        await sweep("peeked, 390pt window", peek: true)
    }
}
#endif
