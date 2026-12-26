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
    static func testSidebarMargins() {
        for (sidebar, perRow) in [(250.0, 4), (160.0, 2)] {
            let metrics = SidebarMetrics.standard
            // the widest margins a pinned sidebar gives its content
            let math = EssentialsGridMath(
                width: sidebar - Sidebar.contentInset * 2, origin: .zero, spacing: metrics.tabSpacing,
                tileHeight: metrics.essentialTileHeight, minTileWidth: metrics.essentialTileMin, inFours: false)
            record(
                "sidebar: \(perRow) favourites share a row in a \(Int(sidebar))pt sidebar",
                math.rowCounts(perRow) == [perRow] && math.rowCounts(perRow + 1).count == 2,
                "\(math.rowCounts(perRow)), then \(math.rowCounts(perRow + 1))")
        }
        func rows(_ count: Int, inFours: Bool, width: CGFloat = 440) -> [Int] {
            EssentialsGridMath(
                width: width, origin: .zero, spacing: 4, tileHeight: 40, minTileWidth: 40, inFours: inFours
            ).rowCounts(count)
        }
        record(
            "sidebar: favourites share out evenly, five to a row at most",
            rows(5, inFours: false) == [5] && rows(6, inFours: false) == [3, 3] && rows(9, inFours: false) == [5, 4])
        record(
            "sidebar: set to rows of four, favourites fill each row and the rest share the last",
            rows(5, inFours: true) == [4, 1] && rows(9, inFours: true) == [4, 4, 1] && rows(4, inFours: true, width: 130) == [2, 2],
            "\(rows(5, inFours: true)), \(rows(9, inFours: true)), narrow \(rows(4, inFours: true, width: 130))")
        for rim in [0.0, 3, 6, 10, 16] {
            for collapsed in [false, true] {
                // what the eye sees on the right: the sidebar's own margin, plus
                // whatever space the rim puts after its frame
                let contribution = Sidebar.rimContribution(rim: rim, collapsed: collapsed)
                let right = Sidebar.trailingInset(rim: rim, collapsed: collapsed) + contribution
                // equal to the leading margin — or wider, when a fat rim alone
                // already exceeds it, which is the rim being deliberately thick
                let expected = max(Sidebar.contentInset, contribution)
                record(
                    "sidebar: content is evenly inset at rim \(Int(rim))"
                        + (collapsed ? " (floating)" : " (pinned)"),
                    abs(right - expected) < 0.001,
                    "left \(Sidebar.contentInset) vs right \(right)")

                // and the panel laid out inside those margins must fit: the content width is fixed
                // and the sidebar clips, so a panel a point too wide loses every row's right edge
                for sidebarWidth in [160.0, 250, 450] {
                    let content = Sidebar.contentWidth(
                        sidebarWidth: sidebarWidth, rim: rim, collapsed: collapsed)
                    let used = content + Sidebar.contentInset
                        + Sidebar.trailingInset(rim: rim, collapsed: collapsed)
                    record(
                        "sidebar: panel fits its margins at rim \(Int(rim)), width \(Int(sidebarWidth))"
                            + (collapsed ? " (floating)" : " (pinned)"),
                        abs(used - sidebarWidth) < 0.001,
                        "content \(content) + margins = \(used), frame \(sidebarWidth)")
                }
            }
        }
    }

    /// one tab row, rendered on its own — not the whole sidebar, which would
    /// build a TrafficLightMount
    static func renderRow(tab: BrowserTab, manager: TabManager) -> Data? {
        let renderer = ImageRenderer(
            content: TabRow(tab: tab, isSelected: true)
                .frame(width: 220, height: 32)
                .environment(manager)
                .environment(ExtensionManager.shared)
                .environment(TooltipState()))
        renderer.scale = 2
        return renderer.nsImage?.tiffRepresentation
    }
}
#endif
