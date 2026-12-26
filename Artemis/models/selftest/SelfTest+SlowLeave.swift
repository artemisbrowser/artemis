// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// WebKit reports a page closed when it takes over 50 ms to answer a close; its unsaved work still gets its question
    static func testSlowLeave(manager: TabManager) async {
        let unsaved = "e.preventDefault(); e.returnValue = ''"
        /// `handler` is the page's `beforeunload`, nil for none
        func open(_ name: String, handler: String?) async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: true)
            manager.isCommandBarVisible = false
            let html = """
                <title>\(name)</title><textarea></textarea><script>
                const spin = ms => { const end = Date.now() + ms; while (Date.now() < end) {} }
                \(handler.map { "addEventListener('beforeunload', e => { \($0) })" } ?? "")</script>
                """
            await load(tab, html: html, at: "https://slow-\(name).example/")
            _ = try? await tab.webView.evaluateJavaScript("document.querySelector('textarea').value = 'half a message'; 0")
            return tab
        }
        func run(_ script: String, in tab: BrowserTab) async {
            _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => \(script)); 0")
            try? await Task.sleep(for: .milliseconds(30))
        }
        func asks(_ tab: BrowserTab) -> Bool { tab.pendingDialog?.kind == .leaveConfirm }
        func isOpen(_ tab: BrowserTab) -> Bool { manager.allTabs.contains { $0 === tab } }
        func close(_ tab: BrowserTab, busy ms: Int) async {
            if ms > 0 { await run("spin(\(ms))", in: tab) }
            manager.requestClose(tab)
            await settle(.seconds(2.5)) { asks(tab) || !isOpen(tab) }
        }
        func text(_ tab: BrowserTab) async -> String? {
            guard isOpen(tab) else { return nil }
            return try? await tab.webView.evaluateJavaScript("document.querySelector('textarea').value") as? String
        }
        func drop(_ tabs: BrowserTab...) { tabs.forEach { manager.close($0, files: false) } }

        for ms in [300, 1000] {
            for hidden in [false, true] {
                let tab = await open("\(hidden ? "hidden" : "shown")-\(ms)", handler: unsaved)
                let front = await open("front", handler: nil)
                manager.selectedTabID = hidden ? front.id : tab.id
                let unseen = { tab.webView.window == nil || tab.webView.isHiddenOrHasHiddenAncestor }
                await settle { unseen() == hidden }
                let placed = unseen() == hidden
                await close(tab, busy: ms)
                let asked = asks(tab) && isOpen(tab)
                tab.answerDialog(false)
                try? await Task.sleep(for: .milliseconds(500))
                let kept = await text(tab), open = manager.allTabs.count
                await close(tab, busy: ms)
                let again = asks(tab)
                tab.answerDialog(true)
                await settle(.seconds(2)) { !isOpen(tab) }
                try? await Task.sleep(for: .milliseconds(300))
                let gone = open - manager.allTabs.count, files = manager.closedTabs.count { $0.id == tab.id }
                record(
                    "slow leave: \(hidden ? "out of sight" : "on screen"), a page busy for \(ms) ms asks, Stay keeps it, Leave closes it",
                    placed && asked && kept == "half a message" && again && gone == 1 && files == 1,
                    "placed \(placed), asked \(asked), kept \(kept ?? "nothing"), asked again \(again), closed \(gone), filed \(files)")
                drop(tab, front)
            }
        }

        let late = await open("late", handler: unsaved)
        await close(late, busy: 0)
        let asked = asks(late), pid = late.webView.spiValue(forKey: "_webProcessIdentifier") as? pid_t ?? 0
        // the page's own process, so its reply to Stay comes after WebKit has given up on it
        let paused = pid > 1 && kill(pid, SIGSTOP) == 0
        late.answerDialog(false)
        try? await Task.sleep(for: .milliseconds(300))
        if paused { kill(pid, SIGCONT) }
        try? await Task.sleep(for: .milliseconds(300))
        let kept = await text(late)
        record(
            "slow leave: Stay keeps a page whose reply comes late", asked && paused && kept == "half a message",
            "asked \(asked), paused \(paused), kept \(kept ?? "nothing")")
        await run("window.close()", in: late)
        await settle { asks(late) }
        let asksItself = asks(late)
        late.answerDialog(true)
        await settle { !isOpen(late) }
        record(
            "slow leave: a page kept with Stay can still close itself, once its question is answered",
            kept != nil && asksItself && !isOpen(late), "asks \(asksItself), open \(isOpen(late))")
        drop(late)

        let limit = await open("limit", handler: unsaved)
        await close(limit, busy: 0)
        limit.answerDialog(false)
        try? await Task.sleep(for: .milliseconds(2400))
        await close(limit, busy: 1500)
        record("slow leave: the limit on a close turned down doesn't cut the next one short", asks(limit) && isOpen(limit))
        manager.requestClose(limit)
        try? await Task.sleep(for: .milliseconds(300))
        let held = asks(limit) && isOpen(limit)
        limit.answerDialog(false)
        try? await Task.sleep(for: .milliseconds(500))
        let keptOnce = await text(limit)
        record(
            "slow leave: closing again under the question leaves the answer to it",
            held && !asks(limit) && keptOnce == "half a message", "held \(held), asks \(asks(limit)), kept \(keptOnce ?? "nothing")")
        drop(limit)

        let plain = await open("plain", handler: nil)
        await run("spin(1000)", in: plain)
        manager.requestClose(plain)
        record("slow leave: a page with no beforeunload closes at once, busy or not", !isOpen(plain))
        drop(plain)

        let saved = await open("saved", handler: "")
        await close(saved, busy: 300)
        record("slow leave: a busy page with nothing unsaved closes unasked", !asks(saved) && !isOpen(saved))
        drop(saved)

        let own = await open("own", handler: nil)
        await run("window.close()", in: own)
        await settle { !isOpen(own) }
        record("slow leave: a page closes itself with window.close()", !isOpen(own))
        drop(own)

        let alerting = await open("alerting", handler: unsaved)
        await run("alert('hello')", in: alerting)
        await settle { alerting.pendingDialog != nil }
        await close(alerting, busy: 0)
        record("slow leave: a page held by its own alert still closes", !isOpen(alerting))
        drop(alerting)

        let stuck = await open("stuck", handler: unsaved)
        await run("spin(20000)", in: stuck)
        let start = ContinuousClock.now
        manager.requestClose(stuck)
        await settle(.seconds(6)) { !isOpen(stuck) }
        let took = ContinuousClock.now - start
        record(
            "slow leave: a page that never answers closes after 3 s",
            !isOpen(stuck) && took > .seconds(2.9) && took < .seconds(4), "\(took)")
        drop(stuck)
    }
}
#endif
