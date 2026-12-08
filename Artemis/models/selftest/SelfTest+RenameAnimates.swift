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
    /// renaming a tab animates the row: host a live row, rename the tab under it, and
    /// watch what it draws. a still row means the animation never started
    static func testRenameAnimates(manager: TabManager) async {
        let url = URL(string: "https://dust.selftest.example/page")!
        let tab = manager.newTab(url: nil, select: true)
        defer {
            TabNameStore.shared.clearGenerated(for: url)
            manager.close(tab)
        }
        await load(tab, html: "<html><title>Page title</title><body>x</body></html>")
        manager.rename(tab, to: "First Name Here")

        let hosting = NSHostingView(
            rootView: TabRow(tab: tab, isSelected: true)
                .frame(width: 220, height: 32)
                .environment(manager)
                .environment(ExtensionManager.shared)
                .environment(TooltipState()))
        hosting.frame = NSRect(x: 0, y: 0, width: 220, height: 32)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func frame() -> Data? {
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
            else { return nil }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return rep.tiffRepresentation
        }

        // let the row settle on the first name
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(50)) }
        let before = frame()

        manager.rename(tab, to: "Second Name")
        var frames: [Data] = []
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(60))
            if let shot = frame() { frames.append(shot) }
        }
        let distinct = Set(frames).count
        record(
            "rename: the row animates when a tab is renamed",
            distinct >= 3, "\(distinct) distinct frames across the flight")
        record(
            "rename: and it isn't showing the old name any more",
            frames.last != before)
    }
}
#endif
