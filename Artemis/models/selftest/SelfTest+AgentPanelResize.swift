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
    /// docked beside a wide page, floating over a narrow one, and ⌃⌘A in the key window only
    /// the rim beside the docked panel is its resize strip, top to bottom: a drag there resizes and never moves the window
    static func testAgentPanelResize(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let frameView = window.contentView?.superview else {
            return record("agent panel resize: the browser window is up", false)
        }
        let defaults = UserDefaults.standard
        let saved = ["agentPanelWidth", WindowChrome.edgeInsetKey, WindowChrome.sidebarOnRightKey].map { ($0, defaults.object(forKey: $0)) }
        let frame = window.frame, perform = WindowDragStrip.perform, wasActive = NSApp.isActive
        var drags = 0
        WindowDragStrip.perform = { _, _ in drags += 1 }
        defer {
            WindowDragStrip.perform = perform
            manager.endAgent()
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            window.setFrame(frame, display: true)
            // an active app hovers the sidebar's edge band open, which later window tests trip on
            if !wasActive { NSApp.deactivate() }
        }
        defaults.set(360.0, forKey: "agentPanelWidth")
        defaults.set(WindowChrome.defaultEdgeInset, forKey: WindowChrome.edgeInsetKey)
        defaults.set(false, forKey: WindowChrome.sidebarOnRightKey)
        let left = window.screen?.visibleFrame.minX ?? 0
        window.setFrame(NSRect(x: left, y: frame.minY, width: 1400, height: frame.height), display: true)
        let wide = window.frame
        manager.showAgent()
        becomeKey(window)
        try? await Task.sleep(for: .seconds(Motion.sidebarSpring.settlingDuration + 0.5))

        // window coords: the docked panel's edge, and the rim's middle just outside it
        let height = frameView.bounds.height, rim = CGFloat(WindowChrome.defaultEdgeInset)
        func width() -> Double { defaults.double(forKey: "agentPanelWidth") }
        func inRim() -> CGFloat { frameView.bounds.width - width() - rim / 2 }
        func hit(_ x: CGFloat, _ y: CGFloat) -> String { frameView.hitTest(NSPoint(x: x, y: y)).map { "\(type(of: $0))" } ?? "nothing" }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }
        func drag(at y: CGFloat, by dx: CGFloat) {
            let x = inRim()
            send(.leftMouseDown, x, y)
            for step in 1...4 { send(.leftMouseDragged, x + dx * CGFloat(step) / 4, y) }
            send(.leftMouseUp, x + dx, y)
        }
        let heights = [height - 4, height / 2, 4]
        let hits = heights.map { hit(inRim(), $0) }
        record("agent panel resize: the rim beside the panel is its resize strip, top to bottom", hits.allSatisfy { $0.contains("HandleView") }, "\(hits)")

        // a press on a window that isn't key only activates it, and frames counted off screen measure nothing
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        becomeKey(window)
        await settle(.seconds(60)) { window.isOnActiveSpace && NSApp.isActive && window.isKeyWindow }
        guard window.isOnActiveSpace, window.isKeyWindow else { return note("agent panel resize: drags skipped, the window was never in front") }
        drag(at: height / 2, by: -40)
        record(
            "agent panel resize: a drag in the rim beside the panel widens it by the pointer's travel and never moves the window",
            abs(width() - 400) < 0.5 && window.frame == wide && drags == 0, "width \(width()) frame \(window.frame) drags \(drags)")
        await settle { hit(inRim(), height - 4).contains("HandleView") }
        drag(at: height - 4, by: 30)
        record(
            "agent panel resize: at the window's top edge too",
            abs(width() - 370) < 0.5 && window.frame == wide && drags == 0, "width \(width()) frame \(window.frame) drags \(drags)")

        // timed: 3s out and back, an event per 120Hz frame, grabbed wherever this build's handle is
        defaults.set(360.0, forKey: "agentPanelWidth")
        note("agent panel resize: in front, timed drag in 2s")
        try? await Task.sleep(for: .seconds(2))
        let grab = hit(inRim(), height / 2).contains("HandleView") ? inRim() : frameView.bounds.width - width() + 3
        let counter = Bench.FrameCounter()
        var widest = width()
        counter.start(in: frameView)
        let start = CACurrentMediaTime()
        send(.leftMouseDown, grab, height / 2)
        while CACurrentMediaTime() - start < 3 {
            send(.leftMouseDragged, grab - 150 * sin(.pi * (CACurrentMediaTime() - start) / 3), height / 2)
            widest = max(widest, width())
            try? await Task.sleep(for: .milliseconds(8))
        }
        send(.leftMouseUp, grab, height / 2)
        let wall = CACurrentMediaTime() - start
        counter.stop()
        note(
            "agent panel resize: 3s drag to \(Int(widest)) wide: \(counter.frames) frames in \(String(format: "%.2f", wall))s, missed \(Int((wall * 120).rounded()) - counter.frames), window moves \(drags)")
    }

    static func testAgentPanelPlace(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("agent panel: the browser window is up", false)
        }
        let frame = window.frame, tab = manager.newTab(url: URL(string: "about:blank"), select: true)
        defer {
            manager.endAgent()
            manager.close(tab)
            window.setFrame(frame, display: true)
        }
        func pageWidth() async -> CGFloat {
            try? await Task.sleep(for: .seconds(1))
            return tab.webHost?.frame.width ?? 0
        }
        func widths() async -> (shut: CGFloat, open: CGFloat) {
            manager.endAgent()
            let shut = await pageWidth()
            manager.showAgent()
            return (shut, await pageWidth())
        }
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: max(frame.width, 1400), height: frame.height), display: true)
        let wide = await widths()
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 800, height: frame.height), display: true)
        let narrow = await widths()
        record(
            "agent panel: beside a wide page it takes its width from the page; over a narrow one it floats and the page keeps its width",
            (300...600).contains(wide.shut - wide.open) && narrow.shut == narrow.open && narrow.shut > 0,
            "wide \(wide) narrow \(narrow)")
        window.setFrame(frame, display: true)
        manager.endAgent()

        guard let other = await Scripting.openWindow(incognito: false), let otherWindow = BrowserWindows.shared.window(of: other) else {
            return record("agent panel: a second window opens", false)
        }
        defer {
            otherWindow.close()
            becomeKey(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        await settle { NSApp.isActive && NSApp.keyWindow === window }
        func press() async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.control, .command], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                    isARepeat: false, keyCode: 0
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        // the File menu open while its space is locked: off there, and live again once unlocked
        let check = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        manager.currentSpace.requiresUnlock = true
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.mainMenu.map(AppDelegate.refresh)
        await press()
        try? await Task.sleep(for: .milliseconds(500))
        let lockedShut = !manager.isAgentPanelVisible
        manager.currentSpace.requiresUnlock = false
        OwnerUnlock.check = check
        await press()
        await settle { manager.isAgentPanelVisible && manager.isAgentFieldFocused }
        let shown = manager.isAgentPanelVisible && !other.isAgentPanelVisible
        let focused = (window.firstResponder as? NSTextView) != nil && manager.isAgentFieldFocused
        let responder = "\(window.firstResponder.map { "\(type(of: $0))" } ?? "nil") \(manager.isAgentFieldFocused) key \(window.isKeyWindow) active \(NSApp.isActive)"
        await press()
        await settle { !manager.isAgentPanelVisible }
        record(
            "agent panel: Control-Command-A shows the key window's panel with its field focused, and pressed there hides it; over a locked space it opens nothing",
            shown && focused && !manager.isAgentPanelVisible && !other.isAgentPanelVisible && lockedShut,
            "\(shown) \(focused) \(manager.isAgentPanelVisible) \(other.isAgentPanelVisible) \(responder) locked shut \(lockedShut)")
    }
}
#endif
