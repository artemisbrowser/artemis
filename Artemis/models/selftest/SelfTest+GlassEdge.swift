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
    static func testGlassEdge(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) ?? mainWindow(),
            let content = window.contentView
        else { return record("glass edge: the suite has a browser window", false) }
        let space = manager.currentSpace
        let original = space.appearance
        let wasCollapsed = manager.isSidebarCollapsed
        defer {
            manager.updateSpace(space, appearance: original)
            manager.isSidebarCollapsed = wasCollapsed
        }

        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func edges() -> [NSView] { all(content).filter { $0.identifier == GlassLens.window } }
        func wear(_ frost: Double) async {
            var glass = SpaceAppearance(fill: .glass)
            glass.backgroundFrost = frost
            glass.sidebarFrost = frost
            manager.updateSpace(space, appearance: glass)
            try? await Task.sleep(for: .milliseconds(900))
        }

        for frost in [0.0, 1.0] {
            await wear(frost)
            let found = edges()
            let glass = found.first as? NSGlassEffectView
            let frame = glass.map { $0.convert($0.bounds, to: nil) } ?? .zero
            record(
                "glass edge: at frost \(frost) the window edge is one clear glass at the window's radius",
                found.count == 1 && glass?.style == .clear
                    && glass.map { Double($0.cornerRadius) } == WindowChrome.outerWindowRadius
                    && abs(frame.width - content.frame.width) < 1 && abs(frame.height - content.frame.height) < 1,
                "count \(found.count), glass \(glass != nil), style \(glass?.style.rawValue ?? -1), "
                    + "radius \(glass?.cornerRadius ?? -1), frame \(frame.size) in \(content.frame.size)")
        }

        func frosts(_ blending: NSVisualEffectView.BlendingMode) -> [Frost.FrostView] {
            all(content).compactMap { $0 as? Frost.FrostView }.filter { $0.blur.blendingMode == blending }
                .sorted { $0.convert($0.bounds, to: nil).width > $1.convert($1.bounds, to: nil).width }
        }
        func look(_ view: Frost.FrostView?) -> (blur: Double, sheen: Double, scrim: Double)? {
            view.map {
                let scrim = $0.scrim.layer?.backgroundColor?.alpha ?? -1
                return (Double($0.blur.alphaValue), Double($0.sheen.alphaValue), Double(scrim))
            }
        }
        // the collapsed sidebar's overlay keeps its frost mounted while hidden
        manager.isSidebarCollapsed = true
        for frost in [0.0, 0.5, 1.0] {
            await wear(frost)
            let background = look(frosts(.behindWindow).first)
            let sidebar = look(frosts(.withinWindow).first)
            let expected = (blur: Frost.fullBlur * frost.squareRoot(), sheen: frost, scrim: Frost.fullScrim * frost)
            func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } == true }
            record(
                "glass edge: at frost \(frost) the background and the floating sidebar frost alike",
                [background, sidebar].allSatisfy {
                    near($0?.blur, expected.blur) && near($0?.sheen, expected.sheen) && near($0?.scrim, expected.scrim)
                },
                "background \(background.map { "\($0)" } ?? "none"), sidebar \(sidebar.map { "\($0)" } ?? "none"), "
                    + "expected \(expected)")
        }

        manager.updateSpace(space, appearance: SpaceAppearance(fill: .solid, colors: [RGBA(0.2, 0.3, 0.5)]))
        try? await Task.sleep(for: .milliseconds(900))
        record("glass edge: a colour space has no window glass edge", edges().isEmpty, "found \(edges().count)")
    }
}
#endif
