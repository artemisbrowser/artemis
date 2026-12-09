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
    /// An extension runs in incognito only once allowed there, and nothing it sees
    /// there reaches history; its private window leaves the runtime with the window
    static func testIncognitoExtensions(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-incognito-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Incognito Probe", "version": "1.0",
            "permissions": ["history"], "host_permissions": ["https://selftest.example/*"],
            "content_scripts": [[
                "matches": ["https://selftest.example/*"], "js": ["mark.js"], "run_at": "document_start",
            ]],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? #"document.documentElement.dataset.artemisIncognito = "ran";"#
            .write(to: root.appendingPathComponent("mark.js"), atomically: true, encoding: .utf8)
        guard let ext = try? await extensions.installFromDisk(root) else {
            record("incognito extensions: the probe installs", false)
            return
        }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true)
        try? await Task.sleep(for: .milliseconds(600))

        let mark = { (tab: BrowserTab) async -> String in
            await load(tab, html: "<html><body>incognito probe</body></html>")
            return (try? await tab.webView.evaluateJavaScript(
                "document.documentElement.dataset.artemisIncognito ?? 'none'")) as? String ?? "?"
        }
        let previous = manager.selectedTabID
        let regular = manager.newTab(url: nil, select: false)
        let control = await mark(regular)
        manager.close(regular)
        manager.selectedTabID = previous
        record("incognito extensions: the probe's content script runs on a regular page", control == "ran", control)

        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let incognito = makeIncognito(from: manager)
        guard let tab = incognito.currentSpace.tabs.first else {
            record("incognito extensions: a window opens with a tab", false)
            return
        }
        let context = ext.context(in: manager.currentProfile.id)
        // WebKit's own lists ignore access; what the extension may see follows hasAccessToPrivateData
        let announced = {
            context.openWindows.contains { ($0 as? ExtensionWindow)?.tabManager === incognito && $0.isPrivate?(for: context) == true }
        }

        let before = await mark(tab)
        record(
            "incognito extensions: off by default, its content script stays out",
            !ext.allowsIncognito && !context.hasAccessToPrivateData && before == "none", "mark=\(before)")
        record("incognito extensions: the incognito window is announced to the runtime", announced())

        extensions.setAllowsIncognito(ext, true)
        try? await Task.sleep(for: .milliseconds(300))
        let after = await mark(tab)
        record(
            "incognito extensions: once allowed, its content script runs there",
            context.hasAccessToPrivateData && after == "ran", "mark=\(after)")

        let stored = (defaults.data(forKey: "extensionRecordsV1"))
            .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) }?
            .first { $0.id == ext.id }
        record("incognito extensions: the choice is remembered", stored?.allowsIncognito == true)

        let visited = tab.url ?? URL(string: "https://selftest.example/")!
        let visits = { manager.history.entries.first { $0.url == visited }?.visitCount ?? 0 }
        let visitsBefore = visits()
        _ = await ExtensionAPIBridge.shared.handleBrowserData(
            "history.add", ["url": visited.absoluteString, "title": "Added"], for: context)
        let listed = await ExtensionAPIBridge.shared.handleBrowserData(
            "history.search", ["url": visited.absoluteString], for: context)?["items"] as? [[String: Any]] ?? []
        let seen = listed.map { "\($0["visitCount"] ?? "?") \($0["title"] ?? "?")" }
        record(
            "incognito extensions: a page seen in incognito never reaches history through an extension, which sees its add as on any page",
            extensions.isVisitedPrivately(visited) && visits() == visitsBefore && seen == ["\(visitsBefore + 1) Added"],
            "\(visited.absoluteString) visits \(visitsBefore) → \(visits()), seen \(seen)")

        incognito.windowWillClose()
        record("incognito extensions: a closed incognito window leaves the runtime", !announced())

        var refusing = manifest
        refusing["incognito"] = "not_allowed"
        try? JSONSerialization.data(withJSONObject: refusing).write(to: root.appendingPathComponent("manifest.json"))
        if let refused = try? await WKWebExtension(resourceBaseURL: root) {
            let probe = InstalledExtension(
                id: "selftest-refuses-incognito", source: .disk, webExtension: refused, profiles: [], isPinned: false)
            extensions.setAllowsIncognito(probe, true)
            record("incognito extensions: \"not_allowed\" can't be overridden", !probe.allowsIncognito)
        }
    }
}
#endif
