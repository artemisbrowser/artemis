// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a middle click posted through NSApp onto the tab list closes the hovered row as its close button
    /// would. The hover is set directly: an offscreen pointer can't move SwiftUI's tracking areas
    static func testSidebarMiddleClick(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let host = sidebarHost(in: root)
        else { return record("middleclick: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let plain = manager.newTab(url: nil, select: false)
        let pinned = manager.newTab(url: nil, select: false)
        await navigate(pinned, to: URL(string: "https://middleclick.selftest.example/")!)
        manager.togglePin(pinned)
        let favourite = manager.newTab(url: nil, select: false)
        await navigate(favourite, to: URL(string: "https://middleclick-favourite.selftest.example/")!)
        manager.toggleEssential(favourite)
        let selected = manager.selectedTabID
        defer {
            manager.hoveredRow = nil
            if favourite.isEssential { manager.toggleEssential(favourite) }
            for tab in [plain, pinned, favourite] where manager.tabs.contains(where: { $0 === tab }) { manager.close(tab) }
            manager.selectedTabID = selected
            manager.isSidebarCollapsed = wasCollapsed
        }
        try? await Task.sleep(for: .milliseconds(400))

        let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
        let hit = root.superview?.hitTest(point).map { String(describing: type(of: $0)) } ?? "nothing"
        func click(_ button: Int64, over tab: BrowserTab?) async {
            manager.hoveredRow = tab
            for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                guard let made = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .otherMouseUp ? 0 : 1)?.cgEvent
                else { continue }
                made.setIntegerValueField(.mouseEventButtonNumber, value: button)
                if let event = NSEvent(cgEvent: made) { NSApp.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        let open = { (tab: BrowserTab) in manager.tabs.contains { $0 === tab } }

        await click(2, over: nil)
        await click(4, over: plain)
        let spared = open(plain)
        await click(2, over: plain)
        let closed = !open(plain)
        record("middleclick: a middle click closes the hovered tab row, and only a middle click on a row",
            spared && closed, "spared \(spared), closed \(closed), over \(hit)")

        await click(2, over: pinned)
        let kept = open(pinned) && pinned.isPinned && pinned.pendingURL != nil
        await click(2, over: pinned)
        let archived = !open(pinned)
        record("middleclick: an open pinned row closes and keeps its pin, a sleeping one is archived, as its button does",
            kept && archived, "kept \(kept), archived \(archived), over \(hit)")

        await click(2, over: favourite)
        let home = favourite.isEssential && manager.allTabs.contains { $0 === favourite } && favourite.pendingURL != nil
        record("middleclick: a middle click on a favourite sends it home and keeps it in the grid",
            home, "favourite \(favourite.isEssential), asleep \(favourite.pendingURL != nil)")
    }
}
#endif
