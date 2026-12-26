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

        // the page menu's item as WebKit hands it over with its own PiP off
        func menuItem(on tab: BrowserTab) async -> NSMenuItem? {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let item = menu.addItem(withTitle: "Enter Picture in Picture", action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierTogglePictureInPicture")
            item.isEnabled = false
            guard
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: tab.webView.window?.windowNumber ?? 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return nil }
            tab.webView.willOpenMenu(menu, with: event)
            await settle(.seconds(2)) { item.isEnabled }
            return item
        }
        let player = manager.miniPlayer
        let item = await menuItem(on: tab)
        let offered = item?.isEnabled == true
        if offered, let item { NSApp.sendAction(item.action!, to: item.target, from: item) }
        await settle(.seconds(2)) { player.isActive }
        record("mini-player: the page menu's Enter Picture in Picture opens it", offered && player.isActive, "enabled=\(offered)")
        player.dismiss()
        let framed = manager.newTab(url: nil, select: false)
        await load(framed, html: "<html><body><iframe srcdoc='<video controls></video>'></iframe></body></html>")
        record(
            "mini-player: the page menu doesn't offer it for a video in a frame, which it can't take",
            await menuItem(on: framed)?.isEnabled == false)
        manager.close(framed)

        // the panel holds the page's web view, so a page going away must take it down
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
