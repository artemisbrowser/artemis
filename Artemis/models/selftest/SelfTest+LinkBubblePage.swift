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
    /// the ⌘T and ⌘L bars keep the keyboard, text and caret through the sidebar
    /// hiding, pinning, peeking and timing out, and through a press on the bar
    /// where it covers the sidebar; a field in the sidebar gives it up
    /// the link bubble lasts only while the page that reported its link is the one shown, unchanged
    static func testLinkBubblePage(manager: TabManager) async {
        let home = manager.selectedTabID
        // a tab made without a url opens the ⌘T bar
        defer {
            manager.isCommandBarVisible = false
            manager.selectedTabID = home
        }
        func hovered() async -> BrowserTab {
            let tab = manager.newTab()
            await load(tab, html: "<html><body><a id='l' href='https://selftest-bubble.example/page'>link</a></body></html>")
            tab.webView.evaluateJavaScript(
                "document.getElementById('l').dispatchEvent(new MouseEvent('mouseover', {bubbles: true}))", completionHandler: nil)
            await settle { manager.hoveredLinkURL != nil }
            return tab
        }
        func gone() async -> Bool {
            await settle(.seconds(2)) { manager.hoveredLinkURL == nil }
            return manager.hoveredLinkURL == nil
        }
        defer { manager.hoveredLinkURL = nil }

        let left = await hovered()
        let reported = manager.hoveredLinkURL != nil
        try? await Task.sleep(for: .milliseconds(400))
        record("link bubble: a link the page reports stays up while that page is shown", reported && manager.hoveredLinkURL != nil)
        let other = manager.newTab()
        let leftWithIt = await gone()
        manager.selectedTabID = left.id
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "link bubble: it goes when another tab is shown, and is not back with its own",
            reported && leftWithIt && manager.hoveredLinkURL == nil, "left \(leftWithIt), now \(String(describing: manager.hoveredLinkURL))")
        manager.close(other)
        manager.close(left)

        let moved = await hovered()
        let before = manager.hoveredLinkURL != nil
        await load(moved, html: "<html><body>elsewhere</body></html>")
        let navigated = await gone()
        record(
            "link bubble: it goes when its page loads another", before && navigated,
            "before \(before), now \(String(describing: manager.hoveredLinkURL)), in a window \(moved.webView.window != nil)")
        manager.hoveredLinkURL = nil
        manager.close(moved)

        let closed = await hovered()
        let had = manager.hoveredLinkURL != nil
        manager.close(closed)
        let shut = await gone()
        record("link bubble: it goes when its tab is closed", had && shut)
    }
}
#endif
