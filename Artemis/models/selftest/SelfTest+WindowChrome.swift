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
    static func testWindowChrome(manager: TabManager) async {
        record("chrome: default rim is the house 10pt", WindowChrome.defaultEdgeInset == 10)

        // rim 0 → the window's own radius (via the window mask: radius 0 on a flush card),
        // then linear down to square at `squaringInset`, which sits past the slider's max
        record(
            "chrome: flush card defers to the window's own mask",
            WindowChrome.cardRadius(inset: 0) == 0)
        let outer = WindowChrome.outerWindowRadius
        let squaring = WindowChrome.squaringInset
        record(
            "chrome: radius shrinks linearly with the rim",
            [1.0, 4, 6, 10, 16].allSatisfy { inset in
                abs(WindowChrome.cardRadius(inset: inset) - outer * (1 - inset / squaring)) < 0.001
            })
        record(
            "chrome: square exactly where the curve says",
            WindowChrome.cardRadius(inset: squaring) == 0)
        record(
            "chrome: the widest rim the slider allows still has a corner",
            WindowChrome.cardRadius(inset: WindowChrome.range.upperBound) > 0)
        record(
            "chrome: near-flush is near the window radius",
            abs(WindowChrome.cardRadius(inset: 1) - outer * (1 - 1.0 / squaring)) < 0.001)

        record(
            "chrome: a thin rim can't swallow the resize strip",
            WindowChrome.minGrabWidth > 0 && WindowChrome.range.lowerBound == 0)

        // the setting round-trips through defaults, since the window reads it
        // through @AppStorage and other code through WindowChrome.edgeInset
        let original = UserDefaults.standard.object(forKey: WindowChrome.edgeInsetKey)
        UserDefaults.standard.set(0.0, forKey: WindowChrome.edgeInsetKey)
        record("chrome: full-bleed setting reads back", WindowChrome.edgeInset == 0)
        // the toolbar's row sits above the page at any rim
        let toolbar = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)

        // at rim 0 the page must touch the window edges, measured off the live WKWebView, not
        // the SwiftUI frame. a restored tab may have no mounted web view, so open a real page
        let probeTab = manager.newTab(url: URL(string: "https://example.com/"), select: true)
        _ = await loadRemote(probeTab, "https://example.com/")
        try? await Task.sleep(for: .milliseconds(400))
        defer { manager.close(probeTab) }
        if let window = mainWindow(),
            let content = window.contentView, probeTab.webView.window === window {
            let webView = probeTab.webView
            UserDefaults.standard.set(0.0, forKey: WindowChrome.edgeInsetKey)
            try? await Task.sleep(for: .milliseconds(600))
            let rect = webView.convert(webView.bounds, to: nil)
            let top = content.frame.height - rect.maxY
            let bottom = rect.minY
            let trailing = content.frame.width - rect.maxX
            note(
                "page gaps at rim 0 — top=\(String(format: "%.1f", top)) "
                    + "trailing=\(String(format: "%.1f", trailing)) "
                    + "bottom=\(String(format: "%.1f", bottom)) leading=\(String(format: "%.1f", rect.minX))")
            record(
                "chrome: rim 0 means the page touches the window edges",
                abs(top) < 0.5 && abs(trailing) < 1 && abs(bottom) < 1,
                "top=\(String(format: "%.1f", top)) trailing=\(String(format: "%.1f", trailing)) bottom=\(String(format: "%.1f", bottom))")

            // collapsed, a window keeps its rim when another one goes fullscreen
            let wasCollapsed = manager.isSidebarCollapsed
            manager.isSidebarCollapsed = true
            UserDefaults.standard.set(10.0, forKey: WindowChrome.edgeInsetKey)
            func leading() -> CGFloat { webView.convert(webView.bounds, to: nil).minX }
            await settle { abs(leading() - 10) < 0.5 }
            let elsewhere = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                styleMask: [.titled], backing: .buffered, defer: true)
            elsewhere.isReleasedWhenClosed = false
            NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: elsewhere)
            try? await Task.sleep(for: .milliseconds(600))
            record(
                "chrome: another window going fullscreen leaves this one's rim",
                abs(leading() - 10) < 0.5, "page leading=\(String(format: "%.1f", leading()))")
            NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: elsewhere)
            manager.isSidebarCollapsed = wasCollapsed
            // the page keeps moving until the sidebar is back out, and the next group measures it
            await settle { wasCollapsed || manager.isSidebarSettled }
        } else {
            record("chrome: rim 0 means the page touches the window edges", false, "no mounted web view to measure")
        }
        for (key, value) in [(WindowChrome.edgeInsetKey, original), (BrowserToolbar.shownKey, toolbar)] {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}
#endif
