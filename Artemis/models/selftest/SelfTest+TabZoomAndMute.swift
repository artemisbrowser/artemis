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
    static func testTabZoomAndMute(manager: TabManager) async {
        let tab = BrowserTab()
        await load(tab, html: "<html><body><h1>zoom</h1></body></html>")

        tab.setZoom(1.25)
        record("tab: zoom applies to the web view", abs(tab.webView.pageZoom - 1.25) < 0.001)
        tab.resetZoom()
        record("tab: reset returns to 100%", abs(tab.webView.pageZoom - 1.0) < 0.001)

        record(
            "tab: engine exposes page mute SPI",
            tab.webView.responds(to: Selector(("_setPageMuted:"))))
        tab.setMuted(true)
        record("tab: mute flag set", tab.isMuted)
        tab.setMuted(false)
        record("tab: unmute flag cleared", !tab.isMuted)

        // zoom must survive the web view being rebuilt for a container move
        tab.setZoom(1.5)
        tab.setMuted(true)
        tab.rebuildWebView(with: WKWebsiteDataStore.nonPersistent())
        record("tab: zoom survives a container rebuild", abs(tab.webView.pageZoom - 1.5) < 0.001)
        record("tab: mute survives a container rebuild", tab.isMuted)
        tab.setMuted(false)
        // the rebuilt tab is ephemeral, so its reset isn't remembered: the site's 150% is forgotten here
        ZoomStore.shared.setZoom(ZoomStore.defaultZoom, for: URL(string: "https://selftest.example/"))
    }
}
#endif
