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
    /// the sidebar's content sits the same distance from both of its edges, at every
    /// window-rim thickness
    /// the gutter scroller's source and a held drag's auto-scroll, on a hosted list of rows
    static func testSidebarScroll() async {
        let rect = CGRect(x: 0, y: 100, width: 200, height: 400)
        let zone = SidebarScroll.edgeZone, top = SidebarScroll.topSpeed
        func speed(_ x: CGFloat, _ y: CGFloat) -> CGFloat { SidebarScroll.speed(at: CGPoint(x: x, y: y), in: rect) }
        record("sidebarscroll: still in the middle and where a zone begins",
            speed(100, 300) == 0 && speed(100, rect.maxY - zone) == 0)
        record("sidebarscroll: full speed at the edge and past it", speed(100, rect.maxY) == top && speed(100, rect.maxY + 20) == top)
        record("sidebarscroll: closer is faster", abs(speed(100, rect.maxY - zone / 2) - top / 4) < 0.01
            && speed(100, rect.maxY - zone / 4) > speed(100, rect.maxY - zone / 2))
        record("sidebarscroll: the top edge scrolls up", speed(100, rect.minY + 10) < 0)
        record("sidebarscroll: nothing beside the list or far below it",
            speed(rect.maxX + Sidebar.contentInset + 1, rect.maxY) == 0 && speed(100, rect.maxY + zone + 1) == 0)

        let scroll = SidebarScroll(), drag = SidebarDragState()
        let size = CGSize(width: 200, height: 400), gutter: CGFloat = 12
        var width = 250.0
        let host = NSHostingView(
            // as in the sidebar: overlaid on the column, drawn out past it in the margin
            rootView: ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<60, id: \.self) { Text("row \($0)").frame(height: 30) }
                }
                .frame(maxWidth: .infinity)
                .background { ScrollViewProbe(scroll: scroll) }
            }
            .scrollIndicators(.never)
            .frame(width: size.width, height: size.height)
            .overlay { GutterScroller(scroll: scroll, gutter: gutter) }
            .padding(.trailing, gutter)
            // as in the window: the resize strip lies over the gutter
            .overlay(alignment: .trailing) {
                SidebarResizeHandle(
                    width: Binding { width } set: { width = $0 }, dragged: .constant(nil), range: 100...400,
                    scrollerThumb: { drag.scrollerThumb }
                )
                .frame(width: gutter)
            }
            .environment(drag)
            .environment(\.chromeInk, .white))
        host.frame = NSRect(x: 0, y: 0, width: size.width + gutter, height: size.height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await settle(.seconds(2)) { scroll.metrics.content > 0 }
        scroll.track = CGRect(origin: .zero, size: size)
        let m = scroll.metrics
        record("sidebarscroll: reads the list behind the ScrollView", m.content > 1500 && m.visible > 300 && m.offset == 0,
            "content \(Int(m.content)) visible \(Int(m.visible))")

        // SwiftUI can remake the probe in place: the new one arrives before the old one leaves
        func probe(in view: NSView) -> ScrollViewProbe.Probe? {
            (view as? ScrollViewProbe.Probe) ?? view.subviews.lazy.compactMap(probe).first
        }
        if let old = probe(in: host), let parent = old.superview {
            parent.addSubview(ScrollViewProbe.Probe(scroll: scroll))
            old.removeFromSuperview()
        }
        record(
            "sidebarscroll: a probe remade in the same list leaves the list attached", scroll.metrics.content > 1500,
            "content \(Int(scroll.metrics.content))")

        var ticks = 0
        drag.onMove = { point in scroll.follow(point) { ticks += 1 } }
        drag.folder = TabFolder(name: "held")
        drag.location = CGPoint(x: 100, y: size.height - 4)
        await settle(.seconds(2)) { scroll.metrics.offset > 200 }
        let moved = scroll.metrics.offset
        record("sidebarscroll: a drag held at the bottom scrolls down", moved > 200 && ticks > 0,
            "\(Int(moved)) pt in \(ticks) steps")
        drag.location = CGPoint(x: 100, y: 200)
        let held = scroll.metrics.offset
        try? await Task.sleep(for: .milliseconds(200))
        record("sidebarscroll: moving off the edge stops it", abs(scroll.metrics.offset - held) < 1)
        drag.location = CGPoint(x: 100, y: 4)
        await settle(.seconds(2)) { scroll.metrics.offset == 0 }
        record("sidebarscroll: the top edge scrolls back up", scroll.metrics.offset == 0)
        drag.location = CGPoint(x: 100, y: size.height - 4)
        try? await Task.sleep(for: .milliseconds(100))
        drag.clear()
        let ended = scroll.metrics.offset
        try? await Task.sleep(for: .milliseconds(200))
        record("sidebarscroll: the drag ending stops it", ended > 0 && abs(scroll.metrics.offset - ended) < 1)
        scroll.scroll(toOffset: 1e6)
        record("sidebarscroll: the gutter thumb's scroll stops at the end", abs(scroll.metrics.offset - scroll.metrics.maxOffset) < 1)
        await settle { abs(drag.scrollerThumb.maxY - size.height) < 1 }
        record("sidebarscroll: the thumb reports the gutter it holds, for the resize grip to give way",
            drag.scrollerThumb.minX == size.width && drag.scrollerThumb.width == gutter
                && abs(drag.scrollerThumb.maxY - size.height) < 1 && drag.scrollerThumb.height >= 28,
            "\(drag.scrollerThumb)")

        try? await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        // the thumb sits at the end of the track (bitmap y runs down); rows' text stays centred, left of this
        let y = Int((size.height - 14) * scale)
        let inked = (Int((size.width - 40) * scale)..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.05 }
        let lo = inked.first.map { CGFloat($0) / scale } ?? -1, hi = inked.last.map { CGFloat($0 + 1) / scale } ?? -1
        record("sidebarscroll: the thumb draws in the gutter, beside the rows",
            lo >= size.width && hi <= size.width + gutter && hi - lo >= 5 && hi - lo <= 7, "ink from \(lo) to \(hi) pt")

        // window points run up, the thumb's frame down
        let thumb = drag.scrollerThumb
        func grip(_ y: CGFloat) -> Bool {
            host.hitTest(NSPoint(x: thumb.midX, y: size.height - y)).map { String(describing: type(of: $0)).contains("HandleView") }
                ?? false
        }
        await settle { grip(20) }
        for (type, y) in [(NSEvent.EventType.leftMouseDown, thumb.midY), (.leftMouseDragged, thumb.midY - 60), (.leftMouseUp, thumb.midY - 60)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: thumb.midX, y: size.height - y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            else { continue }
            NSApp.sendEvent(event)
        }
        await settle { scroll.metrics.offset < scroll.metrics.maxOffset - 1 }
        record("sidebarscroll: a press on the thumb passes the resize strip over it, and drags the list",
            grip(20) && !grip(thumb.midY) && scroll.metrics.offset < scroll.metrics.maxOffset - 1 && width == 250,
            "strip above \(grip(20)), on the thumb \(grip(thumb.midY)), offset \(Int(scroll.metrics.offset)) of \(Int(scroll.metrics.maxOffset)), width \(Int(width))")

        // a window's last SwiftUI update runs inside its dealloc, where a weak reference to it aborts
        func alive() -> Int { SidebarScroll.made.allObjects.count }
        let before = alive()
        weak var second: NSWindow?
        if let opened = await Scripting.openWindow(incognito: false) {
            second = BrowserWindows.shared.window(of: opened)
        }
        await settle { alive() > before }
        let mounted = alive() > before
        second?.close()
        await settle(.seconds(5)) { second == nil && alive() <= before }
        record(
            "sidebarscroll: a closed window lets its sidebar's scroll state go",
            mounted && alive() <= before, "mounted \(mounted), \(alive() - before) left over")
    }
}
#endif
