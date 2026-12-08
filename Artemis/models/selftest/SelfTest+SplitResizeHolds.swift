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
    /// A divider drag moves the panes without rewriting the tree that says which
    /// panes a split has, and its ratios land on that tree when it ends.
    static func testSplitResizeHolds(manager: TabManager) {
        let previous = manager.selectedTabID
        let panes = (0..<2).map { _ in manager.newTab(url: nil, select: false) }
        defer {
            for pane in panes { manager.close(pane) }
            manager.selectedTabID = previous
        }
        guard let group = manager.createSplit(panes) else {
            record("split resize: split created", false)
            return
        }
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let widths = { (root: SplitNode) in root.paneFrames(in: area, gap: splitPaneGap).map(\.rect.width) }
        let before = widths(group.root)
        let divider = group.root.dividers(in: area, gap: splitPaneGap)[0]
        group.resize(path: divider.path, boundary: divider.boundary, by: 0.1)
        record("split resize: the drag moves the panes", widths(group.layoutRoot) != before)
        record("split resize: the tree holds still mid-drag", widths(group.root) == before)
        manager.commitSplitLayout(group)
        record(
            "split resize: the drag's ratios land when it ends",
            group.resizingRoot == nil && widths(group.root) != before,
            "\(widths(group.root))")
    }

    static func testSplitDividerLetsGo() async {
        weak var freed: NSWindow?
        do {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(SplitDivider.Handle())
            freed = window
        }
        await settle { freed == nil }
        record("split: a divider's cursor watch lets its window go", freed == nil)
    }
}
#endif
