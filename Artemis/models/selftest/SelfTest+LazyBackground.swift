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
    /// background tabs (⌘-click, middle-click) wait for a click when the setting is on,
    /// and load at once when it is off; a loopback hit counter says which happened
    static func testLazyBackground(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let key = TabManager.lazyBackgroundTabsKey
        let wasLazy = defaults.object(forKey: key)
        defer {
            if let wasLazy { defaults.set(wasLazy, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        var hits: [String] = []
        func lazyHits() -> Int { hits.count { $0.contains("/lazy") } }
        guard let served = serveLoopback("<html><body>lazy background</body></html>", seen: { line in
            Task { @MainActor in hits.append(line) }
        }) else { return record("lazybackground: a loopback page serves", false) }
        defer { close(served.socket) }
        let base = "http://127.0.0.1:\(served.port)"
        let url = URL(string: "\(base)/lazy")!

        let previous = manager.selectedTabID
        let source = manager.newTab(url: URL(string: "\(base)/source")!, select: true)
        var made = [source]
        defer {
            for tab in made where tab !== source { manager.close(tab) }
            manager.close(source)
            if let previous { manager.selectedTabID = previous }
        }
        await settle(.seconds(8)) { source.url != nil && !source.isLoading }

        // on: the tab behind waits, unloaded, until it is clicked
        defaults.set(true, forKey: key)
        source.onOpenLink?(url, .backgroundTab)
        await settle(.seconds(5)) { manager.currentSpace.tabs.contains { $0.pendingURL == url } }
        let lazyTab = manager.currentSpace.tabs.first { $0.pendingURL == url }
        if let lazyTab { made.append(lazyTab) }
        try? await Task.sleep(for: .seconds(1))
        record(
            "lazybackground: with the setting on, a background tab waits unloaded",
            lazyTab != nil && lazyTab?.webView.url == nil && lazyHits() == 0,
            "tab \(lazyTab != nil), url \(lazyTab?.webView.url?.absoluteString ?? "nil"), server hits \(lazyHits())")
        if let lazyTab {
            manager.selectedTabID = lazyTab.id
            await settle(.seconds(8)) { lazyTab.webView.url == url && !lazyTab.isLoading }
            record(
                "lazybackground: clicking the waiting tab loads it",
                lazyTab.webView.url == url && lazyHits() > 0, "server hits \(lazyHits())")
            manager.selectedTabID = source.id
        }

        // off: the tab behind loads at once, no click needed
        defaults.set(false, forKey: key)
        let before = lazyHits()
        source.onOpenLink?(url, .backgroundTab)
        await settle(.seconds(8)) {
            manager.currentSpace.tabs.contains { $0.id != lazyTab?.id && $0.webView.url == url && !$0.isLoading }
        }
        let eager = manager.currentSpace.tabs.first { $0.id != lazyTab?.id && $0.webView.url == url }
        if let eager { made.append(eager) }
        record(
            "lazybackground: with the setting off, a background tab loads at once",
            eager != nil && lazyHits() > before, "server hits \(lazyHits()) (was \(before))")
    }
}
#endif
