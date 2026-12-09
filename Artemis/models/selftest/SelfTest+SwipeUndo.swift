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
    /// a back swipe lands where the page was left and settles soon after the swipe ends, whether the
    /// page comes back whole from the back/forward cache or is rebuilt and grows only after it loads
    static func testSwipeUndo(manager: TabManager) async {
        let begin = Selector(("_beginBackSwipeForTesting")), complete = Selector(("_completeBackSwipeForTesting"))
        guard WKWebView.instancesRespond(to: begin), WKWebView.instancesRespond(to: complete) else {
            return note("swipe undo: skipped, this WebKit has no simulated swipe")
        }
        // a `late` page is 100 px tall until 500 ms after it loads or pops, as a feed fetched by script is
        let html = """
            <html><body style='margin:0;height:9000px'><script>
            const late = location.pathname.includes('late');
            const grow = () => { document.body.style.height = '100px'; setTimeout(() => document.body.style.height = '9000px', 500) };
            if (late) { grow(); addEventListener('load', grow) }
            addEventListener('popstate', () => { if (late) grow() });
            </script></body></html>
            """
        guard let served = serveLoopback(html) else { return record("swipe undo: the loopback page serves", false) }
        defer { close(served.socket) }
        let previous = manager.selectedTabID
        manager.isCommandBarVisible = false
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        if let window = BrowserWindows.shared.window(of: manager) { becomeKey(window) }
        let view = tab.webView
        func scrollY() async -> Double { (try? await view.evaluateJavaScript("scrollY")) as? Double ?? -1 }
        func evict() {
            let clear = Selector(("_clearBackForwardCache"))
            if view.responds(to: clear) { view.perform(clear) }
        }
        func open(_ url: URL, scrolledTo y: Int) async {
            if view.url == nil {
                view.load(URLRequest(url: url))
            } else {
                _ = try? await view.evaluateJavaScript("location.href = '\(url.path)'")
            }
            await settle(.seconds(6)) { view.url == url && !view.isLoading }
            await settle(.seconds(2)) { (try? await view.evaluateJavaScript("document.body.scrollHeight")) as? Int ?? 0 > y }
            _ = try? await view.evaluateJavaScript("scrollTo(0, \(y))")
            await settle { await scrollY() == Double(y) }
        }
        /// ms from the swipe's end until the snapshot is gone and the page sits at `y`, nil past 4 s
        func settled(at url: URL, y: Double, after start: CFTimeInterval) async -> (ms: Double?, y: Double) {
            var landed = -1.0
            while CACurrentMediaTime() - start < 4 {
                let shown = view.spiValue(forKey: "_isShowingNavigationGestureSnapshot") as? Bool ?? false
                if view.url == url, !shown {
                    landed = await scrollY()
                    if abs(landed - y) < 1 { return ((CACurrentMediaTime() - start) * 1000, landed) }
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
            return (nil, landed)
        }
        func swipeBack(to url: URL, y: Double) async -> (ms: Double?, y: Double) {
            _ = view.perform(begin)
            try? await Task.sleep(for: .milliseconds(100))
            let start = CACurrentMediaTime()
            _ = view.perform(complete)
            return await settled(at: url, y: y, after: start)
        }
        func check(_ name: String, _ result: (ms: Double?, y: Double), y: Double) {
            record(
                "swipe undo: \(name) lands where it was left within 1.5 s of the swipe's end",
                result.ms.map { $0 < 1500 } ?? false,
                "y \(Int(result.y)) of \(Int(y)), settled \(result.ms.map { "after \(Int($0)) ms" } ?? "never")")
        }
        func page(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(served.port)/\(name)")! }

        for (name, path, evicts) in [
            ("a page back from the cache", "cached", false), ("a page loaded again", "loaded", true),
            ("a page loaded again that grows after loading", "late", true),
        ] {
            let a = page("a-\(path)"), b = page("b-\(path)")
            await open(a, scrolledTo: 2400)
            await open(b, scrolledTo: 1200)
            if evicts { evict() }
            check(name, await swipeBack(to: a, y: 2400), y: 2400)
            if evicts { evict() }
            let start = CACurrentMediaTime()
            view.goForward()
            check("forward to \(name)", await settled(at: b, y: 1200, after: start), y: 1200)
        }

        // a single-page app swaps its view on popstate and renders the old one again a moment later
        let spa = page("a-spa-late")
        await open(spa, scrolledTo: 2400)
        _ = try? await view.evaluateJavaScript("history.pushState({}, '', '/b-spa-late'); grow(); scrollTo(0, 0)")
        try? await Task.sleep(for: .milliseconds(800))
        check("a single-page app's view rendered again after popstate", await swipeBack(to: spa, y: 2400), y: 2400)
    }
}
#endif
