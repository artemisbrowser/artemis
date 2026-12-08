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
    /// "Open new tabs as a page": ⌘T opens a blank tab on its address, or an extension's
    /// `chrome_url_overrides.newtab`; off, it is the command bar
    static func testNewTabPage(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let defaults = UserDefaults.standard
        let wasOn = TabManager.newTabOpensPage
        let previous = manager.selectedTabID
        var opened: [BrowserTab] = []
        defer {
            defaults.set(wasOn, forKey: TabManager.newTabOpensPageKey)
            manager.isCommandBarVisible = false
            manager.addressBarOrigin = nil
            for tab in opened { manager.close(tab) }
            manager.selectedTabID = previous
        }
        let count = { manager.currentSpace.tabs.count }
        let editsAddress = { manager.isCommandBarVisible && (manager.commandBarEditsAddress || manager.addressBarOrigin != nil) }

        defaults.set(false, forKey: TabManager.newTabOpensPageKey)
        manager.isCommandBarVisible = false
        let before = count()
        manager.requestNewTab()
        record(
            "new tab page: off, ⌘T opens the command bar and no tab",
            manager.isCommandBarVisible && !editsAddress() && count() == before)
        manager.isCommandBarVisible = false

        defaults.set(true, forKey: TabManager.newTabOpensPageKey)
        manager.requestNewTab()
        let blank = manager.selectedTab
        if let blank, count() == before + 1 { opened.append(blank) }
        record(
            "new tab page: on, ⌘T opens a blank tab with its address being edited",
            count() == before + 1 && blank?.isBlank == true && editsAddress(),
            "tabs \(before) → \(count()), blank \(blank?.isBlank == true), address \(editsAddress())")
        manager.requestNewTab()
        if count() == before + 2, let second = manager.selectedTab { opened.append(second) }
        record("new tab page: ⌘T with the address open opens another tab", count() == before + 2 && editsAddress())
        manager.isCommandBarVisible = false
        manager.addressBarOrigin = nil

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-newtab-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? #"{"manifest_version": 3, "name": "Artemis New Tab Probe", "version": "1.0", "chrome_url_overrides": {"newtab": "newtab.html"}, "options_ui": {"page": "newtab.html"}}"#
            .write(to: root.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "<html><body>new tab probe</body></html>"
            .write(to: root.appendingPathComponent("newtab.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await extensions.installFromDisk(root) else {
            return record("new tab page: the probe installs", false)
        }
        defer { extensions.remove(ext) }
        let profile = manager.currentSpace.profileID
        await settle(.seconds(10)) { extensions.hasRehydrated }
        _ = WebExtensionRuntime.controller(for: profile)
        extensions.setEnabled(ext, true, in: profile)
        await settle(.seconds(5)) { ext.contexts[profile]?.isLoaded == true }
        guard let page = extensions.newTabPage(for: manager) else {
            return record("new tab page: an enabled extension's override is found", false)
        }
        manager.requestNewTab()
        guard let tab = manager.selectedTab, count() == before + 3 else {
            return record("new tab page: ⌘T opens a tab for the extension's page", false, "tabs \(count())")
        }
        opened.append(tab)
        await settle(.seconds(5)) { tab.webView.url == page.url && !tab.webView.isLoading }
        let text = (try? await tab.webView.evaluateJavaScript("document.body.innerText")) as? String
        record(
            "new tab page: an extension's new tab page loads in the new tab, its address being edited",
            page.url.lastPathComponent == "newtab.html" && text == "new tab probe" && editsAddress(),
            "url \(tab.webView.url?.absoluteString ?? "nil"), text \(text ?? "nil"), error \(tab.loadError ?? "nil")")

        guard let served = serveLoopback("<html><body>site</body></html>") else {
            return record("new tab page: a loopback server starts", false)
        }
        defer { close(served.socket) }
        let site = "http://127.0.0.1:\(served.port)/"
        // judged by the page's text: a load WebKit drops still leaves `webView.url` on the address asked for
        func recordSite(_ name: String, in tab: BrowserTab) async {
            let text = { (try? await tab.webView.evaluateJavaScript("document.body.innerText")) as? String }
            await settle(.seconds(5)) { await text() == "site" }
            let shown = await text()
            record(
                name, shown == "site" && tab.webView.url?.absoluteString == site,
                "url \(tab.webView.url?.absoluteString ?? "nil"), text \(shown ?? "nil")")
        }
        tab.load(URL(string: site)!)
        await recordSite("new tab page: an address typed on the extension's page loads", in: tab)

        manager.requestNewTab()
        if let linked = manager.selectedTab, linked !== tab {
            opened.append(linked)
            await settle(.seconds(5)) { linked.webView.url == page.url && !linked.webView.isLoading }
            _ = try? await linked.webView.evaluateJavaScript(
                "const link = document.createElement('a'); link.href = '\(site)'; document.body.append(link); link.click(); 0")
            await recordSite("new tab page: a link on the extension's page loads", in: linked)
        } else {
            record("new tab page: a link on the extension's page loads", false, "no second tab")
        }

        let known = Set(manager.allTabs.map(\.id))
        extensions.openOptionsPage(for: ext)
        if let options = manager.allTabs.first(where: { !known.contains($0.id) }) {
            opened.append(options)
            await settle(.seconds(5)) { options.webView.url == page.url && !options.webView.isLoading }
            options.load(URL(string: site)!)
            await recordSite("new tab page: an address typed on the extension's options page loads", in: options)
        } else {
            record("new tab page: an address typed on the extension's options page loads", false, "no options tab")
        }

        // WebKit hands a tab the page opens the extension's configuration too
        manager.requestNewTab()
        if let opener = manager.selectedTab, !known.contains(opener.id) {
            opened.append(opener)
            await settle(.seconds(5)) { opener.webView.url == page.url && !opener.webView.isLoading }
            let had = Set(manager.allTabs.map(\.id))
            _ = try? await opener.webView.callAsyncJavaScript("window.open('\(site)')", contentWorld: .page)
            await settle { manager.allTabs.contains { !had.contains($0.id) } }
            if let popup = manager.allTabs.first(where: { !had.contains($0.id) }) {
                opened.append(popup)
                await recordSite("new tab page: a site the extension's page opens in a new tab loads", in: popup)
            } else {
                record("new tab page: a site the extension's page opens in a new tab loads", false, "no new tab")
            }
        }

        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let incognito = makeIncognito(from: manager)
        record("new tab page: incognito gets a blank tab, not the extension's page", extensions.newTabPage(for: incognito) == nil)
        incognito.windowWillClose()

        extensions.setEnabled(ext, false, in: profile)
        await settle { ext.contexts[profile]?.isLoaded != true }
        record("new tab page: a disabled extension's page is not used", extensions.newTabPage(for: manager) == nil)
    }
}
#endif
