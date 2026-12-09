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
    }
}
#endif
