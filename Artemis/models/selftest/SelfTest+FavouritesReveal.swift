// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a space's favourites sit at the top of its own column and slide with it: between a profile with
    /// favourites and one without, each column's tabs stay where they rest in it, through a swipe
    /// held, released, let go short, and a switch by click
    static func testFavouritesReveal(manager: TabManager) async {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> })
        else { return record("favourites reveal: the window is up", false) }
        func lists() -> [NSScrollView] { views(host).compactMap { $0 as? NSScrollView }.filter { $0.bounds.height > 40 } }
        /// each column's tab list top edge in window points, origin bottom-left
        func tops() -> [ObjectIdentifier: CGFloat] {
            Dictionary(lists().map { (ObjectIdentifier($0), $0.convert($0.bounds, to: nil).maxY) }) { a, _ in a }
        }
        /// the live column's
        func liveTop() -> CGFloat {
            lists().first { views($0).contains { $0 is ScrollViewProbe.Probe } }.map { $0.convert($0.bounds, to: nil).maxY } ?? 0
        }
        let before = manager.sessionSnapshot()
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        let bare = manager.createProfile(name: "SelfTest Reveal", icon: "star")
        let other = manager.createSpace(name: "Reveal Bare", icon: "star", appearance: manager.currentSpace.appearance, profileID: bare.id)
        // the new space's tab opened the command bar, which a space switch leaves open
        manager.isCommandBarVisible = false
        let index = manager.spaces.count - 1
        let favoured = manager.spaces[index - 1]
        defer {
            manager.deleteSpace(other)
            manager.deleteProfile(bare)
            SessionStore.save(before)
            manager.reloadFromDisk()
            manager.isSidebarCollapsed = wasCollapsed
        }
        func land(on space: Space) async {
            manager.selectSpace(space)
            try? await Task.sleep(for: .milliseconds(700))
        }
        await land(on: favoured)
        if manager.essentials.isEmpty {
            let home = URL(string: "https://reveal.selftest.example/")!
            let tab = manager.newTab(url: nil, select: false)
            tab.webView.loadHTMLString("<html><title>Reveal</title><body>r</body></html>", baseURL: home)
            await settle { tab.url == home && !tab.isLoading }
            manager.toggleEssential(tab)
            try? await Task.sleep(for: .milliseconds(500))
        }
        let full = liveTop()
        await land(on: other)
        let none = liveTop()
        /// the most any column's list moved up or down while `change` plays out, sampled every 10 ms
        func moved(_ change: () -> Void) async -> CGFloat {
            let start = tops()
            change()
            var most: CGFloat = 0
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(10))
                for (list, top) in tops() {
                    if let was = start[list] { most = max(most, abs(top - was)) }
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
            return most
        }
        func drag(from slot: Int, toward next: Int) async -> [CGFloat] {
            let moves = await moved {
                manager.spacePagePosition = Double(slot + next) / 2
                manager.backdropPosition = Double(slot + next) / 2
            }
            return [moves] + tops().values.sorted()
        }
        func release(to slot: Int) {
            withAnimation(Motion.spaceColorSettle) { manager.backdropPosition = Double(slot) }
            withTransaction(.carouselSettle) { manager.spacePagePosition = Double(slot) }
        }
        /// the swipe's end: the model catches up once the strip is at rest
        func commit(_ space: Space) async -> CGFloat { await moved { manager.selectSpace(space) } }
        func shows(_ held: [CGFloat], _ top: CGFloat) -> Bool { held.dropFirst().contains { abs($0 - top) < 1 } }

        let growing = await drag(from: index, toward: index - 1)
        let grown = await moved { release(to: index - 1) }
        let jumpIn = await commit(favoured)
        let shrinking = await drag(from: index - 1, toward: index)
        let shrunk = await moved { release(to: index) }
        let jumpOut = await commit(other)
        record(
            "favourites reveal: halfway through a swipe each column's tabs sit where they rest, under its own favourites or at the top",
            none - full > 20 && [growing, shrinking].allSatisfy { $0[0] < 1 && shows($0, full) && shows($0, none) },
            "tab list top \(full) with favourites, \(none) without; held halfway in (moved, tops) \(growing), out \(shrinking)")
        record(
            "favourites reveal: a released swipe and its end move no column's tabs up or down",
            max(grown, shrunk, jumpIn, jumpOut) < 1,
            "moved: \(grown) settling in, \(shrunk) settling out; at the end \(jumpIn) in, \(jumpOut) out")

        _ = await drag(from: index, toward: index - 1)
        let backOut = await moved { release(to: index) }
        let restNone = liveTop()
        await land(on: favoured)
        _ = await drag(from: index - 1, toward: index)
        let backIn = await moved { release(to: index - 1) }
        let restFull = liveTop()
        record(
            "favourites reveal: a swipe let go short moves no column's tabs and rests where it began",
            max(backOut, backIn) < 1 && abs(restNone - none) < 1 && abs(restFull - full) < 1,
            "moved \(backOut) back out, \(backIn) back in; rests at \(restNone) for \(none), \(restFull) for \(full)")

        let out = await moved { manager.selectSpace(other) }
        let back = await moved { manager.selectSpace(favoured) }
        let rest = liveTop()
        record(
            "favourites reveal: a switch by click or shortcut slides the columns and moves no tabs up or down",
            max(out, back) < 1 && abs(rest - full) < 1,
            "moved \(out) out, \(back) back; rests at \(rest) for \(full)")
    }
}
#endif
