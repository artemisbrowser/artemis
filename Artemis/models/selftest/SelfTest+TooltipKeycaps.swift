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

        // a control in a window of its own gets the floating panel
        let other = NSPanel(contentRect: CGRect(x: 40, y: 40, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.orderFront(nil)
        func floating() -> TooltipState.Active {
            TooltipState.Active(
                id: UUID(), text: "tip", keys: ["⌘", "K"], anchor: .zero, cursor: .zero, style: .cursor, windowNumber: other.windowNumber)
        }
        var counts: [Int] = []
        // twice, as the hidden bubble is drawn again by the next one
        for _ in 0..<2 {
            let tip = floating()
            state.show(tip)
            await settle { TooltipState.keycapMonitors > before }
            counts.append(TooltipState.keycapMonitors - before)
            state.hideNow(id: tip.id)
            await settle(.seconds(1)) { TooltipState.keycapMonitors == before }
            counts.append(TooltipState.keycapMonitors - before)
        }
        record("tooltip: a hidden floating one watches no keys, and the next one does again", counts == [1, 0, 1, 0], "\(counts)")
        do {
            let short = TooltipState()
            short.show(floating())
            await settle { TooltipState.keycapMonitors > before }
        }
        await settle(.seconds(1)) { TooltipState.keycapMonitors == before }
        record(
            "tooltip: a window that goes with a floating one up leaves nothing watching",
            TooltipState.keycapMonitors == before, "\(TooltipState.keycapMonitors - before) left")
        other.close()
    }
}
#endif
