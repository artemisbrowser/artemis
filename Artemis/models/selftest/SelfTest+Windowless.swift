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
    /// with every browser window closed the app stays up, and ⌘T and ⌘N each open a window. the
    /// suite's task ends with its window, so this runs in a task of its own
    static func testWindowless() async {
        reportedCancel = true
        await Task { @MainActor in
            @MainActor func closeAll() async {
                let windows = BrowserWindows.shared.allManagers.compactMap { BrowserWindows.shared.window(of: $0) }
                for window in windows { window.close() }
                await settle { BrowserWindows.shared.allManagers.isEmpty }
            }
            await closeAll()
            let closed = BrowserWindows.shared.allManagers.isEmpty
            press("t")
            await settle(.seconds(5)) { BrowserWindows.shared.mainManagers.first?.isCommandBarVisible == true }
            let viaNewTab = BrowserWindows.shared.mainManagers.first
            record(
                "windowless: with every window closed, ⌘T opens a window on the new-tab bar",
                closed && viaNewTab?.isCommandBarVisible == true
                    && viaNewTab.flatMap { BrowserWindows.shared.window(of: $0) }?.isVisible == true,
                "closed \(closed) windows \(BrowserWindows.shared.mainManagers.count) "
                    + "bar \(viaNewTab?.isCommandBarVisible ?? false)")
            await closeAll()
            press("n")
            await settle(.seconds(5)) { !BrowserWindows.shared.mainManagers.isEmpty }
            record(
                "windowless: and ⌘N opens one too",
                BrowserWindows.shared.mainManagers.first.flatMap { BrowserWindows.shared.window(of: $0) }?.isVisible == true,
                "windows \(BrowserWindows.shared.mainManagers.count)")
        }.value
    }

    /// take a run's own visits back out of the user's history and archive: the
    /// reserved test names (RFC 2606), which a test host must use; a `.local` name
    /// resolves over multicast DNS and raises the Local Network prompt
    static func forgetTestTraces(_ manager: TabManager) {
        func isTestHost(_ url: URL) -> Bool {
            guard let host = url.host()?.lowercased() else { return false }
            let names = ["example", "test", "invalid", "example.com", "example.net", "example.org"]
            return names.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        for profile in manager.profiles {
            profile.history.forget { isTestHost($0.url) }
            profile.archive.forget { isTestHost($0.url) }
            profile.inputHistory.forget { URL(string: $0).map(isTestHost) ?? false }
            profile.history.saveNow()
            profile.archive.saveNow()
        }
    }

    // MARK: - Storage
}
#endif
