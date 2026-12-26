// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// ⇧⌘T brings typed words back, whichever tab was on screen as they closed
    static func testTypedTextBack(manager: TabManager) async {
        guard let served = serveLoopback("<html><title>form</title><body><textarea></textarea></body></html>") else {
            return record("typed text: a served form", false)
        }
        defer {
            shutdown(served.socket, SHUT_RDWR)
            Darwin.close(served.socket)
        }
        func loaded(_ tab: BrowserTab?) async {
            await settle(.seconds(6)) { tab?.title == "form" && tab?.isLoading == false }
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(500))
        }
        func open(_ name: String) async -> BrowserTab {
            let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/\(name)")!, select: true)
            await loaded(tab)
            _ = try? await tab.webView.evaluateJavaScript(
                "document.querySelector('textarea').focus(); document.execCommand('insertText', false, 'typed \(name)'); 0")
            return tab
        }
        func tab(_ name: String) -> BrowserTab? { manager.allTabs.first { ($0.url ?? $0.pendingURL)?.path == "/\(name)" } }
        func text(_ name: String) async -> String {
            await settle(.seconds(4)) { tab(name) != nil }
            guard let tab = tab(name) else { return "no tab" }
            manager.focus(tab)
            await loaded(tab)
            return (try? await tab.webView.evaluateJavaScript("document.querySelector('textarea').value")) as? String ?? "no page"
        }

        let one = await open("one")
        manager.requestClose(one)
        await settle(.seconds(4)) { tab("one") == nil }
        try? await Task.sleep(for: .milliseconds(1500))
        manager.reopenLastClosedTab()
        let alone = await text("one")
        record("typed text: ⇧⌘T brings back what was typed in the tab on screen", alone == "typed one", "'\(alone)'")

        let quick = await open("quick")
        manager.requestClose(quick)
        await settle(.seconds(4)) { tab("quick") == nil }
        try? await Task.sleep(for: .milliseconds(100))
        manager.reopenLastClosedTab()
        let soon = await text("quick")
        record("typed text: ⇧⌘T a moment after the close brings it back too", soon == "typed quick", "'\(soon)'")

        let names = ["first", "second", "third"]
        var batch: [BrowserTab] = []
        for name in names { batch.append(await open(name)) }
        manager.clearSelection()
        for tab in batch where !manager.selection.contains(tab.id) { manager.toggleSelection(tab) }
        manager.closeSelection()
        await settle(.seconds(4)) { names.allSatisfy { tab($0) == nil } }
        try? await Task.sleep(for: .milliseconds(1500))
        manager.reopenLastClosedTab()
        var back: [String] = []
        for name in names { back.append(await text(name)) }
        record("typed text: three tabs closed together all bring it back", back == names.map { "typed \($0)" },
            back.joined(separator: ", "))

        for name in names + ["one", "quick"] {
            if let tab = tab(name) { manager.close(tab, files: false) }
        }
    }
}
#endif
