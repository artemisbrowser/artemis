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
    /// Delete outside a text field reaches the page and leaves its history alone
    static func testDeleteKey(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("delete key: the browser window is up", false)
        }
        // two file loads: an HTML-string load leaves no back item
        let pages = ["first", "later"].map { AppStorageLocation.file("selftest-delete-\($0).html") }
        let html = "<html><body>page<script>window.seen=0;addEventListener('keydown',e=>{if(e.key==='Backspace')seen++})</script></body></html>"
        for page in pages { try? html.write(to: page, atomically: true, encoding: .utf8) }
        let previous = manager.selectedTabID
        let tab = manager.newTab(select: true)
        manager.isCommandBarVisible = false
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
            for page in pages { try? FileManager.default.removeItem(at: page) }
        }
        for page in pages {
            tab.load(page)
            await settle(.seconds(6)) { tab.webView.url?.lastPathComponent == page.lastPathComponent && !tab.webView.isLoading }
        }
        await settle { tab.webView.window === window }
        window.makeFirstResponder(tab.webView)
        if let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)
        {
            tab.webView.keyDown(with: event)
        }
        await settle(.seconds(2)) { tab.webView.url?.lastPathComponent != pages[1].lastPathComponent }
        let seen = (try? await tab.webView.evaluateJavaScript("window.seen")) as? Int
        record(
            "delete key: a press the page lets through leaves it on its page",
            tab.canGoBack && seen == 1 && tab.webView.url?.lastPathComponent == pages[1].lastPathComponent,
            "page saw \(seen.map(String.init) ?? "nil"), on \(tab.webView.url?.lastPathComponent ?? "nil"), can go back \(tab.canGoBack)")
    }
}
#endif
