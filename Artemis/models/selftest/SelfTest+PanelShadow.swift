// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// closed over a narrow page, the agent panel rests where its shadow clears the page, and moves nothing else
    static func testPanelShadow(manager: TabManager) async {
        func find(_ view: NSView) -> NSView? {
            "\(type(of: view))".contains("ShellView<") ? view : view.subviews.lazy.compactMap(find).first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let frameView = window.contentView?.superview,
            let shell = find(frameView), shell.subviews.count >= 2
        else { return record("panel shadow: the shell is up", false) }
        let content = shell.subviews[0], panel = shell.subviews[1]
        let defaults = UserDefaults.standard
        let keys = ["agentPanelWidth", WindowChrome.edgeInsetKey, WindowChrome.sidebarOnRightKey]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        let frame = window.frame, collapsed = manager.isSidebarCollapsed
        defer {
            manager.endAgent()
            manager.isSidebarCollapsed = collapsed
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            window.setFrame(frame, display: true)
        }
        defaults.set(360.0, forKey: keys[0])
        defaults.set(WindowChrome.defaultEdgeInset, forKey: keys[1])
        manager.isSidebarCollapsed = false
        let rest = Motion.sidebarSpring.settlingDuration + 0.4
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func size(_ width: CGFloat) {
            window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: 700), display: true)
        }
        func casters(_ view: NSView) -> [PathShadow.CasterView] {
            (view as? PathShadow.CasterView).map { [$0] } ?? view.subviews.flatMap(casters)
        }
        let look = NSApp.appearance, page = manager.selectedTab == nil ? manager.newTab(url: nil, opensBar: false) : nil
        var opacities: [[Float]] = []
        await pause(rest)
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            NSApp.appearance = NSAppearance(named: name)
            await pause(0.5)
            opacities.append(casters(content).map(\.shadowLayer.shadowOpacity))
        }
        NSApp.appearance = look
        if let page { manager.close(page) }
        record(
            "panel shadow: the card keeps its shadow through a change of appearance", opacities == [[0.35], [0.35]], "\(opacities)")
        /// the panel's hover areas that reach inside the window
        func hovers(_ view: NSView) -> [String] {
            view.trackingAreas.compactMap { area in
                // the visible rect of a view that doesn't clip is the whole window's
                let own = area.options.contains(.inVisibleRect) ? view.visibleRect.intersection(view.bounds) : area.rect
                let inside = view.convert(own, to: shell).intersection(shell.bounds)
                return inside.width > 0 && inside.height > 0 ? "\(type(of: view)) \(inside)" : nil
            } + view.subviews.flatMap(hovers)
        }
        func inKeyLoop() -> Bool {
            var next = window.contentView?.nextValidKeyView
            for _ in 0..<300 {
                guard let view = next, view !== window.contentView else { return false }
                if view.isDescendant(of: panel) { return true }
                next = view.nextValidKeyView
            }
            return false
        }
        let reach = 3 * OverlayPanel.shadowRadius + OverlayPanel.shadowX

        for right in [false, true] {
            defaults.set(right, forKey: keys[2])
            let side = right ? "sidebar on the right" : "sidebar on the left"
            /// how far the panel is past the edge it slides in from
            func past() -> CGFloat { right ? -panel.frame.maxX : panel.frame.minX - shell.bounds.width }
            size(1100)
            await pause(rest)
            let page = content.frame, closed = past()
            record(
                "panel shadow: closed over a narrow page, its shadow clears the page (\(side))", closed >= reach, "\(closed) of \(reach)")
            let clicks = stride(from: CGFloat(20), to: frameView.bounds.height, by: 40).contains { y in
                frameView.hitTest(NSPoint(x: right ? 1 : 1099, y: y))?.isDescendant(of: panel) == true
            }
            let hover = hovers(panel), keyed = inKeyLoop()
            record(
                "panel shadow: closed, it takes no click, hover or key (\(side))", !clicks && hover.isEmpty && !keyed,
                "click \(clicks), hover \(hover), key \(keyed)")
            manager.showAgent()
            await pause(rest)
            let open = past(), beneath = content.frame
            manager.isAgentPanelVisible = false
            await pause(rest)
            record(
                "panel shadow: it opens to the window's edge and shuts to the same rest, over a page that stays put (\(side))",
                abs(open + 360) < 0.5 && beneath == page && content.frame == page && past() == closed,
                "open \(open), shut \(past()), page \(page) \(beneath) \(content.frame)")

            var nearest = CGFloat.infinity, margins: Set<Int> = [], rests: Set<CGFloat> = []
            for step in Array(0...15) + Array((0...15).reversed()) {
                size(1160 - CGFloat(step) * 4)
                shell.layoutSubtreeIfNeeded()
                nearest = min(nearest, past())
                margins.insert(Int((right ? content.frame.minX : shell.bounds.width - content.frame.maxX).rounded()))
                await pause(0.05)
                rests.insert(past())
                nearest = min(nearest, past())
            }
            record(
                "panel shadow: resizing across the docking width neither shows nor slides it, and the page keeps its margin (\(side))",
                nearest >= 0 && margins.count == 1 && rests.isSubset(of: [0, reach]),
                "nearest \(nearest), margins \(margins), rests \(rests)")
        }
    }
}
#endif
