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
    /// the traffic lights, planted in the sidebar: AppKit's buttons live in `TrafficLightMount`,
    /// so their window position sampled mid-animation must sweep on the same frames as the sidebar
    static func testTrafficLightsInSidebar(manager: TabManager) async {
        // park the pointer: the peeking sidebar refuses to dismiss while
        // hovered, and hover state changes the mount's behaviour
        if let screen = NSScreen.main {
            CGWarpMouseCursorPosition(
                CGPoint(x: screen.frame.maxX - 4, y: screen.frame.maxY - 4))
        }
        manager.isSidebarCollapsed = false
        try? await Task.sleep(for: .milliseconds(900))

        guard let window = mainWindow() else { return record("lights: window and close button exist", false) }
        await settle { sidebarLights(window).count == 3 }
        guard let mount = lightMount(window), mount.buttons.count == 3, mount.windowButtons.count == 3 else {
            return record("lights: window and close button exist", false)
        }
        let lights = mount.buttons
        let own = mount.windowButtons
        let close = lights[0]
        record("lights: window and close button exist", true)
        record(
            "lights: the sidebar holds AppKit's buttons for this window, its own set hidden",
            lightsMounted(window) && zip(lights, own).allSatisfy { type(of: $0) == type(of: $1) }
                && lights.allSatisfy { $0.target === window && !$0.isHidden },
            "\(lights.map { String(describing: type(of: $0)) }) own hidden \(own.map(\.isHidden)) "
                + "shown \(lights.map { !$0.isHidden })")
        record(
            "lights: accessibility names the sidebar's buttons",
            window.accessibilityCloseButton() as? NSButton === lights[0]
                && window.accessibilityMinimizeButton() as? NSButton === lights[1]
                && window.accessibilityZoomButton() as? NSButton === lights[2]
                && window.accessibilityFullScreenButton() as? NSButton === lights[2])
        var ancestor = close.superview
        var insideHosting = false
        while let view = ancestor {
            if String(describing: type(of: view)).contains("Hosting") { insideHosting = true }
            ancestor = view.superview
        }
        record("lights: mount is inside the SwiftUI hierarchy", insideHosting)

        // a window's last SwiftUI update runs inside its dealloc, where a weak reference to it aborts
        weak var second: NSWindow?
        if let opened = await Scripting.openWindow(incognito: false) {
            second = BrowserWindows.shared.window(of: opened)
        }
        var mounted = false
        await settle {
            mounted = second.map(lightsMounted) ?? false
            return mounted
        }
        second?.close()
        await settle(.seconds(5)) { second == nil }
        record(
            "lights: a second window mounts its own, and closing it frees the window",
            mounted && second == nil, "mounted=\(mounted) freed=\(second == nil)")
        becomeKey(window)

        // fullscreen's titlebar shows the window's own set, hidden again from the exit on;
        // the notifications stand in for a real fullscreen; each will needs its did, or the
        // window's content stops taking events for every group after
        let center = NotificationCenter.default
        center.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        let entering = own.allSatisfy { !$0.isHidden } && sidebarLights(window).count == 3
        center.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        center.post(name: NSWindow.willExitFullScreenNotification, object: window)
        center.post(name: NSWindow.didExitFullScreenNotification, object: window)
        record(
            "lights: fullscreen shows the window's own set, and hides it again from the exit",
            entering && own.allSatisfy(\.isHidden) && sidebarLights(window).count == 3,
            "shown entering \(entering), hidden after \(own.map(\.isHidden))")
        let gap = lights[1].frame.minX - close.frame.maxX
        record("lights: buttons sit 9pt apart", abs(gap - 9) < 0.5, "gap=\(String(format: "%.1f", gap))pt")

        // everything below reads rendered pixels and animated positions, which macOS gives
        // only to a key window
        guard window.isKeyWindow else {
            note(
                "lights: skipped the hover and sweep checks — the browser window "
                    + "wasn't key, so macOS renders the buttons inactive and doesn't "
                    + "animate a background app. Run the suite without touching the machine.")
            return
        }

        // hover glyphs: drive the mount's group-hover path and read the rendered
        // pixels — the ×/−/⤢ glyph adds dark pixels inside the button circle, so
        // hovering must raise the count and un-hovering must restore it
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            note("lights: skipped the hover glyph check — Increase Contrast redraws the buttons")
        } else {
            func darkPixels() -> Int {
                guard let rep = close.bitmapImageRepForCachingDisplay(in: close.bounds)
                else { return -1 }
                close.cacheDisplay(in: close.bounds, to: rep)
                var count = 0
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide {
                        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                            color.alphaComponent > 0.5
                        else { continue }
                        let luma = 0.3 * color.redComponent + 0.6 * color.greenComponent
                            + 0.1 * color.blueComponent
                        if luma < 0.35 { count += 1 }
                    }
                }
                return count
            }
            mount.setMouseInside(false)
            try? await Task.sleep(for: .milliseconds(150))
            let plain = darkPixels()
            mount.setMouseInside(true)
            try? await Task.sleep(for: .milliseconds(150))
            let hovered = darkPixels()
            mount.setMouseInside(false)
            try? await Task.sleep(for: .milliseconds(150))
            let restored = darkPixels()
            record(
                "lights: hover shows the glyphs",
                hovered > plain + 20, "plain=\(plain) hovered=\(hovered)")
            record(
                "lights: un-hover hides them again",
                abs(restored - plain) <= max(10, plain / 5),
                "restored=\(restored) vs plain=\(plain)")
        }

        // the sidebar slides by its layer, so the drawn position adds the layers' translation to the frame's
        func closeWindowX() -> CGFloat {
            guard let button = sidebarLights(window).first else { return 0 }
            let slide = sequence(first: button as NSView, next: \.superview)
                .reduce(0) { $0 + ($1.layer?.affineTransform().tx ?? 0) }
            return button.convert(NSPoint.zero, to: nil).x + slide
        }
        // wait for the expanded rest position: the app may have been left collapsed, and the
        // pin-in animation can lag a busy main thread
        var restX = closeWindowX()
        var lastSample = CGFloat.greatestFiniteMagnitude
        for _ in 0..<80 {
            restX = closeWindowX()
            if restX > 0, abs(restX - lastSample) < 0.5 { break }
            lastSample = restX
            try? await Task.sleep(for: .milliseconds(50))
        }
        record(
            "lights: resting at the traditional inset",
            restX > 10 && restX < 15, "x=\(String(format: "%.1f", restX))")

        // collapse → handover to the peek → dismissal slides the sidebar (and
        // the buttons IN it) off. sample the real button's position through it
        manager.isSidebarCollapsed = true
        var sweep: Set<Int> = []
        var offscreen = false
        for _ in 0..<400 {  // up to ~6.5s, sampling fast enough to catch frames
            let x = closeWindowX()
            if x < restX - 1 { sweep.insert(Int(x)) }
            if x < -20 { offscreen = true; break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        // the dismissal uses the user-tuned reveal spring (0.2s by default), so
        // 16ms polling catches 1–2 mid-flight frames at best — informational
        // only; the slower pin-in below is the per-frame proof
        note("dismissal sweep: \(sweep.count) mid-flight samples (fast spring, sampling-limited)")
        record("lights: end fully off screen when hidden", offscreen)
        record("lights: collapsed, the window's own set stays hidden", own.allSatisfy(\.isHidden))

        // pin back in: same sweep, other direction, landing exactly at rest
        manager.isSidebarCollapsed = false
        var returnSweep: Set<Int> = []
        for _ in 0..<200 {
            let x = closeWindowX()
            if x < restX - 1 { returnSweep.insert(Int(x)) }
            try? await Task.sleep(for: .milliseconds(16))
            if abs(closeWindowX() - restX) < 0.5, returnSweep.count > 3 { break }
        }
        try? await Task.sleep(for: .milliseconds(800))
        record(
            "lights: sweep back in on the way home",
            returnSweep.count >= 6, "\(returnSweep.count) distinct positions")
        record(
            "lights: land exactly at rest",
            abs(closeWindowX() - restX) < 0.5,
            "x=\(String(format: "%.1f", closeWindowX())) vs rest \(String(format: "%.1f", restX))")
    }

    // MARK: - Views
}
#endif
