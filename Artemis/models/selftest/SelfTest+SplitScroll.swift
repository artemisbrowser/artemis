// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// A split pane keeps the paragraph it was read at while its space is away next door and comes back,
    /// whether it was read partway down or near the end of a page that rewraps with width.
    static func testSplitScroll(manager: TabManager) async {
        let words = String(repeating: "Words that wrap differently at every width of the pane. ", count: 12)
        let body = (0..<160).map { "<p id='p\($0)'>\($0) \(words)</p>" }.joined()
        guard let window = BrowserWindows.shared.window(of: manager),
            let served = serveLoopback("<html><body style='font:15px/1.4 sans-serif'>\(body)</body></html>")
        else { return record("split scroll: the browser has a window and the page is served", false) }
        manager.isCommandBarVisible = false
        becomeKey(window)
        let start = manager.currentSpace, previous = manager.selectedTabID
        let one = Space(name: "Split scroll one", icon: "circle.fill")
        let two = Space(name: "Split scroll two", icon: "circle.fill")
        manager.spaces += [one, two]
        func tab(_ name: String, in space: Space) async -> BrowserTab {
            let tab = manager.newTab(select: false, in: space, opensBar: false)
            let url = URL(string: "http://127.0.0.1:\(served.port)/\(name)")!
            tab.webView.load(URLRequest(url: url))
            await settle { tab.url == url && !tab.isLoading }
            return tab
        }
        let solo = await tab("Solo", in: one)
        let panes = [await tab("A", in: two), await tab("B", in: two)]
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.selectSpace(start, animatePosition: false)
            for tab in [solo] + panes { manager.close(tab) }
            for space in [one, two] { manager.deleteSpace(space) }
            manager.undo.removeAllActions()
            manager.selectedTabID = previous
        }
        manager.selectSpace(one, animatePosition: false)
        manager.selectedTabID = solo.id
        manager.selectSpace(two, animatePosition: false)
        _ = manager.createSplit(panes)
        manager.selectedTabID = panes[0].id
        try? await Task.sleep(for: .seconds(1))

        let pane = panes[0]
        /// the paragraph at the top of the pane's viewport
        func top() async -> Int {
            let js = "[...document.querySelectorAll('p')].findIndex(p => p.getBoundingClientRect().bottom > 1)"
            return (try? await pane.webView.evaluateJavaScript(js) as? Int) ?? -1
        }
        func away() async -> CGFloat {
            manager.selectSpace(one)
            try? await Task.sleep(for: .seconds(1.5))
            let width = pane.webView.frame.width
            manager.selectSpace(two)
            try? await Task.sleep(for: .seconds(1))
            return width
        }
        let half = pane.webView.frame.width
        for (name, paragraph) in [("partway down", 60), ("near the end", 150)] {
            _ = try? await pane.webView.evaluateJavaScript("document.getElementById('p\(paragraph)').scrollIntoView(); 0")
            try? await Task.sleep(for: .milliseconds(300))
            let before = await top()
            let awayWidth = await away()
            let after = await top()
            record(
                "split scroll: a pane read \(name) shows the same paragraph after its space is away and back",
                before == paragraph && after == before,
                "top p\(before) → p\(after); pane \(Int(half)) pt, \(Int(awayWidth)) pt while away")
        }
    }
}
#endif
