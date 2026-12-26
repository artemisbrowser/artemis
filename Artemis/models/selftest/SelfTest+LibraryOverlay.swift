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
    /// the Library slides over the page: no page moves or resizes, the panel takes the clicks over it, closing hands them back
    static func testLibraryOverlay(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        func scrollViews(_ view: NSView) -> [NSView] {
            (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews)
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content), let card = host.superview?.subviews.first(where: { $0 !== host })
        else { return record("library overlay: the window and its sidebar are up", false) }
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: WindowChrome.sidebarOnRightKey), defaults.object(forKey: LibraryMode.storageKey))
        let savedKind = defaults.object(forKey: ArchiveKind.storageKey)
        let wasCollapsed = manager.isSidebarCollapsed, wasSelected = manager.selectedTabID
        defaults.set(LibraryMode.archive.rawValue, forKey: LibraryMode.storageKey)
        defaults.set(ArchiveKind.history.rawValue, forKey: ArchiveKind.storageKey)
        let seedURL = URL(string: "https://library-overlay.selftest.example/row")!
        manager.history.record(url: seedURL, title: "selftest-overlay")
        var pages: [BrowserTab] = []
        for path in ["one", "two"] {
            let page = manager.newTab(url: nil, opensBar: false)
            let url = URL(string: "https://library-overlay.selftest.example/\(path)")!
            page.webView.loadSimulatedRequest(
                URLRequest(url: url),
                responseHTML: "<title>Overlay</title><script>window.__resizes = 0; addEventListener('resize', () => window.__resizes++)</script>")
            await settle { !page.webView.isLoading && page.url == url }
            pages.append(page)
        }
        manager.isCommandBarVisible = false
        defer {
            manager.isLibraryOpen = false
            manager.isSidebarCollapsed = wasCollapsed
            for page in pages { manager.close(page) }
            manager.selectedTabID = wasSelected
            manager.history.forget { $0.url == seedURL }
            defaults.set(saved.0, forKey: WindowChrome.sidebarOnRightKey)
            defaults.set(saved.1, forKey: LibraryMode.storageKey)
            defaults.set(savedKind, forKey: ArchiveKind.storageKey)
        }

        func rect(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }
        /// the card and each shown page, in window points
        func reading() -> [CGRect] { [rect(card)] + pages.filter { $0.webView.window != nil }.map { rect($0.webView) } }
        /// waits for the Library's lists and the pages to hold through ten polls
        func rest() async {
            var last: [CGRect] = [], held = 0
            await settle(.seconds(5)) {
                let now = reading() + scrollViews(host).map(rect)
                held = now == last ? held + 1 : 0
                last = now
                return held == 10
            }
        }
        /// every frame of a slide: whether anything differed from `still`
        func watch(_ still: [CGRect]) async -> Int {
            var moved = 0
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(8))
                if reading() != still { moved += 1 }
            }
            return moved
        }
        func hit(_ point: NSPoint) -> NSView? { content.superview?.hitTest(point) }
        func resizes() async -> Int {
            var total = 0
            for page in pages where page.webView.window != nil {
                total += (try? await page.webView.evaluateJavaScript("window.__resizes")) as? Int ?? -1
            }
            return total
        }
        func reset() async {
            for page in pages { _ = try? await page.webView.evaluateJavaScript("window.__resizes = 0") }
        }

        /// opens and closes the Library over what is shown, reading the page side of the card
        func cycle(_ label: String, onRight: Bool, peek: Bool = false) async {
            await rest()
            await reset()
            // past the sidebar and its grip, short of the Library's edge
            let still = reading(), reach = (defaults.object(forKey: "sidebarWidth") as? Double ?? 250).rounded() + 70
            let point = NSPoint(x: onRight ? content.bounds.width - reach : reach, y: still[0].midY)
            let under = pages.first { $0.webView.window != nil && hit(point)?.isDescendant(of: $0.webView) == true }
            manager.isLibraryOpen = true
            var moved = await watch(still)
            if peek {
                manager.sidebarPeekRequest += 1
                moved += await watch(still)
            }
            await rest()
            let over = hit(point)?.isDescendant(of: host) == true
            let listOver = scrollViews(host).contains { $0.window != nil && rect($0).minX < point.x && rect($0).maxX > point.x }
            let lists = scrollViews(host).map { "\(Int(rect($0).minX))…\(Int(rect($0).maxX))" }
            manager.isLibraryOpen = false
            moved += await watch(still)
            await rest()
            let back = under.map { hit(point)?.isDescendant(of: $0.webView) == true } ?? false
            let after = reading(), resized = await resizes()
            record(
                "library overlay (\(label)): the page neither moves nor resizes while the Library opens and closes",
                moved == 0 && after == still && resized == 0,
                "\(moved) frames moved, \(resized) resize events, \(still) → \(after)")
            record(
                "library overlay (\(label)): open, the Library lies over the page's edge and takes its clicks",
                over && listOver, "hit at \(point): \(over), lists \(lists)")
            record(
                "library overlay (\(label)): closed, the page is back under the pointer", under != nil && back,
                "page under at first \(under != nil), after \(back)")
        }

        manager.selectedTabID = pages[0].id
        manager.isSidebarCollapsed = false
        for onRight in [false, true] {
            defaults.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
            try? await Task.sleep(for: .milliseconds(900))
            await cycle("pinned, \(onRight ? "right" : "left")", onRight: onRight)
        }
        defaults.set(false, forKey: WindowChrome.sidebarOnRightKey)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let space = manager.currentSpace, look = space.appearance, height = content.bounds.height
        space.appearance.fill = .gradient
        space.appearance.grain = 0
        // one panel at any sidebar width, a glass space next door: no tint step along its top and bottom rows,
        // and its list reaches the sidebar's edge
        let savedLayout = (defaults.object(forKey: "sidebarWidth"), defaults.object(forKey: WindowChrome.edgeInsetKey))
        let neighbour = manager.createSpace(
            name: "Overlay Glass", icon: "circle", appearance: SpaceAppearance(fill: .glass), profileID: space.profileID)
        if let from = manager.spaces.firstIndex(where: { $0.id == neighbour.id }),
            let home = manager.spaces.firstIndex(where: { $0.id == space.id }) {
            manager.spaces.insert(manager.spaces.remove(at: from), at: home + 1)
        }
        manager.selectSpace(space)
        manager.selectedTabID = pages[0].id
        manager.isCommandBarVisible = false
        defaults.set(8.0, forKey: WindowChrome.edgeInsetKey)
        for (width, onRight) in [(354.0, false), (250.0, false), (420.0, false), (354.0, true)] {
            defaults.set(width, forKey: "sidebarWidth")
            defaults.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
            try? await Task.sleep(for: .milliseconds(900))
            await rest()
            manager.isLibraryOpen = true
            await rest()
            let span = max(width, LibrarySidebar.sidebarWidth) + 8, side = content.bounds.width
            var step: CGFloat = 1, samples = 0, worst = ""
            if let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue() {
                let rep = NSBitmapImageRep(cgImage: image), scale = CGFloat(rep.pixelsWide) / window.frame.width
                step = 0
                for y in [4, height - 4] {
                    var last: [CGFloat]?
                    for x in stride(from: 24.0, through: span - 18, by: 2) {
                        let c = rep.colorAt(x: Int((onRight ? side - x : x) * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
                        let now: [CGFloat] = [c?.redComponent ?? -1, c?.greenComponent ?? -1, c?.blueComponent ?? -1]
                        if let last {
                            let jump = zip(now, last).map { abs($0 - $1) }.reduce(CGFloat(0), +)
                            if jump > step { (step, worst) = (jump, "at x \(Int(x)), y \(Int(y)): \(last.map { Int($0 * 255) }) → \(now.map { Int($0 * 255) })") }
                        }
                        last = now
                        samples += 1
                    }
                }
            }
            let lists: [CGRect] = scrollViews(host).filter { $0.window != nil }.map(rect)
            let library = lists.filter { (onRight ? side - $0.maxX : $0.minX) < width / 2 }
            let reach: CGFloat = library.map { onRight ? side - $0.minX : $0.maxX }.max() ?? 0
            let edge = width - Sidebar.trailingInset(rim: 8, collapsed: false)
            let order = manager.stripSpaces, at = order.firstIndex { $0.id == space.id } ?? -2
            let glassNext = order.indices.contains(at + 1) && order[at + 1].appearance.fill == .glass
            manager.isLibraryOpen = false
            await rest()
            let label = "library overlay (sidebar \(Int(width))pt, \(onRight ? "right" : "left"))"
            record(
                "\(label): one tint across the panel's width", samples > 100 && step <= 0.03,
                "largest step \(Int(step * 255))/255 \(worst) over \(samples) samples, glass next door \(glassNext)")
            record("\(label): the Library's list reaches the sidebar's edge", reach >= edge - 1, "list to \(reach), sidebar's to \(edge)")
        }
        manager.deleteSpace(neighbour)
        manager.selectSpace(space)
        manager.selectedTabID = pages[0].id
        manager.isCommandBarVisible = false
        defaults.set(false, forKey: WindowChrome.sidebarOnRightKey)
        defaults.set(savedLayout.0, forKey: "sidebarWidth")
        defaults.set(savedLayout.1, forKey: WindowChrome.edgeInsetKey)
        space.appearance = look
        manager.isSidebarCollapsed = true
        await settle(.seconds(3)) { host.frame.maxX <= 0 }
        try? await Task.sleep(for: .milliseconds(600))
        await cycle("sidebar hidden, peeked", onRight: false, peek: true)
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))
        guard let split = manager.createSplit(pages, anchor: pages[0]) else {
            return record("library overlay (split): the two pages tile", false)
        }
        await settle { manager.displayedSplitGroup === split && pages.allSatisfy { $0.webView.window != nil } }
        await cycle("split", onRight: false)
        manager.dissolveSplit(split)
    }
}
#endif
