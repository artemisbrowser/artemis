// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the page menu's Search with …, for text selected in the page, in a field and in a frame of another origin
    static func testSearchSelection(manager: TabManager) async {
        let profile = manager.currentProfile, engine = profile.searchEngine, custom = Bangs.custom
        // a test engine, so the opened tab loads nothing off the machine
        Bangs.setCustom(custom + [Bang(trigger: "selectiontest", name: "Test", template: "https://search.selftest.example/?q={q}")])
        profile.searchEngine = .bang("selectiontest")
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        defer {
            manager.close(tab, files: false)
            profile.searchEngine = engine
            Bangs.setCustom(custom)
        }
        let look = "position:absolute;left:0;margin:0;border:0;padding:0;font:60px/100px Menlo"
        await load(tab, html: """
            <body style="margin:0"><p style="\(look);top:0">pageword</p><input style="\(look);top:100px" value="fieldword">
            <iframe sandbox style="\(look);top:200px;width:400px;height:100px"
            srcdoc="<body style='margin:0;font:60px/100px Menlo'>frameword"></iframe>
            """)
        let board = NSPasteboard.general.changeCount
        var opened: [String] = []
        for y in [50.0, 150, 250] {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .milliseconds(500))
            try? AgentInput.click(at: CGPoint(x: 100, y: y), count: 2, in: tab.webView)
            try? await Task.sleep(for: .milliseconds(300))
            let before = Set(manager.allTabs.map(\.id))
            _ = tab.webView.perform(Selector(("searchSelection")))
            await settle { manager.allTabs.contains { !before.contains($0.id) } }
            let made = manager.allTabs.first { !before.contains($0.id) }
            opened.append((made?.lastAttemptedURL ?? made?.pendingURL)?.query() ?? "nothing")
            if let made { manager.close(made, files: false) }
        }
        record(
            "search selection: Search with … takes the word selected in the page, in a field and in a frame",
            opened == ["q=pageword", "q=fieldword", "q=frameword"], "\(opened)")
        record("search selection: it leaves the clipboard alone", NSPasteboard.general.changeCount == board)
    }
}
#endif
