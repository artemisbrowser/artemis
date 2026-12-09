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
    /// the other half: does a real page's text actually reach the index?
    static func testFullTextCapture(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasEnabled = defaults.bool(forKey: FullTextIndex.enabledKey)
        defaults.set(true, forKey: FullTextIndex.enabledKey)
        defer { defaults.set(wasEnabled, forKey: FullTextIndex.enabledKey) }

        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        let marker = "quokka" + "bellwether"
        let html = """
            <html><head><title>Index Capture</title>
            <script>var noise = "scriptsAreNotProse";</script>
            <style>.x { color: red }</style></head>
            <body><h1>Capture</h1><p>\(marker) appears exactly once in the prose, and
            this paragraph is long enough to clear the two-hundred-character floor that
            keeps navigation bars and loading spinners out of the index entirely, which
            is the sort of thing that would otherwise fill it with nothing.</p></body></html>
            """
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://capture.fulltext.example/"))
        // the indexer waits 1.5s after the page settles
        var hits: [PageTextHit] = []
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(400))
            hits = await manager.currentProfile.pageIndex.search(marker)
            if !hits.isEmpty { break }
        }
        record(
            "fulltext: a real page's text reaches the index", !hits.isEmpty,
            hits.first?.url.absoluteString ?? "never indexed")
        let scriptHits = await manager.currentProfile.pageIndex.search("scriptsAreNotProse")
        record("fulltext: script and style contents are skipped", scriptHits.isEmpty)
        await manager.currentProfile.pageIndex.clear(since: Date(timeIntervalSinceNow: -300))
    }

    // MARK: - Passwords and passkeys
}
#endif
