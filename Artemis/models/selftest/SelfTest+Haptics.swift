// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// trackpad taps: one per landing spot a dragged tab passes, one when a swipe passes the point
    /// where letting go switches space; each Settings switch silences its own, and both start on
    static func testHaptics(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content)
        else { return record("haptics: the window and its sidebar are up", false) }
        let keys = [Haptics.reorderKey, Haptics.spaceSwitchKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let origin = manager.currentSpace
        let space = manager.createSpace(
            name: "Haptics", icon: "hand.tap", appearance: origin.appearance, profileID: origin.profileID)
        manager.isCommandBarVisible = false
        defer {
            manager.deleteSpace(space)
            manager.selectSpace(origin, animatePosition: false)
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
            manager.isSidebarCollapsed = wasCollapsed
        }
        let titles = (1...5).map { "Haptic row \($0)" }
        for title in titles {
            let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
            tab.webView.loadHTMLString(
                "<title>\(title)</title>", baseURL: URL(string: "https://haptics.selftest.example/")!)
        }

        // a labelled full-width sidebar row's frame, in screen points (y up)
        func rowFrame(_ label: String) -> CGRect? {
            func visit(_ e: NSObject, _ depth: Int) -> CGRect? {
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                guard depth < 60 else { return nil }
                if ax("accessibilityLabel") as? String == label, let f = (ax("accessibilityFrame") as? NSValue)?.rectValue,
                    f.width > 120
                {
                    return f
                }
                return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                    .compactMap { ($0 as? NSObject).flatMap { visit($0, depth + 1) } }.first
            }
            return visit(content, 0)
        }
        await settle(.seconds(5)) { titles.allSatisfy { rowFrame($0) != nil } }
        func send(_ type: NSEvent.EventType, _ screen: CGPoint) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            else { return }
            NSApp.sendEvent(event)
        }
        func plays(_ key: String) -> Int { Haptics.played.filter { $0 == key }.count }
        /// drags the top test row down past the others, then holds it still short of a merge dwell
        func dragDown() async -> (moving: Int, holding: Int) {
            let frames = titles.compactMap(rowFrame)
            guard let top = frames.max(by: { $0.midY < $1.midY }), let bottom = frames.min(by: { $0.midY < $1.midY })
            else { return (-1, -1) }
            Haptics.played = []
            var at = CGPoint(x: top.midX, y: top.midY)
            send(.leftMouseDown, at)
            while at.y > bottom.midY {
                at.y -= 4
                send(.leftMouseDragged, at)
                try? await Task.sleep(for: .milliseconds(16))
            }
            let moving = plays(Haptics.reorderKey)
            for _ in 0..<6 {
                send(.leftMouseDragged, at)
                try? await Task.sleep(for: .milliseconds(16))
            }
            let holding = plays(Haptics.reorderKey) - moving
            send(.leftMouseUp, at)
            try? await Task.sleep(for: .milliseconds(600))
            return (moving, holding)
        }
        func swipe(_ dx: Int32, moves: Int = 12, every gap: Duration = .milliseconds(12)) async -> (
            taps: Int, switched: Bool
        ) {
            let before = manager.selectedSpaceID
            Haptics.played = []
            await trackpadSwipe(moves: Array(repeating: dx, count: moves), over: host, in: window, every: gap)
            return (plays(Haptics.spaceSwitchKey), manager.selectedSpaceID != before)
        }

        let drag = await dragDown()
        record(
            "haptics: a dragged tab taps once per landing spot it passes, and none while held still",
            (3...6).contains(drag.moving) && drag.holding == 0,
            "\(drag.moving) passing \(titles.count - 1) rows, \(drag.holding) held")
        // the test space is last, so a finger moving right reveals the one before it
        let short = await swipe(2)
        let full = await swipe(20)
        record(
            "haptics: a swipe taps once as it passes the point where letting go switches space; one short of it does neither",
            short == (0, false) && full == (1, true), "short \(short), full \(full)")

        UserDefaults.standard.set(false, forKey: Haptics.spaceSwitchKey)
        let silentSwipe = await swipe(-20)
        UserDefaults.standard.set(false, forKey: Haptics.reorderKey)
        let silentDrag = await dragDown()
        record(
            "haptics: each switch off silences its own taps, and the swipe still switches space",
            silentSwipe == (0, true) && manager.currentSpace.id == space.id && silentDrag.moving == 0
                && Haptics.played.isEmpty,
            "swipe \(silentSwipe), drag \(silentDrag)")

        UserDefaults.standard.removeObject(forKey: Haptics.spaceSwitchKey)
        let flick = await swipe(6, moves: 5, every: .milliseconds(8))
        record(
            "haptics: a quick short flick that switches space taps once as it lets go; a fast swipe past the point taps only once",
            flick == (1, true) && full == (1, true), "flick \(flick), full \(full)")

        let found = await SettingsSearch.shared.search("haptic feedback")
        record(
            "haptics: Settings search finds every switch",
            Set(found.prefix(3)) == [.hapticsReorder, .hapticsSpaceSwitch, .hapticsResizeStep], "\(found.prefix(4))")
    }
}
#endif
