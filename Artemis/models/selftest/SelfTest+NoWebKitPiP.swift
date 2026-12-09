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
    /// pages can't open WebKit's own Picture in Picture; the mini-player is the only one
    static func testNoWebKitPiP(manager: TabManager) async {
        let tab = manager.newTab(url: nil, select: false)
        await load(tab, html: "<html><body><video controls></video></body></html>")
        let js = "document.querySelector('video').webkitSupportsPresentationMode('picture-in-picture')"
        let supported = (try? await tab.webView.evaluateJavaScript(js)) as? Bool
        record("no webkit pip: a video can't enter WebKit's PiP", supported == false, "\(String(describing: supported))")

        // the panel holds the page's web view, so a page going away must take it down
        let player = manager.miniPlayer
        player.toggle(tab)
        let opened = player.isActive
        manager.close(tab)
        record(
            "mini-player: closing its tab closes the panel",
            opened && !player.isActive && !tab.isMiniPlayerActive, "opened=\(opened)")
        let moved = BrowserTab()
        player.toggle(moved)
        let reopened = player.isActive
        moved.rebuildWebView(with: WKWebsiteDataStore.nonPersistent())
        record(
            "mini-player: a tab rebuilt in another jar leaves it",
            reopened && !player.isActive, "opened=\(reopened)")
    }
}
#endif
