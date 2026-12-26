// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import WebKit

/// reads what is on screen at each display frame
@MainActor
private final class Frames: NSObject {
    private(set) var seen: [[CGFloat]] = []
    private var link: CADisplayLink?
    private let read: @MainActor () -> [CGFloat]

    init(on view: NSView, read: @escaping @MainActor () -> [CGFloat]) {
        self.read = read
        super.init()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) { seen.append(read()) }

    /// the widest spread of the distance between two of the readings
    func spread(_ a: Int, _ b: Int) -> CGFloat {
        let gaps = seen.map { $0[a] - $0[b] }
        return (gaps.max() ?? 0) - (gaps.min() ?? 0)
    }

    func stop() { link?.invalidate() }
}

extension SelfTest {
    /// a drag with ⇧ goes in steps, one without follows the pointer, and the setting swaps the two; through both, and
    /// as ⇧ changes mid-drag, the sidebar's contents, the card and the page are the same distance apart in every frame
    static func testResizeSteps(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func named(_ name: String, in view: NSView) -> [NSView] { views(view).filter { "\(type(of: $0))".contains(name) } }
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView else {
            return record("resize steps: the browser window is up", false)
        }
        let defaults = UserDefaults.standard
        let saved = ["sidebarWidth", "agentPanelWidth", SidebarResizeHandle.stepsKey].map { ($0, defaults.object(forKey: $0)) }
        let frame = window.frame, wasCollapsed = manager.isSidebarCollapsed, previous = manager.selectedTabID
        manager.isCommandBarVisible = false
        manager.isLibraryOpen = false
        manager.isSidebarCollapsed = false
        let tab = manager.newTab(url: URL(string: "about:blank"), select: true)
        defer {
            manager.endAgent()
            manager.isSidebarCollapsed = wasCollapsed
            manager.close(tab)
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            window.setFrame(frame, display: true)
        }
        defaults.set(256.0, forKey: "sidebarWidth")
        defaults.set(360.0, forKey: "agentPanelWidth")
        defaults.set(false, forKey: SidebarResizeHandle.stepsKey)
        // a picture of what is off the screen is empty
        let left = window.screen?.visibleFrame.minX ?? 0
        window.setFrame(NSRect(x: left, y: frame.minY, width: 1400, height: frame.height), display: true)
        try? await Task.sleep(for: .seconds(1.5))

        guard let page = tab.webHost, let shell = named("ShellView", in: root).first,
            let card = shell.subviews.first(where: { page.isDescendant(of: $0) }),
            let sidebar = shell.subviews.first(where: { $0 is PassthroughHostingView<AnyView> }),
            let rows = SpaceStripProbe(in: sidebar)?.clip
        else { return record("resize steps: the sidebar, the card and the page are in the window", false) }
        func shown(_ view: NSView) -> CGRect {
            guard let layer = view.layer?.presentation() ?? view.layer, let top = root.layer?.presentation() ?? root.layer
            else { return .null }
            return layer.convert(layer.bounds, to: top)
        }
        var grip: NSView?, start: CGFloat = 0
        func mouse(_ type: NSEvent.EventType, by travel: CGFloat, _ held: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start + travel, y: 300), modifierFlags: held,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            else { return }
            switch type {
            case .leftMouseDown: grip?.mouseDown(with: event)
            case .leftMouseUp: grip?.mouseUp(with: event)
            default: grip?.mouseDragged(with: event)
            }
        }
        func shift(_ held: NSEvent.ModifierFlags) {
            NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: 56
            ).map { NSApp.sendEvent($0) }
        }
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        /// out to `reach` and back over `seconds`, an event per frame; `rested` runs once it is back, the button still down
        func sweep(_ reach: CGFloat, over seconds: Double, _ held: NSEvent.ModifierFlags, rested: (() -> Void)? = nil) async {
            mouse(.leftMouseDown, by: 0)
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < seconds {
                mouse(.leftMouseDragged, by: reach * sin(.pi * (CACurrentMediaTime() - began) / seconds), held)
                await pause(8)
            }
            mouse(.leftMouseDragged, by: 0, held)
            if let rested {
                await pause(500)
                rested()
            }
            mouse(.leftMouseUp, by: 0, held)
            await pause(700)
        }
        func width() -> Double { defaults.double(forKey: "sidebarWidth") }
        func find(_ pick: ([NSView]) -> NSView?) {
            grip = pick(named("HandleView", in: root).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor })
            start = grip.map { $0.convert($0.bounds, to: nil).midX } ?? 0
        }
        func x(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).minX }

        find { $0.min { x($0) < x($1) } }
        let still = shown(card).minX
        func watch() -> Frames { Frames(on: root) { [shown(rows).maxX, shown(card).minX, shown(page).minX] } }
        func together(_ what: String, _ frames: Frames) {
            frames.stop()
            let edges = Set(frames.seen.map { $0[1].rounded() }).count
            record(
                "resize steps: \(what), the rows, the card and the page move as one in every frame",
                edges > 8 && frames.spread(0, 1) <= 0.5 && frames.spread(1, 2) <= 0.5,
                "\(frames.seen.count) frames, \(edges) places, apart by \(frames.spread(0, 1)) and \(frames.spread(1, 2))")
        }

        let smooth = watch()
        await sweep(130, over: 2, [])
        together("a plain drag", smooth)
        Haptics.played = []
        let stepped = watch()
        await sweep(130, over: 4, .shift)
        together("a ⇧-drag", stepped)
        let edges = stepped.seen.map { $0[1] - still }
        record(
            "resize steps: a ⇧-drag stops at each step out and back, with a tap at each",
            [32, 64, 96, 128].allSatisfy { stop in edges.filter { abs($0 - stop) < 0.5 }.count > 2 }
                && Haptics.played.count == 8 && width() == 256,
            "\(Haptics.played.count) taps, ends at \(width())")

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// a line of the window's own picture, 1 pt high, from points off its top left
        func line(x: CGFloat, y: CGFloat, width: CGFloat) -> [[UInt8]] {
            let top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
            let rect = CGRect(x: window.frame.minX + x, y: top + y, width: width, height: 1)
            guard let image = createImage?(rect, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue(),
                let data = image.dataProvider?.data as Data?
            else { return [] }
            return (0..<image.width).map { Array(data[$0 * 4..<$0 * 4 + 3]) }
        }

        // the page's words and the rows' right ends, in the same picture as the page's edge. held back, the page is
        // laid out once, as the button comes up
        let space = manager.currentSpace, look = space.appearance
        defer { space.appearance = look }
        space.appearance = SpaceAppearance(fill: .solid, colors: [RGBA(0.1, 0.12, 0.3)])
        tab.webView.loadHTMLString(
            "<body style='margin:0;background:#fff'><div style='width:200px;height:100vh;margin:auto;background:#000'></div></body>",
            baseURL: nil)
        await settle { !tab.isLoading }
        await pause(800)
        let rowY = DragBackProbe.rows[.tab(tab.id)]?.midY ?? 0
        func marks() -> [CGFloat] {
            let line = line(x: 0, y: rowY, width: 1000)
            func isWhite(_ x: Int) -> Bool { line[x].allSatisfy { $0 > 250 } }
            guard line.count > 60, let edge = line.indices.dropLast(40).first(where: { x in (x..<x + 40).allSatisfy(isWhite) }),
                let words = line.indices[edge...].first(where: { line[$0].allSatisfy { $0 < 20 } }),
                // the row's fill against the gutter; the card's shadow there is a slope, not a step
                let row = stride(from: edge - 4, to: 2, by: -1).first(where: { x in
                    zip(line[x], line[x - 2]).contains { abs(Int($0) - Int($1)) > 8 }
                })
            else { return [-1, -1, -1, tab.webView.frame.width] }
            return [CGFloat(edge) / 2, CGFloat(words) / 2, CGFloat(row) / 2, tab.webView.frame.width]
        }
        for (what, held, seconds) in [("a plain drag", NSEvent.ModifierFlags(), 2.0), ("a ⇧-drag", .shift, 4)] {
            let seen = Frames(on: root, read: marks)
            await sweep(130, over: seconds, held) { seen.stop() }
            let missed = seen.seen.count { $0[0] < 0 }
            let places = Set(seen.seen.map { $0[0] }).count, sizes = Set(seen.seen.map { $0[3] }).count
            record(
                "resize steps: \(what), the page's words and the rows' right ends keep their distance from the edge in every picture",
                places > 8 && missed == 0 && seen.spread(0, 1) <= 0.5 && seen.spread(0, 2) <= 0.5 && sizes == 1,
                "\(seen.seen.count) pictures, \(missed) unread, \(places) places, words off by \(seen.spread(0, 1)), rows by \(seen.spread(0, 2)), page sizes \(sizes)")
        }
        mouse(.leftMouseUp, by: 0)
        mouse(.leftMouseDown, by: 0)
        mouse(.leftMouseDragged, by: 40)
        await pause(300)
        let kept = tab.webView.frame.width - page.bounds.width
        mouse(.leftMouseUp, by: 40)
        await pause(50)
        let laidOut = tab.webView.frame.width - page.bounds.width
        record(
            "resize steps: a button let go with no drag on leaves the next one working, and the page is laid out as it ends",
            width() == 296 && kept == 40 && abs(laidOut) < 1, "\(width()), page wider by \(kept), then \(laidOut)")

        // the page's last 16 pt, as it widens a step at a time from rest
        defaults.set(384.0, forKey: "sidebarWidth")
        tab.webView.loadHTMLString("<body style='background:#fff'>page</body>", baseURL: nil)
        await settle { !tab.isLoading }
        await pause(500)
        find { $0.min { x($0) < x($1) } }
        let end = page.convert(page.bounds, to: nil)
        /// the darkest channel in the strip
        func darkest() -> UInt8? { line(x: end.maxX - 17, y: window.frame.height - end.midY, width: 16).joined().min() }
        let rest = darkest()
        var widening: [UInt8] = []
        mouse(.leftMouseDown, by: 0)
        for travel in [-32, -64, -96, -128] {
            mouse(.leftMouseDragged, by: CGFloat(travel), .shift)
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < 0.5 {
                darkest().map { widening.append($0) }
                await pause(4)
            }
        }
        mouse(.leftMouseUp, by: -128, .shift)
        await pause(300)
        find { $0.min { x($0) < x($1) } }
        record(
            "resize steps: a page that widens is its own colour to its edge in every picture",
            rest.map { $0 > 240 } == true && widening.count > 40 && widening.allSatisfy { $0 > 240 },
            "at rest \(rest.map { "\($0)" } ?? "none"), \(widening.count) pictures, \(widening.count { $0 <= 240 }) with a darker edge")

        // ⇧ pressed, let go and pressed again within one drag; the button comes up mid-glide
        let mixed = watch()
        mouse(.leftMouseDown, by: 0)
        shift(.shift)
        await pause(50)
        record("resize steps: ⇧ before the first move leaves the width alone", shown(card).minX == still)
        shift([])
        mouse(.leftMouseDragged, by: 50)
        await pause(50)
        let followed = shown(card).minX - still
        shift(.shift)
        await pause(60)
        let midway = shown(card).minX - still
        await pause(500)
        let onStep = shown(card).minX - still
        shift([])
        await pause(500)
        let letGo = shown(card).minX - still
        mouse(.leftMouseDragged, by: 90, .shift)
        await pause(40)
        mouse(.leftMouseUp, by: 90, .shift)
        let atRelease = width()
        await pause(700)
        together("⇧ pressed and let go mid-drag", mixed)
        record(
            "resize steps: ⇧ mid-drag glides to the nearest step, and letting go glides back to the pointer",
            followed == 50 && midway > 50 && midway < 64 && onStep == 64 && letGo == 50,
            "\(followed), \(midway), \(onStep), \(letGo)")
        record(
            "resize steps: let go mid-glide, the edge comes to rest on its step before the width is stored",
            atRelease == 256 && width() == 352 && shown(card).minX - still == 96, "\(atRelease) → \(width())")

        defaults.set(true, forKey: SidebarResizeHandle.stepsKey)
        defaults.set(256.0, forKey: "sidebarWidth")
        await pause(300)
        find { $0.min { x($0) < x($1) } }
        mouse(.leftMouseDown, by: 0)
        mouse(.leftMouseDragged, by: 40)
        await pause(500)
        let plain = shown(card).minX - still
        mouse(.leftMouseDragged, by: 40, .shift)
        await pause(500)
        let withShift = shown(card).minX - still
        mouse(.leftMouseUp, by: 40, .shift)
        await pause(100)
        record("resize steps: with the setting on, a plain drag steps and ⇧ follows the pointer", plain == 32 && withShift == 40, "\(plain), \(withShift)")

        manager.showAgent()
        await pause(1200)
        guard let panel = shell.subviews.first(where: { $0 is NSHostingView<AnyView> && $0 !== card && !($0 is PassthroughHostingView<AnyView>) })
        else { return record("resize steps: the agent panel is in the window", false) }
        find { $0.max { x($0) < x($1) } }
        let panelFrames = Frames(on: root) { [shown(card).maxX, shown(panel).minX, shown(page).maxX] }
        mouse(.leftMouseDown, by: 0)
        mouse(.leftMouseDragged, by: -40)
        await pause(500)
        mouse(.leftMouseUp, by: -40)
        await pause(100)
        panelFrames.stop()
        record(
            "resize steps: the agent panel's edge steps too, and the page's edge goes with it",
            defaults.double(forKey: "agentPanelWidth") == 396 && Set(panelFrames.seen.map { $0[1].rounded() }).count > 5
                && panelFrames.spread(0, 1) <= 0.5 && panelFrames.spread(0, 2) <= 0.5,
            "\(defaults.double(forKey: "agentPanelWidth")), apart by \(panelFrames.spread(0, 1)) and \(panelFrames.spread(0, 2))")
    }
}
#endif
