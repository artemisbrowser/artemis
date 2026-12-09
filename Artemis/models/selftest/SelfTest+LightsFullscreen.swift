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
    /// a real fullscreen round trip: no sampled frame of the exit shows a real button outside the
    /// sidebar's mount
    static func testLightsFullscreen() async {
        guard let window = mainWindow(), let close = lightMount(window)?.windowButtons.first else {
            return record("lights fullscreen: window and close button exist", false)
        }
        becomeKey(window)
        window.toggleFullScreen(nil)
        await settle(.seconds(5)) { window.styleMask.contains(.fullScreen) && !close.isHidden }
        try? await Task.sleep(for: .seconds(1))
        let copies = sidebarLights(window)
        record(
            "lights fullscreen: the window's own set shows in its titlebar, the sidebar's stays, minimise off",
            window.styleMask.contains(.fullScreen) && !close.isHidden && copies.count == 3 && copies[1].isEnabled == false,
            "fullscreen \(window.styleMask.contains(.fullScreen)) own hidden \(close.isHidden) "
                + "\(copies.count) in the sidebar, enabled \(copies.map(\.isEnabled))")
        // the sidebar's green button leaves fullscreen
        copies.last?.performClick(nil)
        var samples = 0
        var strays = 0
        var settledAt: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            samples += 1
            if window.styleMask.contains(.fullScreen), !close.isHidden, samples > 1 { strays += 1 }
            if !window.styleMask.contains(.fullScreen), settledAt == nil { settledAt = .now }
            if let settledAt, ContinuousClock.now - settledAt > .milliseconds(600) { break }
            try? await Task.sleep(for: .milliseconds(8))
        }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            await settle(.seconds(6)) { !window.styleMask.contains(.fullScreen) }
        }
        record(
            "lights fullscreen: the sidebar's green button leaves, showing one set throughout",
            strays == 0 && settledAt != nil && close.isHidden && sidebarLights(window).count == 3,
            "\(strays) of \(samples) samples with both sets, exited \(settledAt != nil), own hidden after \(close.isHidden)")
    }
}
#endif
