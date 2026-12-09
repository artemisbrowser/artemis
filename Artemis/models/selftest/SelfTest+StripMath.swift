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
    static func testStripMath() {
        typealias L = StripLayout
        func run(_ n: Int, _ viewport: CGFloat = 1000) -> L { L(items: Array(repeating: .tab, count: n), viewport: viewport) }

        let eight = run(8), nine = run(9), twenty = run(20)
        record(
            "stripmath: 8 and 9 tabs share the strip without scrolling",
            !eight.overflows && !nine.overflows && eight.tabWidth > nine.tabWidth && nine.tabWidth >= L.minTab
                && eight.frames[0].x == 0 && eight.hidden(at: 0) == (0, 0),
            "8 → \(eight.tabWidth), 9 → \(nine.tabWidth)")
        record(
            "stripmath: 20 tabs stop at the minimum width, scroll, and hide 11",
            twenty.overflows && twenty.tabWidth == L.minTab && twenty.hidden(at: 0) == (0, 11),
            "width \(twenty.tabWidth) hidden \(twenty.hidden(at: 0))")
        let wide = L(items: Array(repeating: .tab, count: 2), viewport: 1000)
        record("stripmath: few tabs split the whole strip", wide.tabWidth == (1000 - L.gap) / 2, "\(wide.tabWidth)")
        for n in [50, 200] {
            let layout = run(n)
            let end = layout.clamped(.infinity)
            let counts = [0, end / 2, end].map { layout.visible(at: $0).count }
            record(
                "stripmath: \(n) tabs keep at most 11 on screen at any scroll",
                counts.allSatisfy { $0 > 0 && $0 <= 11 } && layout.visible(at: end).upperBound == n
                    && end == layout.contentWidth - 1000,
                "visible \(counts), end \(end)")
        }
        record(
            "stripmath: an overflowing run keeps the edge insets clear; a fitting one starts flush",
            twenty.frames[0].x == L.edgeInset
                && twenty.contentWidth - (twenty.frames[19].x + twenty.frames[19].width) == L.edgeInset
                && !nine.overflows && nine.frames[0].x == 0,
            "first \(twenty.frames[0].x) content \(twenty.contentWidth)")

        let mixed = L(items: [.tab, .split, .fixed(80)], viewport: 1000)
        record(
            "stripmath: a split is 1.5 tabs wide and a chip keeps its width",
            mixed.frames[1].width == mixed.tabWidth * L.splitWidthFactor && mixed.frames[2].width == 80
                && mixed.index(at: mixed.frames[1].x - L.gap / 2, offset: 0) == nil,
            "\(mixed.frames)")

        let fifty = run(50)
        let reveal = fifty.offset(revealing: 30, from: 0)
        let target = fifty.frames[30], before = fifty.frames[29], after = fifty.frames[31]
        record(
            "stripmath: revealing a tab shows it whole with half of each neighbour, clear of the fades",
            target.x - before.width / 2 - L.gap - L.edgeInset >= reveal - 0.5
                && after.x + after.width / 2 + L.edgeInset <= reveal + 1000 + 0.5
                && fifty.offset(revealing: 3, from: 0) == 0 && fifty.offset(revealing: 49, from: 0) == fifty.clamped(.infinity),
            "offset \(reveal)")

        // ✕ is 12pt in from a tab's trailing edge
        func burst(from offset: CGFloat, at index: Int, closes: Int) -> [Int] {
            var ids = Array(0..<20), layout = run(20), offset = layout.clamped(offset), hit: [Int] = []
            let pointer = layout.frames[index].x + layout.frames[index].width - 12 - offset
            for _ in 0..<closes {
                guard let i = layout.index(at: pointer, offset: offset) else { return hit + [-1] }
                hit.append(ids[i])
                ids.remove(at: i)
                layout = L(items: Array(repeating: .tab, count: ids.count), viewport: 1000, frozen: layout)
                offset = layout.clamped(offset)
            }
            return hit
        }
        let middle = burst(from: 300, at: 6, closes: 5)
        record("stripmath: ✕ under a still pointer closes the next tab each time", middle == [6, 7, 8, 9, 10], "\(middle)")
        let tail = burst(from: .infinity, at: 19, closes: 4)
        record(
            "stripmath: at the end of a scrolled run the run stays right-anchored, so ✕ closes earlier tabs",
            tail == [19, 18, 17, 16], "\(tail)")
    }

    /// a file there holds the bar on screen for an outside capture
    static let tabBarShotHold = URL.homeDirectory.appending(path: ".cache/artemis/htabs/hold-shot")

    static let demoDir = URL.homeDirectory.appending(path: ".cache/artemis/htabs/demo")
}
#endif
