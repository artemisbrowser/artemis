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
    /// the hosted page stays oversized while its card animates and reflows once resizing
    /// stops; if that settle never fires, the page is left the wrong size
    static func testPageResizeSettles(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        await load(tab, html: "<html><body>resize</body></html>")
        try? await Task.sleep(for: .milliseconds(700))
        guard let host = tab.webHost else {
            record("resize: has a host view", false, "no webHost")
            return
        }

        let original = host.frame
        // shrink it the way collapsing the sidebar does, in steps
        for step in 1...5 {
            host.frame = CGRect(
                x: original.minX, y: original.minY,
                width: original.width - CGFloat(step) * 20, height: original.height)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(16))
        }
        let midWidth = tab.webView.frame.width
        record(
            "resize: page stays oversized mid-animation",
            midWidth > host.bounds.width,
            "page \(Int(midWidth)) vs host \(Int(host.bounds.width))")

        try? await Task.sleep(for: .milliseconds(400))
        let settled = tab.webView.frame
        record(
            "resize: page settles to the host's size in whole points",
            settled.width == host.bounds.width.rounded(.down) && settled.height == host.bounds.height.rounded(.down),
            "page \(Int(settled.width))x\(Int(settled.height)) vs host "
                + "\(Int(host.bounds.width))x\(Int(host.bounds.height))")
        record(
            "resize: page is anchored to the top of the card",
            abs(settled.maxY - host.bounds.maxY) < 0.5,
            "page top \(Int(settled.maxY)) vs host top \(Int(host.bounds.maxY))")

        // growing the way showing the sidebar or zooming does: past the host would clamp the page's scroll
        for step in 1...5 {
            host.frame = CGRect(
                x: original.minX, y: original.minY,
                width: original.width - 100 + CGFloat(step) * 20, height: original.height + CGFloat(step) * 10)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(16))
        }
        let grown = tab.webView.frame.size
        record(
            "resize: a growing page tracks the host mid-animation, never past it",
            grown.width == host.bounds.width.rounded(.down) && grown.height == host.bounds.height.rounded(.down),
            "page \(Int(grown.width))x\(Int(grown.height)) vs host \(Int(host.bounds.width))x\(Int(host.bounds.height))")

        // a host on a half point: the page takes whole points, and covers it still while only the height shrinks
        host.frame = CGRect(
            x: original.minX, y: original.minY, width: original.width.rounded(.down) + 10.5, height: original.height + 50)
        host.layoutSubtreeIfNeeded()
        let whole = tab.webView.frame.size
        host.frame.size.height -= 30
        host.layoutSubtreeIfNeeded()
        let held = tab.webView.frame.size
        record(
            "resize: on a half-point host the page takes whole points, and keeps them while the height shrinks",
            whole.width == host.bounds.width.rounded(.down) && whole.width != host.bounds.width && held == whole,
            "host \(host.bounds.width)x\(host.bounds.height), page \(whole.width)x\(whole.height) then \(held.width)x\(held.height)")

        host.frame = original
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
    }
}
#endif
