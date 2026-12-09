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
    /// an action popup hosted as the url bar hosts it: sized to its page as that changes, and
    /// closed by its own `window.close()` with a script it sent to the page still landing
    /// tabCapture's audio chain reaches a tab only while the extension may reach the tab's site
    static func testTabCaptureReach() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("tab capture: a browser window", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? """
            {"manifest_version": 3, "name": "Artemis Capture Probe", "version": "1.0",
             "permissions": ["tabCapture"], "host_permissions": ["https://capture.selftest.example/*"]}
            """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("tab capture: the probe installs", false)
        }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let context = ext.contexts[Profile.defaultID] else { return record("tab capture: the probe loads", false) }
        if let pattern = try? WKWebExtension.MatchPattern(string: "https://capture.selftest.example/*") {
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        let site = tabs.newTab(url: nil, select: false)
        defer { tabs.close(site) }
        await navigate(site, to: URL(string: "https://capture.selftest.example/")!)
        let apply = {
            await ExtensionAPIBridge.shared.handle([
                "artemisCompat": "tabCapture.apply", "tabId": 4242, "chain": [["kind": "gain", "gain": 1]],
                "url": site.url?.absoluteString ?? "", "index": site.indexInWindow(for: context), "title": site.title,
            ], for: context) ?? [:]
        }
        let first = await apply()
        await navigate(site, to: URL(string: "https://elsewhere.selftest.example/")!)
        let moved = await apply()
        record(
            "tab capture: a captured tab that moves to a site the extension can't reach is out of its reach",
            first["ok"] as? Bool == true && moved["error"] as? String == "Cannot capture this tab.", "\(first) then \(moved)")
    }
}
#endif
