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
    static func testFeatureSwitchSteady(manager: TabManager) async {
        // the pane's feature rows exist only with the Intelligence add-on
        guard Addons.shared.installed.contains(.intelligence) else { return }
        for withEngine in [false, true] {
            let name = "settings: an Intelligence feature\(withEngine ? " with a Runs on picker" : "") gains only its tag when switched on; its title, its switch and the rows below stay put"
            guard let change = await featureSwitchChange(withEngine: withEngine, manager: manager) else {
                record(name, false, "no picture")
                continue
            }
            // the title starts at the row's left edge, inside the first 60 points; one line of caption is under 20 tall
            record(
                name, change.off == change.on && change.box.minX > 60 && change.box.height < 20,
                "switch \(change.off) → \(change.on), changed \(change.box)")
        }
    }

    // MARK: - Performance
}
#endif
