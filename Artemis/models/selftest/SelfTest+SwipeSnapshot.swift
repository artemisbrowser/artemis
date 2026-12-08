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
    /// WebKit shows a swipe's snapshot only when its pixel size is the page's whole-point size times
    /// the scale: after a back and a forward the back item's is, at a whole and a half-point sidebar width
    static func testSwipeSnapshot(manager: TabManager) async {
        let copy = Selector(("_copySnapshotForTesting"))
        guard WKBackForwardListItem.instancesRespond(to: copy) else {
            return note("swipe snapshot: skipped, this WebKit has no _copySnapshotForTesting")
        }
        guard let window = BrowserWindows.shared.window(of: manager),
            let served = serveLoopback("<html><body style='background:#234'>swipe</body></html>")
        else { return record("swipe snapshot: a window and a served page", false) }
        defer { close(served.socket) }
        func page(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(served.port)/\(name)")! }
        let defaults = UserDefaults.standard
        let storedWidth = defaults.object(forKey: "sidebarWidth")
        let previous = manager.selectedTabID
        let wasCollapsed = manager.isSidebarCollapsed
        let tab = manager.newTab(url: page("start"), select: true)
        func restore() async {
            manager.close(tab)
            manager.selectedTabID = previous
            manager.isSidebarCollapsed = wasCollapsed
            if let storedWidth { defaults.set(storedWidth, forKey: "sidebarWidth") } else {
                defaults.removeObject(forKey: "sidebarWidth")
            }
            // the page keeps moving until the sidebar has stopped, and the next group measures it.
            // a collapsed sidebar never reads as settled
            await settle { wasCollapsed || manager.isSidebarSettled }
            if wasCollapsed { try? await Task.sleep(for: .seconds(Motion.sidebarSpring.settlingDuration)) }
        }
        // WebKit records navigation snapshots only for a page that takes the gesture
        tab.webView.allowsBackForwardNavigationGestures = true
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false
        becomeKey(window)
        await settle(.seconds(6)) {
            tab.webView.url == page("start") && !tab.webView.isLoading && tab.webView.window === window
        }
        guard tab.webView.window === window else {
            record("swipe snapshot: the page is mounted in the window", false, "showsPagesNow \(manager.showsPagesNow)")
            return await restore()
        }

        // the caller owns the image
        typealias Copy = @convention(c) (AnyObject, Selector) -> Unmanaged<CGImage>?
        for width in [250.0, 250.5] {
            defaults.set(width, forKey: "sidebarWidth")
            // the sidebar's slide and the page's resize settle have both landed
            var held = 0, last = CGRect.null
            for _ in 0..<100 where held < 10 {
                let now = tab.webView.convert(tab.webView.bounds, to: nil)
                held = now == last ? held + 1 : 0
                last = now
                try? await Task.sleep(for: .milliseconds(40))
            }
            // a 1x display, the Library's own width or a rounded stored width leaves no half point to test
            let hostWidth = tab.webHost?.bounds.width ?? 0
            if width != width.rounded(), hostWidth == hostWidth.rounded() {
                note("swipe snapshot: skipped at sidebar width \(width), where the host is a whole \(hostWidth) pt wide")
                continue
            }
            let a = page("a\(width)"), b = page("b\(width)")
            for url in [a, b] {
                tab.load(url)
                await settle(.seconds(6)) { tab.webView.url == url && !tab.webView.isLoading }
                try? await Task.sleep(for: .milliseconds(300))
            }
            tab.webView.goBack()
            await settle(.seconds(6)) { tab.webView.url == a && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(300))
            tab.webView.goForward()
            await settle(.seconds(6)) { tab.webView.url == b && !tab.webView.isLoading }
            var item: WKBackForwardListItem?
            var image: CGImage?
            await settle {
                item = tab.webView.backForwardList.backItem
                image = item.flatMap { unsafeBitCast($0.method(for: copy), to: Copy.self)($0, copy)?.takeRetainedValue() }
                return item?.url == a && image != nil
            }
            let bounds = tab.webView.bounds, scale = window.backingScaleFactor
            let expected = CGSize(width: bounds.width.rounded(.down) * scale, height: bounds.height.rounded(.down) * scale)
            record(
                "swipe snapshot: at sidebar width \(width) the back item's snapshot is the page's whole-point size in pixels",
                item?.url == a && image.map { CGSize(width: $0.width, height: $0.height) } == expected,
                "snapshot \(image.map { "\($0.width)x\($0.height) px" } ?? "missing") of \(item?.url.path ?? "no back item"), "
                    + "page \(bounds.width)x\(bounds.height) pt in a \(hostWidth) pt wide host, scale \(scale)")
        }
        await restore()
    }
}
#endif
