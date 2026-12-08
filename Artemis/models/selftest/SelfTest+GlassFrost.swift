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
    /// the sidebar's ink and accent move with the backdrop, not after it: the blend is
    /// pinned to `backdropPosition` at the ends and the middle, and the ink ramp is continuous
    /// a glass space's two frost sliders reach the effect views that paint them: 0 leaves the
    /// window see-through, 1 frosts it, and each slider drives only its own region
    static func testGlassFrost(manager: TabManager) async {
        let legacy = try? JSONDecoder().decode(
            SpaceAppearance.self, from: Data(#"{"fill":"glass","glassBlur":0.3}"#.utf8))
        record(
            "glass frost: a glass space saved before the sidebar slider keeps its frost on both, at full brightness",
            legacy?.backgroundFrost == 0.3 && legacy?.sidebarFrost == 0.3 && legacy?.glassBrightness == 1,
            "background \(legacy?.backgroundFrost ?? -1) sidebar \(legacy?.sidebarFrost ?? -1) "
                + "brightness \(legacy?.glassBrightness ?? -1)")
        var split = SpaceAppearance(fill: .glass)
        split.backgroundFrost = 0.2
        split.sidebarFrost = 0.9
        split.glassBrightness = 0.25
        let decoded = (try? JSONEncoder().encode(split)).flatMap {
            try? JSONDecoder().decode(SpaceAppearance.self, from: $0)
        }
        record("glass frost: the two levels and the brightness round-trip separately", decoded == split)

        guard let window = BrowserWindows.shared.window(of: manager) ?? mainWindow(),
            let content = window.contentView
        else { return record("glass frost: the suite has a browser window", false) }
        let space = manager.currentSpace
        let original = space.appearance
        let wasCollapsed = manager.isSidebarCollapsed
        defer {
            manager.updateSpace(space, appearance: original)
            manager.isSidebarCollapsed = wasCollapsed
        }

        func frosts(_ blending: NSVisualEffectView.BlendingMode) -> [NSVisualEffectView] {
            func walk(_ view: NSView) -> [NSVisualEffectView] {
                [view as? NSVisualEffectView].compactMap { $0 } + view.subviews.flatMap(walk)
            }
            return walk(content).filter { $0.material == .underWindowBackground && $0.blendingMode == blending }
        }
        func width(_ view: NSVisualEffectView) -> CGFloat { view.convert(view.bounds, to: nil).width }
        /// the window backdrop's regions, widest (the background) first
        func backdrop() -> [NSVisualEffectView] { frosts(.behindWindow).sorted { width($0) > width($1) } }
        func describe(_ views: [NSVisualEffectView]) -> String {
            views.map { "\(Int(width($0)))pt@\(String(format: "%.2f", $0.alphaValue))" }.joined(separator: " ")
        }
        func wear(sidebar: Double, background: Double, collapsed: Bool) async {
            var glass = SpaceAppearance(fill: .glass)
            glass.sidebarFrost = sidebar
            glass.backgroundFrost = background
            manager.isSidebarCollapsed = collapsed
            manager.updateSpace(space, appearance: glass)
            try? await Task.sleep(for: .milliseconds(900))
        }

        await wear(sidebar: 0, background: 0, collapsed: false)
        let clear = backdrop()
        record(
            "glass frost: at 0 the window is see-through and the backdrop paints no frost",
            !window.isOpaque && window.backgroundColor.alphaComponent == 0
                && clear.count == 2 && clear.allSatisfy { $0.alphaValue == 0 },
            "opaque \(window.isOpaque), regions \(describe(clear))")

        func lenses() -> [NSView] {
            func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
            return walk(content).filter { $0.identifier == GlassLens.sidebar }
        }
        await wear(sidebar: 0, background: 1, collapsed: false)
        let onGlass = backdrop()
        let lens = lenses().first.map { $0.convert($0.bounds, to: nil) }
        record(
            "glass frost: a clear pinned sidebar sits on the frosted background as glass on glass",
            onGlass.count == 2
                && abs(onGlass[0].alphaValue - Frost.fullBlur) < 0.001 && width(onGlass[0]) >= content.frame.width - 1
                && onGlass[1].alphaValue == 0 && width(onGlass[1]) > 100
                && lens.map { abs($0.width - width(onGlass[1])) < 1 && $0.minX < 1 } == true,
            "regions \(describe(onGlass)), lens \(lens.map { "\($0)" } ?? "none")")

        await wear(sidebar: 1, background: 0, collapsed: false)
        let pinned = backdrop()
        let strip = pinned.first { $0.alphaValue > 0 }
        record(
            "glass frost: the pinned sidebar frosts on its own over a clear background",
            pinned.count == 2 && pinned[0].alphaValue == 0
                && strip.map { width($0) > 100 && $0.convert($0.bounds, to: nil).minX < 1 } == true,
            "regions \(describe(pinned))")

        // the floating sidebar's host only renders on screen: peek it
        await wear(sidebar: 0, background: 1, collapsed: true)
        manager.sidebarPeekRequest += 1
        func peeking() -> Bool { frosts(.withinWindow).contains { $0.convert($0.bounds, to: nil).minX > -40 } }
        await settle { peeking() }
        try? await Task.sleep(for: .milliseconds(500))
        let floatingClear = frosts(.withinWindow)
        let clearOK = !floatingClear.isEmpty && floatingClear.allSatisfy { $0.alphaValue == 0 }
        let clearSeen = describe(floatingClear)
        var frosted = SpaceAppearance(fill: .glass)
        frosted.sidebarFrost = 1
        frosted.backgroundFrost = 0
        manager.updateSpace(space, appearance: frosted)
        try? await Task.sleep(for: .milliseconds(500))
        let floatingFrosted = frosts(.withinWindow)
        let windowBehind = backdrop()
        let lensWhileFloating = lenses().count
        let peeked = peeking()
        record(
            "glass frost: the floating sidebar follows the sidebar slider, the window the background one",
            peeked && clearOK
                && !floatingFrosted.isEmpty
                && floatingFrosted.allSatisfy { abs($0.alphaValue - Frost.fullBlur) < 0.001 }
                && windowBehind.allSatisfy { $0.alphaValue == 0 || width($0) < 1 } && lensWhileFloating == 0,
            "peeked \(peeked), floating at 0 \(clearSeen), at 1 \(describe(floatingFrosted)), "
                + "window \(describe(windowBehind)), pinned lens \(lensWhileFloating)")
    }
}
#endif
