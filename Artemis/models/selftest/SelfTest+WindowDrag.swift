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
    /// The window's drag regions over a page, driven with synthesised presses through
    /// `NSApp.sendEvent` so the band's monitor meets them as it meets real ones. The
    /// window server's drag and button are stood in for: the suite checks who got the press.
    static func testWindowDrag(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("window drag: the browser window is up", false)
        }
        let defaults = UserDefaults.standard
        let rim = defaults.object(forKey: WindowChrome.edgeInsetKey)
        let toolbar = defaults.object(forKey: BrowserToolbar.shownKey)
        let perform = WindowDragStrip.perform, pressedButtons = WindowDragStrip.pressedButtons
        var drags: [NSEvent] = []
        var button = 0
        WindowDragStrip.perform = { _, event in drags.append(event) }
        WindowDragStrip.pressedButtons = { button }
        // a control-click asks for a context menu; the page refuses it, and this shuts any that opens anyway
        let menus = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
        ) { note in
            MainActor.assumeIsolated { (note.object as? NSMenu)?.cancelTracking() }
        }
        let tab = manager.newTab(select: false)
        defer {
            WindowDragStrip.perform = perform
            WindowDragStrip.pressedButtons = pressedButtons
            NotificationCenter.default.removeObserver(menus)
            for (key, value) in [(WindowChrome.edgeInsetKey, rim), (BrowserToolbar.shownKey, toolbar)] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            manager.close(tab)
        }
        defaults.set(0.0, forKey: WindowChrome.edgeInsetKey)
        defaults.set(false, forKey: BrowserToolbar.shownKey)
        await load(tab, html: """
            <html><body style="margin:0;height:100vh"><script>
              window.__log = [];
              for (const type of ["mousedown", "mouseup", "click", "dblclick"])
                addEventListener(type, e => __log.push(
                  [type, e.detail, e.clientX, e.clientY, e.metaKey, e.ctrlKey].join(" ")), true);
              addEventListener("contextmenu", e => e.preventDefault(), true);
            </script></body></html>
            """)
        manager.focus(tab)
        manager.isCommandBarVisible = false
        becomeKey(window)
        func page() -> CGRect { tab.webView.convert(tab.webView.bounds, to: nil) }
        await settle { tab.webView.window === window && abs(page().maxY - content.frame.height) < 0.5 }
        guard tab.webView.window === window, abs(page().maxY - content.frame.height) < 0.5 else {
            return record("window drag: at rim 0 the page reaches the window's top edge", false, "page \(page())")
        }
        guard window.isKeyWindow else {
            return note("window drag: skipped — the window wasn't key, so a click only activates it")
        }

        func send(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
            else { return }
            NSApp.sendEvent(event)
        }
        func log() async -> String {
            (try? await tab.webView.evaluateJavaScript("__log.join('|')")) as? String ?? "?"
        }
        func clear() async { _ = try? await tab.webView.evaluateJavaScript("__log = []; 0") }
        // whole points from the page's top-left; the page reports them in CSS pixels, truncated
        let across = ((tab.webView.superview?.bounds.width ?? page().width) / 2).rounded()
        let band = NSPoint(x: page().minX + across, y: page().maxY - 9)
        let scale = tab.webView.pageZoom * tab.webView.magnification
        let spot = "\(Int(across / scale)) \(Int(9 / scale))"
        func hit(_ point: NSPoint) -> NSView? { content.superview?.hitTest(point) }
        func bandHitsPage() -> Bool {
            hit(band).map { sequence(first: $0, next: \.superview).contains { $0 is WKWebView } } ?? false
        }
        await settle { bandHitsPage() }
        record(
            "window drag: over a page the band leaves hit-testing to the page",
            bandHitsPage(), String(describing: hit(band).map { type(of: $0) }))

        await clear()
        send(.leftMouseDown, NSPoint(x: band.x, y: band.y - 40))
        await settle(.seconds(1)) { await log().contains("mousedown") }
        let below = await log()
        send(.leftMouseUp, NSPoint(x: band.x, y: band.y - 40))
        record("window drag: below the band a press reaches the page at once", below.contains("mousedown"), below)
        // its release reaches the page after this returns, so the next clear waits for it
        await settle { await log().contains("click") }

        await clear()
        send(.leftMouseDown, band)
        try? await Task.sleep(for: .milliseconds(250))
        let early = await log()
        send(.leftMouseUp, band)
        await settle { await log().contains("click") }
        let clicked = await log()
        record("window drag: a press on the page's top edge is held while the button is down", early.isEmpty, early)
        record(
            "window drag: let go in place, it reaches the page as a click where it was pressed",
            clicked == "mousedown 1 \(spot) false false|mouseup 1 \(spot) false false|click 1 \(spot) false false",
            "\(clicked), pressed at \(spot)")

        await clear()
        let frame = window.frame
        send(.leftMouseDown, band)
        send(.leftMouseUp, band)
        send(.leftMouseDown, band, clicks: 2)
        send(.leftMouseUp, band, clicks: 2)
        await settle { await log().contains("dblclick") }
        let double = await log()
        record(
            "window drag: a double click there goes to the page, and the window stays put",
            double.contains("mousedown 2 \(spot)") && double.contains("dblclick 2") && window.frame == frame,
            double)

        await clear()
        send(.leftMouseDown, band, flags: .command)
        send(.leftMouseUp, band, flags: .command)
        await settle { await log().contains("click") }
        let commanded = await log()
        record(
            "window drag: a held click keeps its modifiers",
            commanded.contains("mousedown 1 \(spot) true false"), commanded)

        await clear()
        button = 1
        send(.leftMouseDown, band)
        send(.leftMouseDragged, NSPoint(x: band.x + PageDragBand.slop, y: band.y))
        let withinSlop = drags.isEmpty
        send(.leftMouseDragged, NSPoint(x: band.x + 12, y: band.y - 1))
        send(.leftMouseUp, NSPoint(x: band.x + 12, y: band.y - 1))
        try? await Task.sleep(for: .milliseconds(250))
        let dragged = await log()
        let held = manager.isDraggingWindow
        button = 0
        await settle(.seconds(1)) { !manager.isDraggingWindow }
        record(
            "window drag: past the slop the move starts a window drag, not within it",
            withinSlop && drags.count == 1 && drags.first?.type == .leftMouseDragged,
            "\(drags.count) drags")
        record(
            "window drag: and the page sees neither the press nor its release",
            !dragged.contains("mousedown") && !dragged.contains("mouseup") && !dragged.contains("click"), dragged)
        record(
            "window drag: the drag flag follows the button, not the release event",
            held && !manager.isDraggingWindow, "held \(held), now \(manager.isDraggingWindow)")

        // the slot stands in for the page while the mini-player or another window holds it
        tab.webHost?.host(tab.webView, borrowed: true)
        let slot = hit(band).map { String(describing: type(of: $0)) } ?? "nothing"
        drags.removeAll()
        send(.leftMouseDown, band)
        send(.leftMouseDragged, NSPoint(x: band.x + 12, y: band.y - 1))
        send(.leftMouseUp, NSPoint(x: band.x + 12, y: band.y - 1))
        tab.webHost?.host(tab.webView, borrowed: false)
        record(
            "window drag: a page's empty slot drags as the page does",
            slot == "WebHostView" && drags.count == 1, "\(drags.count) drags over \(slot)")

        await clear()
        send(.leftMouseDown, band, flags: .control)
        await settle(.seconds(1)) { await log().contains("mousedown") }
        let controlled = await log()
        send(.leftMouseUp, band, flags: .control)
        record(
            "window drag: a control-click goes straight to the page",
            controlled.contains("mousedown 1 \(spot) false true"), controlled)

        defaults.set(10.0, forKey: WindowChrome.edgeInsetKey)
        await settle { content.frame.height - page().maxY > 9.5 }
        let above = hit(NSPoint(x: band.x, y: content.frame.height - 5)).map { String(describing: type(of: $0)) }
        record("window drag: at rim 10 the rim above the page is a drag strip", above == "DragView", above ?? "nothing")

        // collapsed with the sidebar away, left of the page across the top band: the frame view
        // claims AppKit's rounded resize corner, and every point it leaves must drag
        let collapsed = manager.isSidebarCollapsed
        func lightsX() -> CGFloat { sidebarLights(window).first?.convert(NSPoint.zero, to: nil).x ?? 0 }
        func dead() -> [String] {
            let top = content.frame.height
            return (0..<Int(page().minX)).flatMap { x in
                (0..<Int(max(top - page().maxY, PageDragBand.height))).compactMap { y in
                    let view = hit(NSPoint(x: Double(x) + 0.5, y: top - Double(y) - 0.5))
                    let name = view.map { String(describing: type(of: $0)) } ?? "nothing"
                    return view === content.superview || name == "DragView" ? nil : "(\(x), \(y)) \(name)"
                }
            }
        }
        // a pointer over the sidebar as it collapses keeps it open: the window goes where the pointer is over its page
        let origin = window.frame.origin
        defer { window.setFrameOrigin(origin) }
        window.setFrameOrigin(NSPoint(x: NSEvent.mouseLocation.x - window.frame.width * 0.75, y: origin.y))
        manager.isSidebarCollapsed = true
        await settle(.seconds(5)) { lightsX() < -20 && abs(page().minX - 10) < 0.5 }
        if lightsX() < -20 {
            let dead = dead()
            record(
                "window drag: collapsed, the window's top-left corner resizes or drags, out to the rim",
                dead.isEmpty, dead.prefix(4).joined(separator: ", "))
        } else {
            note("window drag: skipped the collapsed corner — the pointer held the sidebar's peek open")
        }
        await hoverAreaLeavesPage(content, hit: hit, page: page, away: { lightsX() < -20 })
        manager.isSidebarCollapsed = collapsed
        await settle { collapsed || lightsX() > 0 }
    }

    /// the hover area is 16 pt unless one was picked, and where it lies over the page the press is the page's
    private static func hoverAreaLeavesPage(
        _ content: NSView, hit: (NSPoint) -> NSView?, page: () -> NSRect, away: () -> Bool
    ) async {
        let defaults = UserDefaults.standard, key = "sidebarHoverAreaWidth"
        let saved = defaults.object(forKey: key), inset = defaults.object(forKey: WindowChrome.edgeInsetKey)
        defer {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
            defaults.set(inset, forKey: WindowChrome.edgeInsetKey)
        }
        func watch(_ view: NSView) -> EdgeOverhang.Watch? {
            view as? EdgeOverhang.Watch ?? view.subviews.lazy.compactMap(watch).first
        }
        for (picked, expected) in [(nil, 16), (8, 8), (40, 40)] as [(Double?, CGFloat)] {
            if let picked { defaults.set(picked, forKey: key) } else { defaults.removeObject(forKey: key) }
            await settle { watch(content)?.approach.strip == expected }
            guard away(), let strip = watch(content)?.approach.strip else {
                note("window drag: skipped the hover area — the pointer held the sidebar's peek open")
                return
            }
            record(
                "window drag: the hover area is \(Int(expected)) pt with \(picked == nil ? "none" : "that") saved", strip == expected,
                "\(strip)")
            for rim in [10.0, 0] {
                defaults.set(rim, forKey: WindowChrome.edgeInsetKey)
                await settle { abs(page().minX - rim) < 0.5 }
                // the frame view claims the outermost points, which resize
                func taken() -> [String] {
                    stride(from: max(rim, 6) + 0.5, to: 40, by: 1).compactMap { x in
                        guard let view = hit(NSPoint(x: x, y: page().midY)) else { return "\(x) nothing" }
                        let isPage = sequence(first: view, next: \.superview).contains { $0 is WKWebView }
                        return isPage ? nil : "\(x) \(type(of: view))"
                    }
                }
                // the sidebar's trailing edge is the last of it to slide away
                await settle { taken().isEmpty }
                let left = taken()
                record(
                    "window drag: at \(Int(expected)) pt and rim \(Int(rim)), a press at the page's edge is the page's",
                    abs(page().minX - rim) < 0.5 && left.isEmpty, "page \(page().minX); " + left.prefix(3).joined(separator: ", "))
            }
        }
    }
}
#endif
