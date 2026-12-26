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
    /// the gutter scroller in the real window, fed scroll events as the trackpad and a wheel post them
    static func testGutterScroller(manager: TabManager) async {
        func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
        }
        func lists(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(lists) }
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let host = first(PassthroughHostingView<AnyView>.self, in: root)
        else { return record("sidebarscroll: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        let filler = (0..<40).map { _ in manager.newTab(url: nil, select: false) }
        let page = manager.newTab(url: nil, select: true)
        defer { for tab in filler + [page] { manager.close(tab) } }
        manager.isCommandBarVisible = false
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle { window.isKeyWindow }
        page.webView.loadHTMLString("<html><body style='margin:0;height:6000px'>tall</body></html>", baseURL: URL(string: "https://gutter.test/"))
        await settle { !page.isLoading }
        // field 51 is the event's window and CGEventSetWindowLocation its top-left-origin point there
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let setWindowLocation = dlsym(dlopen(nil, RTLD_NOW), "CGEventSetWindowLocation")
            .map { unsafeBitCast($0, to: SetWindowLocation.self) }
        /// scroll events with the pointer at `spot` in the window: a trackpad's by phase (1 began, 2 changed,
        /// 4 ended), a wheel's notches at phase 0; only a changed or a notch carries the deltas
        func post(_ phases: [Int64], at spot: NSPoint, dx: Int32 = 0, dy: Int32 = 0) async {
            for phase in phases {
                let moves = phase == 0 || phase == 2
                guard let cg = CGEvent(
                    scrollWheelEvent2Source: nil, units: phase == 0 ? .line : .pixel, wheelCount: 2, wheel1: moves ? dy : 0,
                    wheel2: moves ? dx : 0, wheel3: 0),
                    let field = CGEventField(rawValue: 51)
                else { continue }
                if phase != 0 {
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                }
                cg.setIntegerValueField(field, value: Int64(window.windowNumber))
                setWindowLocation?(cg, CGPoint(x: spot.x, y: window.frame.height - spot.y))
                if let event = NSEvent(cgEvent: cg) { NSApp.postEvent(event, atStart: false) }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
        /// a two-finger scroll down, or three wheel notches
        func wheel(at spot: NSPoint, trackpad: Bool) async {
            await post(trackpad ? [1] + Array(repeating: 2, count: 8) + [4] : [0, 0, 0], at: spot, dy: trackpad ? -30 : -3)
            try? await Task.sleep(for: .milliseconds(450))
        }
        func pageY() async -> Int { ((try? await page.webView.evaluateJavaScript("Math.round(window.scrollY)")) as? Int) ?? -1 }
        let scroll = manager.sidebarScroll
        func rest() async {
            scroll.scroll(toOffset: 0)
            _ = try? await page.webView.evaluateJavaScript("window.scrollTo(0,0)")
            try? await Task.sleep(for: .milliseconds(120))
        }

        for floating in [false, true] {
            manager.isSidebarCollapsed = false
            try? await Task.sleep(for: .milliseconds(700))
            /// brings a floating sidebar that has slid away back out
            func peek() async {
                guard floating, host.frame.minX < -100 else { return }
                manager.sidebarPeekRequest += 1
                await settle { host.frame.minX > -100 }
                try? await Task.sleep(for: .milliseconds(600))
            }
            if floating {
                manager.isSidebarCollapsed = true
                try? await Task.sleep(for: .milliseconds(700))
                await peek()
            }
            let name = "sidebarscroll: a scroll with the pointer on the gutter thumb scrolls the tab list, never the page (\(floating ? "floating" : "pinned"))"
            guard let list = lists(host).first(where: { first(ScrollViewProbe.Probe.self, in: $0) != nil }) else {
                record(name, false, "no live list")
                continue
            }
            let rows = list.convert(list.bounds, to: nil), card = page.webView.convert(page.webView.bounds, to: nil)
            // the thumb rests at the top of the gutter, which starts where the rows end
            let thumb = NSPoint(x: rows.maxX - RowHighlight.glassBleed + Sidebar.contentInset / 2, y: rows.maxY - 10)
            var moved: [String] = [], ok = true
            for trackpad in [true, false] {
                await rest()
                await wheel(at: NSPoint(x: card.maxX - 60, y: card.midY), trackpad: trackpad)
                let control = await pageY()
                await rest()
                await peek()
                await wheel(at: thumb, trackpad: trackpad)
                let listMoved = Int(scroll.metrics.offset), pageMoved = await pageY()
                ok = ok && control > 0 && listMoved > 0 && pageMoved == 0
                moved.append("\(trackpad ? "trackpad" : "wheel"): list \(listMoved), page \(pageMoved), page under its own pointer \(control)")
            }
            record(name, ok, moved.joined(separator: "; ") + ", thumb at \(thumb), sidebar at \(Int(host.frame.minX))")

            // one two-finger scroll at each point from the sidebar's leading edge to where the page takes the pointer,
            // level with the list's middle, a quarter point apart round the list's edges; and across the gutter at the thumb
            func hit(_ spot: NSPoint) -> NSView? { root.superview?.hitTest(spot) }
            await rest()
            await peek()
            let side = host.convert(host.bounds, to: nil).intersection(root.convert(root.bounds, to: nil))
            let end = stride(from: rows.maxX, to: side.maxX, by: 0.5)
                .first { hit(NSPoint(x: $0, y: rows.midY))?.isDescendant(of: page.webView) == true } ?? side.maxX
            let across = Array(stride(from: side.minX + 0.5, to: end, by: 1))
                + [rows.minX, rows.maxX].flatMap { stride(from: $0 - 6, through: $0 + 6, by: 0.25) }.filter { $0 > side.minX && $0 < end }
            let spots = across.map { NSPoint(x: $0, y: rows.midY) }
                + stride(from: rows.maxX - 2 * RowHighlight.glassBleed + 0.5, to: end, by: 1).map { NSPoint(x: $0, y: thumb.y) }
            var dead: [String] = []
            for spot in spots {
                scroll.scroll(toOffset: 0)
                await peek()
                await post([1, 2, 2, 4], at: spot, dy: -30)
                if scroll.metrics.offset == 0 { await settle(.milliseconds(250)) { scroll.metrics.offset > 0 } }
                if scroll.metrics.offset == 0 {
                    dead.append("\(spot.x), \(Int(spot.y)) on \(hit(spot).map { String(describing: type(of: $0)) } ?? "no view")")
                }
            }
            let strayed = await pageY()
            record(
                "sidebarscroll: a scroll at any point across the sidebar, level with the list, scrolls the list and not the page (\(floating ? "floating" : "pinned"))",
                dead.isEmpty && strayed == 0 && end >= rows.maxX - RowHighlight.glassBleed + Sidebar.contentInset,
                "\(spots.count) points from \(side.minX) to \(end), list from \(rows.minX) to \(rows.maxX); \(dead.count) did not move it: \(dead.prefix(30)); page \(strayed)")
        }

        // a second space whose list overflows too, after the first
        manager.isSidebarCollapsed = false
        let home = manager.currentSpace
        let other = manager.createSpace(name: "Gutter", icon: "star", appearance: home.appearance, profileID: home.profileID)
        for _ in 0..<40 { _ = manager.newTab(url: nil, select: false, in: other) }
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(700))
        func rows() -> NSPoint? {
            lists(host).first { first(ScrollViewProbe.Probe.self, in: $0) != nil }.map {
                let r = $0.convert($0.bounds, to: nil)
                return NSPoint(x: r.midX, y: r.midY)
            }
        }
        /// scrolls the live list as a trackpad does, and says whether its thumb showed
        func scrolled() async -> Bool {
            guard let spot = rows() else { return false }
            await post([1, 2, 2, 2, 2, 4], at: spot, dy: -30)
            await settle(.seconds(1)) { scroll.isActive }
            return scroll.isActive
        }
        manager.selectSpace(home)
        try? await Task.sleep(for: .milliseconds(900))
        let shown = await scrolled()
        manager.selectSpace(other)
        try? await Task.sleep(for: .milliseconds(100))
        let begun = scroll.isActive
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "sidebarscroll: a switch to another space takes the thumb away at once, and the new space shows none unscrolled",
            shown && !begun && !scroll.isActive && manager.selectedSpaceID == other.id,
            "shown by the scroll \(shown), 0.1s into the switch \(begun), landed \(scroll.isActive)")

        let again = await scrolled()
        if let spot = rows() { await post([1] + Array(repeating: 2, count: 6), at: spot, dx: 20) }
        try? await Task.sleep(for: .milliseconds(60))
        let position = manager.spacePagePosition, swiping = scroll.isActive
        if let spot = rows() { await post([4], at: spot) }
        try? await Task.sleep(for: .milliseconds(900))
        record(
            "sidebarscroll: a swipe between spaces takes the thumb away as it begins, and it stays away once the swipe lands",
            again && position != position.rounded() && !swiping && !scroll.isActive,
            "shown by the scroll \(again), mid-swipe at \(position) \(swiping), landed \(scroll.isActive) in \(manager.currentSpace.name)")
        // a swipe moves the pager every frame; the thumb re-runs only as it leaves rest and lands
        let rest = manager.spacePagePosition.rounded(), toward = rest == 0 ? 1.0 : -1.0
        let frames = await Bench.bodies {
            for step in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 0] {
                manager.spacePagePosition = rest + toward * Double(step) / 12
                try? await Task.sleep(for: .milliseconds(30))
            }
        }["GutterScroller", default: 0]
        record(
            "sidebarscroll: 12 pager frames of a swipe re-run the thumb only as the pager leaves rest and lands",
            frames <= 2, "\(frames) runs")
        manager.selectSpace(home)
        manager.deleteSpace(other)
        // the next group measures the seam, so the sidebar is at rest where it was first
        manager.isSidebarCollapsed = wasCollapsed
        try? await Task.sleep(for: .milliseconds(700))
    }
}
#endif
