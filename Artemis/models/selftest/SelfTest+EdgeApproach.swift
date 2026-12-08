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
    /// the sidebar's hover area tells a pointer that came for it from one passing through
    static func testEdgeApproach() async {
        let frame = NSRect(x: 300, y: 100, width: 1000, height: 600)
        for onRight in [false, true] {
            let side = onRight ? "right" : "left"
            /// feeds depths 8 ms apart, then holds the last one for `hold`; whether any sample revealed, and the last
            func run(_ depths: [CGFloat], hold: TimeInterval = 0) -> (any: Bool, last: Bool) {
                var approach = EdgeApproach(strip: 8)
                var any = false, last = false, t = 0.0
                func feed(_ depth: CGFloat) {
                    let x = onRight ? frame.maxX - depth : frame.minX + depth
                    last = approach.reveals(
                        depth: EdgeApproach.depth(of: NSPoint(x: x, y: 400), in: frame, onRight: onRight), at: t)
                    any = any || last
                }
                for depth in depths {
                    feed(depth)
                    t += 0.008
                }
                if hold > 0, let depth = depths.last {
                    t += hold
                    feed(depth)
                }
                return (any, last)
            }
            let through = run(stride(from: -90, through: 120, by: 14).map { CGFloat($0) })
            record("edge approach (\(side)): from outside, a pass through the band and strip does not reveal", !through.any)
            let brief = run([-90, -60, -30, -22], hold: 0.1)
            let rested = run([-90, -60, -30, -22], hold: EdgeApproach.restTime)
            record(
                "edge approach (\(side)): from outside, resting in the area reveals", !brief.any && rested.last,
                "after 0.1 s \(brief.last), after \(EdgeApproach.restTime) s \(rested.last)")
            let turned = run([-90, -50, -20, 4, -4])
            record("edge approach (\(side)): from outside, turning back toward the edge reveals", turned.last)
            let flick = run([240, 150, 60, -25])
            record("edge approach (\(side)): from the window, a flick overshooting into the band reveals", flick.last)
            let slow = run([40, 30, 20, 12, 7])
            record("edge approach (\(side)): from the window, a slow approach reveals at the strip", slow.last)
            // a window flush to the screen's edge: the pointer stops on the edge, depth 0
            let flush = run([120, 60, 0, 0])
            record("edge approach (\(side)): pinned on a flush window's edge reveals", flush.last)
        }

        // a window placed against the pointer: `offset` is its sidebar edge's distance past it
        let pointer = NSEvent.mouseLocation
        func window(edgeAt offset: CGFloat) -> NSWindow {
            let onRight = WindowChrome.isSidebarOnRight
            let x = onRight ? pointer.x - offset - 800 : pointer.x + offset
            return NSWindow(
                contentRect: NSRect(x: x, y: pointer.y - 200, width: 800, height: 400),
                styleMask: .borderless, backing: .buffered, defer: true)
        }
        let near = window(edgeAt: 10), far = window(edgeAt: 5000)
        EdgeOverhang.asked = []
        _ = EdgeOverhang.contains(near)
        _ = EdgeOverhang.contains(far)
        record(
            "edge overhang: only a pointer within the band asks WindowServer what lies under it",
            EdgeOverhang.asked == [ObjectIdentifier(near)])
        let inside = window(edgeAt: -10)
        let watches = [far, inside].map { window in
            let watch = EdgeOverhang.Watch()
            window.contentView?.addSubview(watch)
            return watch
        }
        EdgeOverhang.asked = []
        let active = NSApp.isActive
        if let move = NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        {
            NSApp.postEvent(move, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(200))
        record(
            "edge overhang: a move far from a window's edge asks WindowServer nothing about it",
            !EdgeOverhang.asked.contains(ObjectIdentifier(far)))
        if active {
            record(
                "edge overhang: a move inside a window still checks what lies under it",
                EdgeOverhang.asked.contains(ObjectIdentifier(inside)))
        } else {
            note("edge overhang: the lab app wasn't active, so the inside-a-window move check was skipped")
        }
        watches.forEach { $0.removeFromSuperview() }
    }

    // MARK: - Traffic lights
}
#endif
