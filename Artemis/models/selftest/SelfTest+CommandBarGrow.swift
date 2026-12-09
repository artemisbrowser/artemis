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
    /// the ⌘T bar's Core Animation grow follows `Motion.popSpring` about the overlay's
    /// top centre, takes clicks only on the bar, and unmounts once faded
    static func testCommandBarGrow(manager: TabManager) async {
        func barHost(in view: NSView) -> CommandBarHost? {
            view as? CommandBarHost ?? view.subviews.lazy.compactMap { barHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager),
            let host = window.contentView.flatMap({ barHost(in: $0) }), let layer = host.layer
        else { return record("command bar grow: the window and the bar's host are up", false) }
        let shown = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        defer { UserDefaults.standard.set(shown, forKey: BrowserToolbar.shownKey) }
        manager.isCommandBarVisible = false
        becomeKey(window)
        await settle { host.isHidden }
        try? await Task.sleep(for: .milliseconds(300))

        let spring = Motion.popSpring
        /// worst gap from the spring, in opacity and in scale, and the top edge's worst drift in points
        func sample(to target: Double) async -> (opacity: Double, scale: Double, top: Double, frames: Int) {
            await settle(.seconds(1)) { layer.animation(forKey: "opacity") != nil }
            // uncommitted, the presentation shows the model
            CATransaction.flush()
            guard let began = layer.animation(forKey: "opacity")?.beginTime else { return (1, 1, 1, 0) }
            let flipped = host.superview?.isFlipped ?? false
            let model = layer.frame
            let top = flipped ? model.minY : model.maxY
            var worst = (opacity: 0.0, scale: 0.0, top: 0.0, frames: 0)
            while let presented = layer.presentation(), layer.animation(forKey: "opacity") != nil {
                let t = layer.convertTime(CACurrentMediaTime(), from: nil) - began
                guard t < spring.settlingDuration else { break }
                // the presentation layer is drawn for the coming frame, up to one frame from now
                func gap(_ value: Double, _ map: (Double) -> Double) -> Double {
                    stride(from: -1.0 / 60, through: 1.0 / 60, by: 1.0 / 960).map { dt in
                        let p = spring.value(target: 1.0, initialVelocity: 0, time: max(t + dt, 0))
                        return abs(value - map(target == 1 ? p : 1 - p))
                    }.min() ?? 1
                }
                let frame = presented.frame
                worst.opacity = max(worst.opacity, gap(Double(presented.opacity)) { $0 })
                worst.scale = max(worst.scale, gap(Double(presented.transform.m11)) { 0.97 + 0.03 * $0 })
                worst.top = max(worst.top, abs(Double((flipped ? frame.minY : frame.maxY) - top)))
                worst.top = max(worst.top, abs(Double(frame.midX - model.midX)))
                worst.frames += 1
                try? await Task.sleep(for: .milliseconds(8))
            }
            return worst
        }

        manager.openNewTabBar()
        let grow = await sample(to: 1)
        await settle { layer.animationKeys() == nil }
        record(
            "command bar grow: opacity and scale follow Motion.popSpring about the top centre",
            grow.frames >= 10 && grow.opacity < 0.02 && grow.scale < 0.001 && grow.top < 0.5,
            "frames \(grow.frames), worst opacity \(grow.opacity), scale \(grow.scale), anchor drift \(grow.top) pt")
        await settle { window.firstResponder is NSTextView }
        let field = window.firstResponder as? NSTextView
        let spot = field.map { $0.convert($0.visibleRect, to: nil) }.map { NSPoint(x: $0.minX + 4, y: $0.midY) } ?? .zero
        let corner = NSPoint(x: 40, y: 40)
        // SwiftUI's host takes a press on its field itself and hands it on
        let onBar = window.contentView?.hitTest(spot).map { $0 === host || $0.isDescendant(of: host) } == true
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "command bar grow: the bar holds the keyboard and takes clicks only on itself",
            field?.isDescendant(of: host) == true && onBar && manager.isCommandBarVisible
                && window.firstResponder === field
                && window.contentView?.hitTest(corner)?.isDescendant(of: host) != true,
            "on bar \(onBar), visible \(manager.isCommandBarVisible), "
                + "responder \(String(describing: window.firstResponder.map { type(of: $0) })), "
                + "corner \(String(describing: window.contentView?.hitTest(corner).map { type(of: $0) }))")

        manager.isCommandBarVisible = false
        let shrink = await sample(to: 0)
        await settle { host.isHidden }
        record(
            "command bar grow: closing shrinks it back on the same spring, then unmounts it",
            shrink.frames >= 10 && shrink.opacity < 0.02 && shrink.scale < 0.001 && shrink.top < 0.5
                && host.isHidden && layer.animationKeys() == nil
                && window.contentView?.hitTest(spot)?.isDescendant(of: host) != true,
            "frames \(shrink.frames), worst opacity \(shrink.opacity), scale \(shrink.scale), "
                + "anchor drift \(shrink.top) pt, hidden \(host.isHidden)")

        // reversed mid-grow, it carries on from where it was: no step outruns the spring's top speed,
        // give or take the frame the presentation runs ahead
        manager.openNewTabBar()
        await settle(.seconds(1)) { layer.animation(forKey: "opacity") != nil }
        CATransaction.flush()
        let pace = stride(from: 0, through: spring.settlingDuration, by: 0.001)
            .map { abs(spring.velocity(target: 1.0, initialVelocity: 0, time: $0)) }.max() ?? 0
        var trace: [(time: Double, opacity: Double)] = []
        var closed = false
        while trace.count < 200, !(closed && host.isHidden) {
            let opacity = Double(layer.presentation()?.opacity ?? 0)
            trace.append((CACurrentMediaTime(), opacity))
            if !closed, opacity > 0.35 {
                closed = true
                manager.isCommandBarVisible = false
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        let leap = zip(trace, trace.dropFirst()).map { abs($1.opacity - $0.opacity) - pace * ($1.time - $0.time + 1.0 / 60) }.max() ?? 1
        await settle { host.isHidden }
        record(
            "command bar grow: a close mid-grow turns back without a jump",
            closed && leap < 0.02 && (trace.map(\.opacity).max() ?? 1) < 0.99 && host.isHidden,
            "largest step past the pace \(leap), peak \(trace.map(\.opacity).max() ?? 0), samples \(trace.count)")

        // drawn under the Peek, as an overlay above it in the window
        manager.peek(URL(string: "about:blank")!)
        await settle { manager.peekTab?.webView.window === window }
        try? await Task.sleep(for: .milliseconds(500))
        manager.openNewTabBar()
        await settle { window.firstResponder is NSTextView && host.layer?.animationKeys() == nil }
        if let peek = manager.peekTab?.webView, let bar = window.firstResponder as? NSTextView,
            bar.isDescendant(of: host)
        {
            let rect = bar.convert(bar.visibleRect, to: nil)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            let underPeek = peek.convert(peek.bounds, to: nil).contains(point)
            if underPeek {
                record(
                    "command bar grow: the Peek stays above the bar",
                    window.contentView?.hitTest(point)?.isDescendant(of: host) == false)
            } else {
                note("command bar grow: skipped the Peek order check — the Peek doesn't cover the bar")
            }
        } else {
            note("command bar grow: skipped the Peek order check — the bar or the Peek wasn't up")
        }
        manager.isCommandBarVisible = false
        manager.closePeek()
        await settle { host.isHidden }
    }
}
#endif
