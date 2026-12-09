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
    /// uBlock Origin Lite comes from the Chrome Web Store once, switched on, kept in the records a
    /// relaunch restores, and never again after removal; its strict-block rules block no plain page.
    /// beside full uBlock Origin it isn't added. the network it uses is the store's and example.com/.org
    static func testExtensionPreinstall() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("preinstall: a browser window", false) }
        let key = "blockerProfilesV1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let copies = { manager.installed.filter { $0.id == ExtensionManager.blockerID } }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-other-blocker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? #"{"manifest_version": 2, "name": "uBlock Origin", "version": "1.0", "browser_specific_settings": {"gecko": {"id": "uBlock0@raymondhill.net"}}}"#
            .write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        if let other = try? await manager.installFromDisk(folder) {
            await manager.preinstallBlocker()
            record("preinstall: beside full uBlock Origin it isn't added, and the profile is passed over",
                copies().isEmpty && UserDefaults.standard.stringArray(forKey: key)?.contains(Profile.defaultID.uuidString) == true)
            manager.remove(other)
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            record("preinstall: a stand-in uBlock Origin installs", false)
        }

        let leftOut = {
            ExtensionProxyBridge.shared.consoleLog.last {
                $0.contains(ExtensionManager.blockerID) && $0.contains("rules whose regexFilter would match")
            }
        }
        await manager.preinstallBlocker()
        guard let blocker = copies().first else { return record("preinstall: uBlock Origin Lite installs from the store", false) }
        record("preinstall: uBlock Origin Lite installs from the store, on in every profile and off in incognito",
            blocker.profiles.contains(Profile.defaultID) && !blocker.allowsIncognito, blocker.version ?? "no version")
        await manager.preinstallBlocker()
        record("preinstall: a second launch installs no second copy", copies().count == 1 && copies().first === blocker)
        let records = UserDefaults.standard.data(forKey: "extensionRecordsV1")
            .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) } ?? []
        record("preinstall: it is in the records a relaunch restores, with its profiles",
            records.contains { $0.id == blocker.id && $0.profiles?.contains(Profile.defaultID) == true })

        // the strict-block rules arrive with uBlock's first ruleset sync
        for _ in 0..<600 where leftOut() == nil { try? await Task.sleep(for: .milliseconds(100)) }
        for page in ["https://example.com/", "https://example.org/"] {
            let tab = tabs.newTab(url: URL(string: page), select: true)
            for _ in 0..<100 where tab.webView.isLoading || tab.url == nil { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            record("preinstall: strict-block leaves \(page) alone", leftOut() != nil && tab.url?.absoluteString == page,
                "\(tab.url?.absoluteString ?? "nil"), \(leftOut() ?? "no strict rules left out")")
            tabs.close(tab)
        }

        manager.remove(blocker)
        await manager.preinstallBlocker()
        record("preinstall: once removed it never comes back", copies().isEmpty)
    }
}
#endif
