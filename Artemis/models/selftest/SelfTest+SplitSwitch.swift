// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// A switch into a space whose shown tab is a split draws the split from its first frame: no pane's page
    /// ever shows at the card's full width on the way in, whether the switch is a released swipe or a click,
    /// from a single page or another split, and with the panes asleep.
    static func testSplitSwitch(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager),
            let served = serveLoopback("<html><body style='background:#8ac'><h1>pane</h1></body></html>")
        else { return record("split switch: the browser has a window and the page is served", false) }
        manager.isCommandBarVisible = false
        becomeKey(window)
        let start = manager.currentSpace, previous = manager.selectedTabID
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        func space(_ name: String) -> Space {
            let space = Space(name: name, icon: "circle.fill")
            manager.spaces.append(space)
            return space
        }
        func tab(_ name: String, in space: Space) async -> BrowserTab {
            let tab = manager.newTab(select: false, in: space, opensBar: false)
            let url = URL(string: "http://127.0.0.1:\(served.port)/\(name)")!
            tab.webView.load(URLRequest(url: url))
            await settle { tab.url == url && !tab.isLoading }
            return tab
        }
        // single, split, split, single: each switch below lands next door
        let one = space("Split switch one"), two = space("Split switch two")
        let three = space("Split switch three"), four = space("Split switch four")
        let solo = await tab("Solo", in: one), last = await tab("Last", in: four)
        let pairs = [await tab("A1", in: two), await tab("A2", in: two)]
        let others = [await tab("B1", in: three), await tab("B2", in: three)]
        let made = [solo, last] + pairs + others
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.selectSpace(start, animatePosition: false)
            for tab in made { manager.close(tab) }
            for space in [one, two, three, four] { manager.deleteSpace(space) }
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
            manager.isSidebarCollapsed = wasCollapsed
        }
        func split(_ tabs: [BrowserTab], in space: Space) {
            manager.selectSpace(space, animatePosition: false)
            _ = manager.createSplit(tabs)
            manager.selectedTabID = tabs[0].id
        }
        split(pairs, in: two)
        split(others, in: three)
        guard two.splitGroup(containing: pairs[0].id) != nil, three.splitGroup(containing: others[0].id) != nil else {
            return record("split switch: two splits were made", false)
        }
        for (space, tab) in [(one, solo), (four, last)] {
            manager.selectSpace(space, animatePosition: false)
            manager.selectedTabID = tab.id
        }

        /// the width a page shows at in this window, nil while it is off screen, hidden or clear
        func shownWidth(_ tab: BrowserTab) -> CGFloat? {
            let view = tab.webView
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
            var alpha: CGFloat = 1
            for v in sequence(first: view as NSView, next: { $0.superview }) {
                alpha *= v.alphaValue * CGFloat(v.layer?.opacity ?? 1)
            }
            return alpha > 0.05 ? view.convert(view.bounds, to: nil).width : nil
        }
        /// frames over the switch: drawn as panes side by side, as one full-width page, or neither yet
        struct Frames { var panes = 0, full = 0, neither = 0, first = "" }
        func watch(_ tabs: [BrowserTab], card: CGFloat, for seconds: Double, switching: () -> Void) async -> Frames {
            var frames = Frames()
            switching()
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < seconds {
                try? await Task.sleep(for: .milliseconds(8))
                let widths = tabs.map(shownWidth)
                let state: String
                if widths.contains(where: { ($0 ?? 0) > card * 0.9 }) {
                    state = "full"
                    frames.full += 1
                } else if tabs.count > 1, widths.allSatisfy({ $0.map { $0 < card * 0.7 } ?? false }) {
                    state = "panes"
                    frames.panes += 1
                } else {
                    state = "neither"
                    frames.neither += 1
                }
                if frames.first.isEmpty, state != "neither" { frames.first = state }
            }
            return frames
        }
        func index(_ space: Space) -> Int { manager.spaces.firstIndex { $0 === space } ?? 0 }
        func swipe(to space: Space) { manager.selectSpace(space, animatePosition: false) }
        func land(on space: Space) async {
            manager.selectSpace(space, animatePosition: false)
            try? await Task.sleep(for: .milliseconds(700))
        }
        func line(_ f: Frames) -> String { "first \(f.first), panes \(f.panes), full \(f.full), neither \(f.neither)" }

        manager.selectSpace(one, animatePosition: false)
        try? await Task.sleep(for: .seconds(1))
        let card = shownWidth(solo) ?? 0
        emit("note split switch: card \(Int(card)) pt")

        // a released swipe holds the incoming page for the slide (~0.45 s) before the space commits
        let fromSingle = await watch(pairs, card: card, for: 0.45) { swipe(to: two) }
        await land(on: two)
        let settled = await watch(pairs, card: card, for: 0.1) {}
        record(
            "split switch: a swipe from a single page draws the incoming split's panes from its first frame",
            card > 0 && fromSingle.full == 0 && fromSingle.first == "panes" && settled.panes > 0 && settled.full == 0,
            "swipe \(line(fromSingle)); settled \(line(settled))")

        let fromSplit = await watch(others, card: card, for: 0.45) { swipe(to: three) }
        await land(on: three)
        record(
            "split switch: a swipe from one split to another draws the incoming panes from its first frame",
            fromSplit.full == 0 && fromSplit.first == "panes", line(fromSplit))

        let toSingle = await watch([last], card: card, for: 0.45) { swipe(to: four) }
        await land(on: four)
        record(
            "split switch: a swipe from a split to a single page shows that page at full width",
            toSingle.full > 0 && toSingle.first == "full" && toSingle.panes == 0, line(toSingle))

        await land(on: one)
        let clicked = await watch(pairs, card: card, for: 0.45) { manager.selectSpace(two) }
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "split switch: a click into a split's space draws its panes from the first frame",
            clicked.full == 0 && clicked.first == "panes", line(clicked))

        /// which of the split's pages has the keyboard
        func keyed() -> String { pairs.firstIndex { window.firstResponder === $0.webView }.map { "A\($0 + 1)" } ?? "neither" }
        becomeKey(window)
        var back: [String] = []
        for pane in pairs {
            await land(on: two)
            manager.selectedTabID = pane.id
            await land(on: one)
            await land(on: two)
            back.append(keyed())
        }
        record("split switch: back on a split, the keyboard is in the pane chosen before", back == ["A1", "A2"], "\(back)")
        manager.selectedTabID = pairs[0].id
        await settle { keyed() == "A1" }
        let chosen = keyed()
        manager.isFindBarVisible = true
        await settle { window.firstResponder is NSText }
        let typing = window.firstResponder is NSText
        manager.selectedTabID = pairs[1].id
        try? await Task.sleep(for: .milliseconds(400))
        let stillTyping = window.firstResponder is NSText
        manager.isFindBarVisible = false
        record(
            "split switch: a pane chosen without a click gets the keyboard, unless a field has it",
            chosen == "A1" && typing && stillTyping, "chose A1, got \(chosen); find bar had it \(typing), kept it \(stillTyping)")

        await land(on: one)
        try? await Task.sleep(for: .milliseconds(300))
        for tab in pairs { tab.hibernate() }
        let slept = pairs.filter(\.isHibernated).count
        let asleep = await watch(pairs, card: card, for: 0.45) { swipe(to: two) }
        await land(on: two)
        record(
            "split switch: a swipe into a split whose panes are asleep draws both panes in place, never one at full width",
            slept == 2 && asleep.full == 0 && asleep.first == "panes", "asleep \(slept)/2, \(line(asleep))")
    }
}
#endif
