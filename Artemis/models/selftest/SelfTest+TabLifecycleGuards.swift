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
    /// keep-loaded, the close handshake, crash recovery: what keeps a page from vanishing
    static func testTabLifecycleGuards() async {
        let tab = BrowserTab()
        await load(tab, html: "<html><head><title>Guarded</title></head><body>draft</body></html>")
        tab.keepsLoaded = true
        record("lifecycle: a kept-loaded tab never hibernates", !tab.canHibernate)
        tab.keepsLoaded = false
        let saved = TabRecord(url: "https://example.com/", keepsLoaded: true)
        let decoded = (try? JSONEncoder().encode(saved)).flatMap {
            try? JSONDecoder().decode(TabRecord.self, from: $0)
        }
        record("lifecycle: keep-loaded survives the session file", decoded?.keepsLoaded == true)
        record("lifecycle: a page with no beforeunload closes at once", tab.tryClose())
        tab.webView.setSPIValue(true, forKey: "artemisNoSuchKey")
        record(
            "lifecycle: a WebKit SPI key this OS lacks reads nil and ignores writes, without a crash",
            tab.webView.spiValue(forKey: "_artemisNoSuchKey") == nil
                && tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0 > 0)
        _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => alert('still there?')); 0")
        await settle { tab.pendingDialog != nil }
        record(
            "lifecycle: a page waiting on its alert never hibernates",
            tab.pendingDialog != nil && !tab.canHibernate)
        tab.answerDialog(true)
        tab.hibernate()
        record(
            "lifecycle: a hibernated tab keeps its page's title",
            tab.isHibernated && tab.title == "Guarded", tab.title)

        // the delegate is called directly: the `_killWebContentProcess` SPI takes the app down with it
        let crashed = BrowserTab()
        await load(crashed, html: "<html><head><title>Crashed</title></head><body>page</body></html>")
        crashed.webViewWebContentProcessDidTerminate(crashed.webView)
        let reloadedEarly = crashed.webView.isLoading
        crashed.activateIfNeeded()
        record(
            "lifecycle: a crashed page off screen waits, then reloads when shown",
            !reloadedEarly && crashed.webView.isLoading)
    }
}
#endif
