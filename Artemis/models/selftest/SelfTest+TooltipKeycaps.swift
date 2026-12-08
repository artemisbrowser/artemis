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
    /// a tooltip's keycaps watch the keyboard only while it shows a shortcut
    static func testTooltipKeycaps(manager: TabManager) async {
        let state = manager.tooltipState
        let window = BrowserWindows.shared.window(of: manager)?.windowNumber ?? 0
        func tip(_ keys: [String]) -> TooltipState.Active {
            TooltipState.Active(
                id: UUID(), text: "tip", keys: keys, anchor: .zero, cursor: .zero, style: .cursor, windowNumber: window)
        }
        let before = TooltipState.keycapMonitors
        let plain = tip([])
        state.show(plain)
        try? await Task.sleep(for: .milliseconds(300))
        let shown = state.active?.id == plain.id
        let withoutKeys = TooltipState.keycapMonitors - before
        var keyed = tip(["⌘", "S"])
        state.show(keyed)
        await settle { TooltipState.keycapMonitors > before }
        let withKeys = TooltipState.keycapMonitors - before
        keyed.keys = []
        state.show(keyed)
        await settle { TooltipState.keycapMonitors == before }
        let afterLosingKeys = TooltipState.keycapMonitors - before
        state.hideNow(id: keyed.id)
        record("tooltips: a control that goes with its bubble up ends the instant-show period", !state.warm && state.active == nil)
        record(
            "tooltip: a tooltip without a shortcut watches no keys, one with a shortcut does",
            shown && withoutKeys == 0 && withKeys > 0, "shown \(shown), without \(withoutKeys), with \(withKeys)")
        record(
            "tooltip: and one whose shortcut goes stops watching",
            withKeys > 0 && afterLosingKeys == 0, "\(afterLosingKeys) left")
    }
}
#endif
