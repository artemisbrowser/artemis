// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// switching tabs within a space redraws the rows it changes, never the list or the sidebar
    static func testSidebarQuiet(manager: TabManager) async {
        let tabs = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        defer { for tab in tabs { manager.close(tab) } }
        manager.isCommandBarVisible = false
        manager.selectedTabID = tabs[0].id
        try? await Task.sleep(for: .milliseconds(500))
        let counts = await Bench.bodies {
            for step in 1...6 {
                manager.selectedTabID = tabs[step % 3].id
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let sidebar = counts["Sidebar", default: 0], slots = counts["PanelSlot", default: 0], rows = counts["TabRow", default: 0]
        record(
            "sidebarquiet: 6 tab switches ran the sidebar body \(sidebar)x, the list \(slots)x, tab rows \(rows)x",
            sidebar == 0 && slots == 0 && (12...24).contains(rows))
        let window = counts["MainView", default: 0]
        record("sidebarquiet: 6 tab switches ran the window body \(window)x", window == 0)

        manager.easelCaptureDraft = EaselCaptureDraft(tab: tabs[0], space: manager.currentSpace)
        try? await Task.sleep(for: .milliseconds(300))
        manager.selectedTabID = tabs[1].id
        await settle { manager.easelCaptureDraft == nil }
        record("sidebarquiet: a tab switch ends a running Capture to Easel", manager.easelCaptureDraft == nil)
        manager.endEaselCapture()
    }

    /// a space switch between two built spaces hands the pointer and the drag's row frames over without rebuilding either list
    static func testSpaceSwitchQuiet(manager: TabManager) async {
        let home = manager.currentSpace
        let added = (1...2).map { Space(name: "SelfTest Quiet \($0)", icon: "circle.fill") }
        manager.spaces.append(contentsOf: added)
        defer {
            manager.selectSpace(home)
            manager.spaces.removeAll { space in added.contains { $0 === space } }
        }
        var tabs: [[BrowserTab.ID]] = []
        for space in added {
            manager.selectSpace(space, animatePosition: false)
            tabs.append((0..<4).map { _ in manager.newTab(url: nil, select: false).id })
        }
        manager.isCommandBarVisible = false
        for space in added.reversed() + added {
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(800))
        }
        func reports(_ slot: Int) -> Bool {
            let rows = Set(DragBackProbe.rows.keys)
            return tabs[slot].allSatisfy { rows.contains(.tab($0)) } && !tabs[1 - slot].contains { rows.contains(.tab($0)) }
        }
        var handed = reports(1)
        let counts = await Bench.bodies {
            for step in 0..<4 {
                manager.selectSpace(added[step % 2])
                try? await Task.sleep(for: .milliseconds(900))
                handed = handed && reports(step % 2)
            }
        }
        let lists = added.map { counts["PanelSlot \($0.name)", default: 0] }, rows = counts["TabRow", default: 0]
        record("spaceswitchquiet: 4 switches between two spaces rebuilt their lists \(lists)x, tab rows \(rows)x", lists == [0, 0] && rows == 0)
        record("spaceswitchquiet: after each switch only the shown space's rows are drag targets", handed)

        // step 3 left the second space shown
        manager.selectSpace(added[0])
        let atOnce = DragBackProbe.rows
        /// one pass of the window's layout, which the switch's own update runs in
        func follows(_ live: Space, _ parked: Space) -> Bool {
            BrowserWindows.shared.window(of: manager)?.contentView?.layoutSubtreeIfNeeded()
            func reads(_ space: Space) -> [Bool?] {
                [DragBackProbe.isLive(space), DragBackProbe.panels[space.id], DragBackProbe.leaves[space.id]]
            }
            return reads(live) == [true, true, true] && reads(parked) == [false, false, false]
        }
        let clicked = follows(added[0], added[1])
        try? await Task.sleep(for: .milliseconds(900))
        record(
            "spaceswitchquiet: a drag held through a switch has the shown space's rows in the same turn, where they come to rest",
            tabs[0].allSatisfy { atOnce[.tab($0)] != nil } && atOnce == DragBackProbe.rows)

        manager.swipeOrigin = added[0].id
        manager.selectSpace(added[1], animatePosition: false)
        let held = follows(added[0], added[1])
        let dropsInShown = tabs[1].allSatisfy { DragBackProbe.rows[.tab($0)] != nil }
        manager.swipeOrigin = nil
        let letGo = follows(added[1], added[0])
        record(
            "spaceswitchquiet: clicks, keys and VoiceOver change panel in the update the switch makes: click \(clicked), swipe held \(held), let go \(letGo)",
            clicked && held && letGo)
        record("spaceswitchquiet: past the quarter page a drop reads the rows of the space it lands in", dropsInShown)
    }

    /// what changes while another space shows is drawn when its space comes back: each change is made with the
    /// space shown, then behind the other one, and the two pictures of the sidebar match
    static func testSpaceSwitchFresh(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView, let host = sidebarHost(in: content) else {
            return record("spaceswitchfresh: the sidebar is up", false)
        }
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        let kept = [SpaceHeaderStyle.storageKey, Space.foldKeepsAwakeKey].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        manager.isSidebarCollapsed = false
        let added = ["Back", "Front"].map { Space(name: "SelfTest \($0)", icon: "circle.fill") }
        manager.spaces.append(contentsOf: added)
        let (back, front) = (added[0], added[1])
        defer {
            for (key, value) in kept { UserDefaults.standard.set(value, forKey: key) }
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { space in added.contains { $0 === space } }
            manager.isSidebarCollapsed = wasCollapsed
        }
        func show(_ space: Space) async {
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(1000))
        }
        for space in added {
            manager.selectSpace(space, animatePosition: false)
            for _ in 0..<3 { _ = manager.newTab(url: nil, select: false) }
        }
        back.tabs.first.map { manager.moveTab($0, in: back, to: .section(.pinned), at: 0) }
        back.pinnedCollapsed = true
        UserDefaults.standard.set(SpaceHeaderStyle.name.rawValue, forKey: SpaceHeaderStyle.storageKey)
        UserDefaults.standard.set(false, forKey: Space.foldKeepsAwakeKey)

        func picture() -> NSBitmapImageRep? {
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
            rep.map { host.cacheDisplay(in: host.bounds, to: $0) }
            return rep
        }
        /// pixels more than a rounding step apart
        func differing(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Int {
            guard let a, let b, a.bytesPerPlane == b.bytesPerPlane, let x = a.bitmapData, let y = b.bitmapData else { return .max }
            let step = a.bitsPerPixel / 8
            return stride(from: 0, to: a.bytesPerPlane - step, by: step).count { at in
                (0..<step).contains { abs(Int(x[at + $0]) - Int(y[at + $0])) > 8 }
            }
        }
        // one of each ink
        let dark = SpaceAppearance(fill: .solid, colors: [RGBA(0.1, 0.12, 0.3)])
        let light = SpaceAppearance(fill: .solid, colors: [RGBA(0.95, 0.91, 0.82)])
        let changes: [(String, (Bool) -> Void)] = [
            ("header style", { UserDefaults.standard.set(($0 ? SpaceHeaderStyle.line : .name).rawValue, forKey: SpaceHeaderStyle.storageKey) }),
            ("fold keeps awake", { UserDefaults.standard.set($0, forKey: Space.foldKeepsAwakeKey) }),
            ("space colour", { back.appearance = $0 ? light : dark }),
        ]
        for (name, change) in changes {
            await show(back)
            change(false)
            try? await Task.sleep(for: .milliseconds(1000))
            let before = picture()
            change(true)
            try? await Task.sleep(for: .milliseconds(1000))
            let want = picture()
            change(false)
            await show(front)
            change(true)
            try? await Task.sleep(for: .milliseconds(600))
            await show(back)
            let shown = differing(before, want), stale = differing(want, picture())
            change(false)
            record(
                "spaceswitchfresh: \(name) changed behind another space is drawn on the switch back",
                shown > 100 && stale * 20 < shown, "the change \(shown) px, left over \(stale) px")
        }
    }

    /// the real pointer in and out of two unshown split rows redraws their fills, never the sidebar body
    static func testSplitHoverQuiet(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let top = NSScreen.screens.first?.frame.maxY,
            let root = window.contentView
        else { return record("splithoverquiet: the window is up", false) }
        let wasCollapsed = manager.isSidebarCollapsed, selected = manager.selectedTabID
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let tabs = (0..<5).map { manager.newTab(url: URL(string: "https://splithover.selftest.example/\($0)")!, select: false) }
        defer {
            manager.selectedTabID = selected
            tabs.forEach { manager.close($0) }
            manager.isSidebarCollapsed = wasCollapsed
        }
        _ = manager.createSplit(Array(tabs[0...1]), anchor: tabs[0])
        _ = manager.createSplit(Array(tabs[2...3]), anchor: tabs[2])
        manager.selectedTabID = tabs[4].id
        becomeKey(window)
        try? await Task.sleep(for: .milliseconds(800))

        func ax(_ node: NSObject, _ key: String) -> Any? { node.responds(to: Selector(key)) ? node.value(forKey: key) : nil }
        /// unshown split rows, in screen points y up
        func rows(in node: NSObject, depth: Int = 0) -> [CGRect] {
            if ax(node, "accessibilityValue") as? String == "split view",
                let frame = (ax(node, "accessibilityFrame") as? NSValue)?.rectValue
            {
                return [frame]
            }
            guard depth < 60 else { return [] }
            return (ax(node, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
                .flatMap { rows(in: $0, depth: depth + 1) }
        }
        let splits = Array(rows(in: root).filter { window.frame.contains($0) }.prefix(2))
        guard splits.count == 2 else { return record("splithoverquiet: two split rows are in view", false, "\(splits)") }
        func pointer(_ screen: CGPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
        }
        let off = CGPoint(x: splits[0].midX < window.frame.midX ? window.frame.maxX - 120 : window.frame.minX + 120, y: window.frame.midY)
        pointer(off)
        try? await Task.sleep(for: .milliseconds(500))
        let counts = await Bench.bodies {
            for frame in splits {
                pointer(CGPoint(x: frame.midX, y: frame.midY))
                try? await Task.sleep(for: .milliseconds(300))
                pointer(off)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        let sidebar = counts["Sidebar", default: 0], slots = counts["PanelSlot", default: 0]
        let hovers = counts["SplitRowHover", default: 0]
        // each row lights on the way in and goes dark on the way out
        record(
            "splithoverquiet: the pointer in and out of 2 split rows redrew their fills \(hovers)x, the sidebar body \(sidebar)x, the live list \(slots)x",
            sidebar == 0 && hovers >= 4)
    }
}
#endif
