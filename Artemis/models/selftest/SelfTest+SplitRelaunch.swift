// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// only when named, twice, with a.html and b.html served on 127.0.0.1:47851 from outside so the restored panes
    /// can load before the suite starts: the first launch leaves a split read partway down and near the end and quits
    /// keeping its window; the second checks each pane comes back at its paragraph
    static func testSplitRelaunch(manager: TabManager) async {
        let defaults = UserDefaults.standard, key = "selftestSplitRelaunch"
        /// the paragraph at the top of a pane's viewport
        func top(_ tab: BrowserTab) async -> Int {
            let js = "[...document.querySelectorAll('p')].findIndex(p => p.getBoundingClientRect().bottom > 1)"
            return (try? await tab.webView.evaluateJavaScript(js) as? Int) ?? -1
        }
        guard let saved = defaults.dictionary(forKey: key) else {
            manager.isCommandBarVisible = false
            let space = manager.createSpace(
                name: "Split relaunch", icon: "circle.fill", appearance: manager.currentSpace.appearance,
                profileID: manager.currentProfile.id)
            var panes: [BrowserTab] = []
            for name in ["a", "b"] {
                let url = URL(string: "http://127.0.0.1:47851/\(name).html")!
                let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
                tab.webView.load(URLRequest(url: url))
                await settle(.seconds(5)) { tab.url == url && !tab.isLoading }
                panes.append(tab)
            }
            manager.selectSpace(space, animatePosition: false)
            _ = manager.createSplit(panes)
            manager.selectedTabID = panes[0].id
            try? await Task.sleep(for: .seconds(1))
            let paragraphs = [150, 60]
            for (tab, paragraph) in zip(panes, paragraphs) {
                _ = try? await tab.webView.evaluateJavaScript("document.getElementById('p\(paragraph)').scrollIntoView(); 0")
            }
            try? await Task.sleep(for: .milliseconds(500))
            var tops: [Int] = []
            for tab in panes { tops.append(await top(tab)) }
            manager.saveNow()
            defaults.set(
                [
                    "space": space.id.uuidString, "panes": panes.map(\.id.uuidString), "tops": tops,
                    "widths": panes.map { Double($0.webView.frame.width) },
                ], forKey: key)
            emit("split relaunch: tops \(tops) left open for the relaunch")
            // the quit keeps the windows only with NSQuitAlwaysKeepsWindows set before this launch, as the script does
            NSApp.terminate(nil)
            while true { try? await Task.sleep(for: .seconds(1)) }
        }
        defaults.removeObject(forKey: key)
        let ids = (saved["panes"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        let tops = saved["tops"] as? [Int] ?? []
        let widths = saved["widths"] as? [Double] ?? []
        let space = manager.spaces.first { $0.id.uuidString == saved["space"] as? String }
        let panes = ids.compactMap { id in space?.tabs.first { $0.id == id } }
        defer { if let space { manager.deleteSpace(space) } }
        let shown = manager.currentSpace === space
        await settle(.seconds(10)) { panes.count == 2 && panes.allSatisfy { $0.url != nil && !$0.isLoading && $0.pendingURL == nil } }
        try? await Task.sleep(for: .seconds(1))
        for (index, tab) in panes.enumerated() {
            let after = await top(tab)
            let before = index < tops.count ? tops[index] : -1
            let width = index < widths.count ? Int(widths[index]) : -1
            record(
                "split relaunch: a pane read at p\(before) comes back at that paragraph after a relaunch",
                shown && before == [150, 60][index] && after == before,
                "space shown \(shown), top p\(before) → p\(after); pane \(width) pt, \(Int(tab.webView.frame.width)) pt after")
        }
        if panes.count != 2 { record("split relaunch: the split's two panes come back", false, "\(panes.count) found") }
    }
}
#endif
