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
    /// Moving one pane out of a split, or back into its own slot, touches only that pane.
    static func testSplitPaneMoves(manager: TabManager) {
        let previous = manager.selectedTabID
        let tabs = (0..<4).map { _ in manager.newTab(url: nil, select: false) }
        defer {
            for tab in tabs { manager.close(tab) }
            manager.selectedTabID = previous
        }
        guard let group = manager.createSplit(Array(tabs.prefix(3))) else {
            return record("split panes: split created", false)
        }
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let frames = { group.root.paneFrames(in: area, gap: splitPaneGap).map(\.rect) }
        let divider = group.root.dividers(in: area, gap: splitPaneGap)[0]
        group.resize(path: divider.path, boundary: divider.boundary, by: 0.1)
        manager.commitSplitLayout(group)
        let tiled = frames()
        manager.movePaneInSplit(group, tab: tabs[1], to: 1)
        record("split panes: a pane dropped back in its own slot keeps the tiling", frames() == tiled, "\(frames())")

        manager.createSplit([tabs[2], tabs[3]], anchor: tabs[3])
        let space = manager.currentSpace
        record(
            "split panes: a pane merged with another tab leaves the rest of its split",
            space.splitGroups.contains { $0.id == group.id } && group.tabIDs == [tabs[0].id, tabs[1].id],
            "\(group.leafCount) panes left")
        record(
            "split panes: and the merge is a split of its own",
            space.splitGroup(containing: tabs[3].id).map { $0.id != group.id && $0.contains(tabs[2].id) } ?? false)

        let panes = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        guard let trio = manager.createSplit(panes) else { return record("split panes: second split created", false) }
        manager.close(panes[2])
        manager.rearrangeSplit(trio, .besideLeaf(dragged: panes[0].id, target: panes[2].id, axis: .rows, before: true))
        record(
            "split panes: a drop beside a pane closed mid-drag keeps both remaining panes",
            trio.leafCount == 2 && trio.contains(panes[0].id), "\(trio.leafCount) panes")
        for tab in panes.prefix(2) { manager.close(tab) }
    }
}
#endif
