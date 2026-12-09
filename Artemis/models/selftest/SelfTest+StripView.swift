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
    static func testStripView(manager: TabManager) async {
        WindowChrome.offersTop = true
        defer { WindowChrome.offersTop = false }
        let home = manager.currentSpace
        let space = manager.createSpace(
            name: "Strip SelfTest", icon: "rectangle.split.3x1", appearance: SpacePreset.all[1].appearance,
            profileID: manager.currentProfile.id)
        defer {
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
        }
        let tabs = (0..<200).map { BrowserTab(restoring: URL(string: "https://strip-\($0).selftest.example/")!, pinned: false) }
        space.tabs += tabs
        space.normalizeTree()
        manager.selectSpace(space, animatePosition: false)
        manager.selectedTabID = tabs[0].id

        let strip = StripView(manager: manager)
        strip.frame = CGRect(x: 0, y: 0, width: 1000, height: 36)
        strip.needsLayout = true
        strip.layoutSubtreeIfNeeded()
        let first = (cells: strip.cellCount, views: strip.subviews.count, visible: strip.placement.visible(at: strip.offset).count)
        record(
            "stripview: 200 tabs build only the cells on screen",
            first.cells == first.visible && first.views <= first.visible + 2 && first.visible <= 11,
            "cells \(first.cells) subviews \(first.views) visible \(first.visible)")

        let ends = strip.subviews.compactMap { $0 as? StripCell }.sorted { $0.frame.minX < $1.frame.minX }
        record(
            "stripview: cells fade only at an end with more tabs past it",
            ends.dropLast().allSatisfy { ($0.layer?.mask != nil) == (strip.offset > 0 && $0.frame.minX < 24) }
                && ends.last?.layer?.mask != nil,
            "offset \(strip.offset) masked \(ends.map { $0.layer?.mask != nil })")

        if let folder = manager.newFolder(in: .section(.today), at: 0) {
            await settle { strip.subviews.contains { ($0 as? StripCell)?.accessibilityLabel() == folder.name } }
            strip.beginRename(folder)
            let field = strip.subviews.compactMap { $0 as? NSTextField }.first
            field?.stringValue = "Renamed"
            if let field { strip.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field)) }
            record(
                "stripview: a folder chip renames in place",
                field != nil && folder.name == "Renamed" && !strip.subviews.contains { $0 is NSTextField },
                "field \(field != nil) name \(folder.name) row \(space.rows(in: .today).firstIndex { $0.id == "folder-\(folder.id)" } as Any) cells \(strip.cellCount) labels \(strip.subviews.compactMap { ($0 as? StripCell)?.accessibilityLabel() }.prefix(3))")
            manager.closeFolder(folder)
            await settle { strip.placement.frames.count == tabs.count }
        }
        if let tab = space.rows(in: .today).first?.tabs.first {
            strip.beginRename(tab)
            let field = strip.subviews.compactMap { $0 as? NSTextField }.first
            field?.stringValue = "Named"
            if let field { strip.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field)) }
            await settle { strip.subviews.contains { ($0 as? StripCell)?.accessibilityLabel() == "Named" } }
            record(
                "stripview: a tab chip renames in place",
                field != nil && tab.customName == "Named" && !strip.subviews.contains { $0 is NSTextField }
                    && strip.subviews.contains { ($0 as? StripCell)?.accessibilityLabel() == "Named" },
                "field \(field != nil) name \(String(describing: tab.customName))")
            manager.rename(tab, to: nil)
        }

        manager.selectedTabID = tabs[150].id
        await settle { strip.subviews.contains { ($0 as? StripCell)?.isSelected == true } }
        let cell = strip.subviews.compactMap { $0 as? StripCell }.first { $0.isSelected }
        let glass = strip.subviews.first { $0 is NSGlassEffectView }
        record(
            "stripview: selecting an off-screen tab scrolls it in, reuses cells, and moves the glass to it",
            cell != nil && strip.cellCount <= 11 && strip.subviews.count <= strip.cellCount + 2
                && glass?.isHidden == false && cell.map { glass!.frame.minX == $0.frame.minX && strip.bounds.contains($0.frame) } == true,
            "cells \(strip.cellCount) cell \(cell?.frame ?? .null) glass \(glass?.frame ?? .null)")

        let before = strip.placement.frames.count
        strip.close(tabs[150])
        await settle { strip.placement.frames.count == before - 1 }
        record(
            "stripview: a close from the strip holds the tab width until the pointer leaves",
            !space.tabs.contains { $0 === tabs[150] } && strip.placement.tabWidth == StripLayout.minTab
                && strip.placement.frames.count == before - 1,
            "width \(strip.placement.tabWidth) items \(strip.placement.frames.count)")
    }
}
#endif
