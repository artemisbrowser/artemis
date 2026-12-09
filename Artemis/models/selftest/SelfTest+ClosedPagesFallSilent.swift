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
    /// every way a page leaves the browser stops its sound, whoever still holds the view
    static func testClosedPagesFallSilent(manager: TabManager) async {
        let previous = manager.selectedTabID
        defer { manager.selectedTabID = previous }
        let tone = silentLoop + " a.play().catch(function(){}); return true;"
        func state(_ view: WKWebView) async -> WKMediaPlaybackState {
            await withCheckedContinuation { done in
                view.requestMediaPlaybackState(completionHandler: { done.resume(returning: $0) })
            }
        }
        // a page still navigating (Peek's, Scout's) would leave the tone in a document it then replaces
        func play(_ tab: BrowserTab) async {
            await settle(.seconds(10)) { !tab.webView.isLoading }
            await load(tab, html: "<html><body>tone</body></html>")
            _ = try? await tab.webView.callAsyncJavaScript(tone, contentWorld: .page)
            await settle { await state(tab.webView) == .playing }
        }
        // silence is read before retire's deferred close lands, at 1 s
        func check(_ path: String, _ tab: BrowserTab, close: () -> Void) async {
            let view = tab.webView
            let before = await state(view)
            close()
            await settle(.milliseconds(800)) { await state(view) != .playing }
            let after = await state(view)
            record(
                "closed pages: \(path) silences its page", before == .playing && after != .playing,
                "before \(before.rawValue) after \(after.rawValue)")
            await settle(.seconds(2)) { view.spiValue(forKey: "_isClosed") as? Bool == true }
            record("closed pages: \(path) then closes its page", view.spiValue(forKey: "_isClosed") as? Bool == true)
        }

        let closed = manager.newTab(url: nil, select: true)
        await play(closed)
        await check("a tab's close", closed) { manager.close(closed) }

        let pin = manager.newTab(url: nil, select: true)
        await play(pin)
        manager.togglePin(pin)
        await check("⌘W on a pinned tab", pin) { manager.closeAndKeepPinned(pin) }
        manager.close(pin)

        let favourite = manager.newTab(url: nil, select: true)
        await play(favourite)
        manager.toggleEssential(favourite)
        await check("closing a favourite", favourite) { manager.close(favourite) }
        manager.removeEssential(favourite)

        let moved = manager.newTab(url: nil, select: true)
        await play(moved)
        await check("a profile move", moved) { moved.rebuildWebView(with: .nonPersistent()) }
        manager.close(moved)

        manager.peek(URL(string: "https://selftest.example/peek")!)
        if let peek = manager.peekTab {
            await play(peek)
            await check("closing Peek", peek) { manager.closePeek() }
        } else {
            record("closed pages: closing Peek silences its page", false, "no peek opened")
        }

        let scout = TabManager(kind: .scout)
        let scoutPage = scout.openScoutSpace(on: URL(string: "https://selftest.example/scout")!)
        await play(scoutPage)
        await check("closing a Scout window", scoutPage) { scout.windowWillClose() }

        let incognito = makeIncognito(from: manager)
        if let page = incognito.selectedTab {
            await play(page)
            await check("closing an incognito window", page) { incognito.windowWillClose() }
        } else {
            record("closed pages: closing an incognito window silences its page", false, "no incognito page")
        }
    }
}
#endif
