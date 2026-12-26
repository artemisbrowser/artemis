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
    /// a download that turns ready before its bar has drawn: the bar mounts already finishing
    static func testUpdateReadyAtOnce() async {
        let updates = Updates.shared
        var installs = 0
        let reply: (SPUUserUpdateChoice) -> Void = { if $0 == .install { installs += 1 } }
        updates.offer("9.9.9", channel: nil, downloaded: false, reply: reply)
        updates.updateAndRestart()
        updates.showDownloadInitiated {}
        updates.showReady(toInstallAndRelaunch: reply)
        let asked = installs
        try? await Task.sleep(for: .seconds(Updates.finish + 0.3))
        record("update flow: a bar that turns up finishing plays it out once it has a size", updates.finishing == nil)
        record(
            "update flow: Update & restart downloads, then relaunches by itself once the finish has played",
            asked == 1 && installs == 2, "\(asked) then \(installs)")
        updates.dismissUpdateInstallation()

        updates.pose(.failed("no connection"))
        updates.updateAndRestart()
        installs = 0
        updates.offer("9.9.9", channel: nil, downloaded: false, reply: reply)
        updates.act()
        updates.showDownloadInitiated {}
        updates.showReady(toInstallAndRelaunch: reply)
        try? await Task.sleep(for: .seconds(Updates.finish + 0.3))
        record(
            "update flow: Try Again arms no restart for the update its check finds",
            installs == 1 && updates.flow == .ready("9.9.9"), "\(installs) install answers, \(updates.flow)")
        updates.dismissUpdateInstallation()

        // never started, so it fetches nothing; Sparkle's own flag says a scheduled check or quiet download is running
        let session = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: updates, delegate: updates)
        session.setValue(true, forKey: "sessionInProgress")
        updates.pose(updater: session)
        updates.pose(.idle)
        updates.act()
        let shown = updates.flow
        // still open as that session ends, so the check asked for then shows the same way
        updates.updater(session, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        record(
            "update flow: Check Now during a background check shows as checking, and checks again once that ends",
            shown == .checking && updates.flow == .checking, "\(shown) then \(updates.flow)")
        // Sparkle's look for an update to resume opens a session too, and closes it without a word to its delegate
        session.setValue(false, forKey: "sessionInProgress")
        await settle { updates.flow != .checking }
        record(
            "update flow: a session that closes without a word doesn't leave About on checking",
            updates.flow == .idle, "\(updates.flow)")
        updates.pose(updater: nil)
        updates.pose(.idle)
    }
}
#endif
