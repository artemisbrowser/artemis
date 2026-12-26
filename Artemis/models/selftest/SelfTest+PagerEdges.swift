// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// rows fade at the sides of a moving strip: the mask holds still against the slide, comes and goes once,
    /// and is off at rest, for the spaces on either side of the window and for the Library
    static func testPagerEdges(manager: TabManager) async {
        // the Library's strip holds the space pager, so it comes first and the spaces' last
        func pagers(_ view: NSView) -> [NSView] { SpaceStripProbe.pagers(in: view) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            pagers(content).count > 1
        else { return record("pager edges: the window and both pagers are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed, origin = manager.currentSpace
        let wasRight = UserDefaults.standard.object(forKey: WindowChrome.sidebarOnRightKey)
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = false
        manager.isCommandBarVisible = false
        UserDefaults.standard.set(false, forKey: WindowChrome.sidebarOnRightKey)
        let space = manager.createSpace(
            name: "Pager edges", icon: "hand.draw", appearance: origin.appearance, profileID: origin.profileID)
        defer {
            manager.isLibraryOpen = false
            manager.selectSpace(origin)
            manager.deleteSpace(space)
            manager.isSidebarCollapsed = wasCollapsed
            UserDefaults.standard.set(wasRight, forKey: WindowChrome.sidebarOnRightKey)
        }
        func atRest() -> Bool {
            guard let page = SpaceStripProbe(in: content)?.position(set: true) else { return false }
            return pagers(content).allSatisfy { $0.layer?.mask == nil } && abs(page - manager.spacePagePosition) < 0.01
                && page == page.rounded() && pagers(content).first?.layer?.sublayerTransform.m41 == 0
        }

        /// what a slide shows: samples with the mask on, its furthest from the clip, the least it lets through at
        /// each edge and in the middle, and how often the fade turns from coming to going or back
        func watch(_ pager: NSView?, for time: Double = 0.9) async -> (on: Int, drift: CGFloat, edges: [CGFloat], middle: CGFloat, turns: Int) {
            var on = 0, drift: CGFloat = 0, edges: [CGFloat] = [1, 1], middle: CGFloat = 1, turns = 0, last: CGFloat = 1, way: CGFloat = 0
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < time {
                if let layer = pager?.layer, let mask = layer.mask as? CAGradientLayer,
                    let strip = layer.presentation(), let shown = mask.presentation(), let colours = shown.colors as? [CGColor]
                {
                    on += 1
                    drift = max(drift, abs(strip.sublayerTransform.m41 + shown.frame.minX - strip.bounds.minX), abs(shown.bounds.width - strip.bounds.width))
                    let left = colours.first?.alpha ?? 1
                    edges = [min(edges[0], left), min(edges[1], colours.last?.alpha ?? 1)]
                    middle = min(middle, colours[colours.count / 2 - 1].alpha, colours[colours.count / 2].alpha)
                    if abs(left - last) > 0.02 {
                        if way != 0, (left - last).sign != way.sign { turns += 1 }
                        (way, last) = (left - last, left)
                    }
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            return (on, drift, edges, middle, turns)
        }
        func check(_ name: String, _ pager: NSView?, _ move: () -> Void) async {
            let still = atRest()
            move()
            let seen = await watch(pager)
            await settle { atRest() }
            let fades = seen.on > 5 && seen.edges.max()! < 0.05 && seen.middle > 0.99 && seen.turns == 1 && seen.drift < 0.5
            record(
                "pager edges: \(name) fades both sides once, held at the clip's edges, and none at rest",
                still && atRest() && (Motion.reduceMotion ? seen.on == 0 : fades),
                "\(seen), at rest before \(still) after \(atRest())")
        }

        await settle { atRest() }
        manager.selectSpace(space)
        try? await Task.sleep(for: .milliseconds(900))
        await check("a switch", pagers(content).last) { manager.cycleSpace(by: -1) }
        await check("a switch back", pagers(content).last) { manager.selectSpace(space) }

        let page = manager.spacePagePosition
        manager.spacePagePosition = page - 0.4
        let held = await watch(pagers(content).last, for: 0.3)
        record(
            "pager edges: a strip held between two spaces keeps both sides faded",
            Motion.reduceMotion ? held.on == 0 : held.on > 5 && held.edges.max()! < 0.01 && held.middle > 0.99 && held.drift < 0.5,
            "\(held)")
        manager.spacePagePosition = page
        await settle { atRest() }
        record("pager edges: a strip put back by the finger has no fade", atRest())

        await check("the Library", pagers(content).first) { withAnimation(Motion.library) { manager.isLibraryOpen = true } }
        await check("the Library leaving", pagers(content).first) { withAnimation(Motion.library) { manager.isLibraryOpen = false } }

        UserDefaults.standard.set(true, forKey: WindowChrome.sidebarOnRightKey)
        try? await Task.sleep(for: .seconds(1))
        await check("a switch in a sidebar on the right", pagers(content).last) { manager.cycleSpace(by: -1) }
        await check("the Library in a sidebar on the right", pagers(content).first) {
            withAnimation(Motion.library) { manager.isLibraryOpen = true }
        }
    }
}
#endif
