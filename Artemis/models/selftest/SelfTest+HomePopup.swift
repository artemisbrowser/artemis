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
    /// the visit that unlocks the Home icon puts a card over its browser window, once, never over incognito;
    /// Use it switches the icon to Home through the add-on download
    static func testHomePopup(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let (wasUnlocked, chosen) = (HomeEgg.isUnlocked, defaults.string(forKey: AppIconChoice.storageKey))
        let (manifest, base) = (AppIconAddons.manifest, AppIconAddons.base)
        let folder = AppStorageLocation.directory.appending(path: "AppIcons")
        defer {
            manager.card = nil
            defaults.set(wasUnlocked, forKey: HomeEgg.unlockedKey)
            AppIconAddons.manifest = manifest
            AppIconAddons.base = base
            defaults.set(chosen, forKey: AppIconChoice.storageKey)
            try? FileManager.default.removeItem(at: folder)
            AppIconChoice.apply()
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func button(_ label: String, in e: NSObject?, depth: Int = 0) -> NSObject? {
            guard let e else { return nil }
            if ax(e, "accessibilityLabel") as? String == label { return e }
            guard depth < 60 else { return nil }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { button(label, in: $0 as? NSObject, depth: depth + 1) }.first
        }
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView else {
            return record("home popup: the window is up", false)
        }
        let home = URL(string: "https://artemisbrowser.app/")!

        let incognito = makeIncognito(from: manager)
        defer { incognito.windowWillClose() }
        defaults.set(false, forKey: HomeEgg.unlockedKey)
        HomeEgg.unlock(from: incognito)
        try? await Task.sleep(for: .milliseconds(300))
        let privateTab = incognito.currentSpace.tabs.first
        record(
            "home popup: an incognito window's visit doesn't unlock, and an unlock from one shows no card anywhere",
            privateTab?.isPrivate == true && !HomeEgg.unlocks(home, isSecure: true, isPrivate: privateTab?.isPrivate ?? false)
                && incognito.card == nil && BrowserWindows.shared.allManagers.allSatisfy { $0.card == nil })

        let scout = TabManager(kind: .scout)
        defaults.set(false, forKey: HomeEgg.unlockedKey)
        HomeEgg.unlock(from: scout)
        let front = BrowserWindows.shared.browserScope
        record(
            "home popup: a Scout visit shows it over the browser window, never the Scout one",
            scout.card == nil && front?.kind == .main && front?.card == .homeIcon)
        front?.card = nil

        defaults.set(false, forKey: HomeEgg.unlockedKey)
        HomeEgg.unlock(from: manager)
        await settle { button("Use it", in: content) != nil }
        record(
            "home popup: the unlocking visit puts the card over its window with Use it and Not now",
            manager.card == .homeIcon && button("Use it", in: content) != nil && button("Not now", in: content) != nil)

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        var files: [String: Data] = [:]
        for look in ["light", "dark"] {
            AppIconAddons.manifest["home-\(look)"] = AddonDownload.Entry(sha256: sha, size: png.count)
            files["/home-\(look)-\(sha.prefix(8)).png"] = png
        }
        guard let server = serveFiles(files) else { return record("home popup: the loopback server starts", false) }
        defer { close(server.socket) }
        try? FileManager.default.removeItem(at: folder)
        AppIconAddons.base = URL(string: "http://127.0.0.1:\(server.port)/")!
        let pressed = button("Use it", in: content)?.perform(Selector(("accessibilityPerformPress"))) != nil
        await settle(.seconds(10)) { AppIconChoice.current == .home && manager.card == nil }
        record(
            "home popup: Use it downloads Home, sets it as the app icon and closes the card",
            pressed && AppIconChoice.current == .home && AppIconAddons.data(.home, dark: false) == png
                && NSApp.applicationIconImage.size == NSSize(width: 40, height: 40) && manager.card == nil,
            "pressed \(pressed) icon \(AppIconChoice.current) card \(String(describing: manager.card))")

        await settle { button("Use it", in: content) == nil }
        HomeEgg.unlock(from: manager)
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "home popup: a later visit shows it no more",
            manager.card == nil && button("Use it", in: content) == nil)

        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        var visits: [Bool] = [], cards: [WindowCard?] = []
        for _ in 0..<3 {
            if visits.count < 2 { defaults.set(false, forKey: HomeEgg.unlockedKey) }
            visits.append(await loadRemote(tab, home.absoluteString))
            await settle(.seconds(2)) { manager.card != nil }
            cards.append(manager.card)
            manager.card = nil
        }
        record(
            "home popup: a real visit unlocks, a repeat on the warm connection still does, and the next shows nothing",
            visits == [true, true, true] && cards == [.homeIcon, .homeIcon, nil] && HomeEgg.isUnlocked,
            "visits \(visits) cards \(cards) serverTrust \(tab.webView.serverTrust != nil)")
    }

    // MARK: - Diagnostics
}
#endif
