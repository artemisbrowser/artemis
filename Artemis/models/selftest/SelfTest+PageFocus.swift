// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// A page mounted hidden or clear, as a warm one is, never takes the keyboard from the page the key window
    /// shows. A shown page takes it when it mounts, on a tab switch, in Peek and split panes, and when a released
    /// swipe brings it in.
    static func testPageFocus(manager: TabManager) async {
        let keyed = "<html><body><script>var keys = 0; addEventListener('keydown', () => keys++)</script></body></html>"
        guard let window = BrowserWindows.shared.window(of: manager), let served = serveLoopback(keyed) else {
            return record("page focus: the browser has a window and the page is served", false)
        }
        defer {
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
        }
        manager.isCommandBarVisible = false
        becomeKey(window)
        let previous = manager.selectedTabID, start = manager.currentSpace
        /// one of `tabs` is first responder and its page reads `document.hasFocus()` as true
        func focused(_ tabs: BrowserTab?...) async -> Bool {
            var has = false
            await settle {
                let tab = tabs.compactMap { $0 }.first { window.firstResponder === $0.webView }
                has = (try? await tab?.webView.evaluateJavaScript("document.hasFocus()") as? Bool) == true
                return has
            }
            return has
        }
        func keys(_ tab: BrowserTab) async -> Int { (try? await tab.webView.evaluateJavaScript("keys") as? Int) ?? -1 }

        let shown = manager.newTab(select: true, opensBar: false)
        await load(shown, html: keyed)
        let quiet = manager.newTab(select: false, opensBar: false)
        await load(quiet, html: keyed)
        let away = Space(name: "Focus probe", icon: "circle.fill")
        manager.spaces.append(away)
        let beyond = manager.newTab(select: false, in: away, opensBar: false)
        await load(beyond, html: keyed)

        let onMount = await focused(shown)
        record(
            "page focus: a page shown in the key window takes the keyboard",
            window.isKeyWindow && onMount, "key \(window.isKeyWindow), shown \(manager.selectedTab === shown)")

        let warm = WebHostView(frame: window.contentView?.bounds ?? .zero)
        warm.tab = quiet
        warm.isHidden = true
        (shown.webHost?.superview ?? window.contentView)?.addSubview(warm)
        let mounted = quiet.webView.superview === warm
        let stays = window.firstResponder === shown.webView
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                isARepeat: false, keyCode: 0
            ).map(window.sendEvent)
        }
        await settle { await keys(shown) + keys(quiet) > 0 }
        let toShown = await keys(shown), toQuiet = await keys(quiet)
        let kept = await focused(shown)
        warm.removeFromSuperview()
        record(
            "page focus: a hidden mount leaves the keyboard with the shown page, and a key press reaches only that page",
            window.isKeyWindow && mounted && stays && kept && toShown == 1 && toQuiet == 0,
            "key \(window.isKeyWindow), mounted \(mounted), stays \(stays), focus kept \(kept), keys to shown \(toShown), to hidden \(toQuiet)")

        let clear = WebHostView(frame: window.contentView?.bounds ?? .zero)
        clear.tab = quiet
        clear.alphaValue = 0
        (shown.webHost?.superview ?? window.contentView)?.addSubview(clear)
        let clearMounted = quiet.webView.superview === clear
        let clearStays = window.firstResponder === shown.webView
        clear.removeFromSuperview()
        record(
            "page focus: a warm mount left unhidden at zero opacity leaves the keyboard with the shown page",
            window.isKeyWindow && clearMounted && clearStays, "mounted \(clearMounted), stays \(clearStays)")

        manager.selectedTabID = quiet.id
        let toNew = await focused(quiet)
        manager.selectedTabID = shown.id
        let toWarm = await focused(shown)
        record(
            "page focus: a tab switch gives the keyboard to the page switched to, new or warm",
            window.isKeyWindow && toNew && toWarm, "new \(toNew), warm \(toWarm)")
        // straight back while the page it left still fades out, so its host was never hidden
        var raced = 0, held = 0
        for _ in 0..<3 where raced == 0 {
            try? await Task.sleep(for: .milliseconds(500))
            manager.selectedTabID = quiet.id
            let quick = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < quick, window.firstResponder !== quiet.webView { try? await Task.sleep(for: .milliseconds(5)) }
            // only a host left unhidden from before the switch until after it tests the race
            let host = shown.webHost, unhidden = host?.isHidden == false
            var hid = false
            let watch = host?.observe(\.isHidden) { view, _ in if view.isHidden { hid = true } }
            manager.selectedTabID = shown.id
            let back = await focused(shown)
            watch?.invalidate()
            let fading = unhidden && !hid && shown.webHost === host
            if fading { raced += 1 }
            if fading, back { held += 1 }
        }
        record(
            "page focus: a page switched back to while it still fades out takes the keyboard",
            window.isKeyWindow && raced > 0 && held == raced, "\(raced) raced, \(held) held")

        manager.peek(URL(string: "http://127.0.0.1:\(served.port)/peek")!)
        let peeked = await focused(manager.peekTab)
        manager.closePeek()
        _ = await focused(shown)
        let split = manager.createSplit([shown, quiet])
        let pane = await focused(shown, quiet)
        if let split { manager.dissolveSplit(split) }
        record(
            "page focus: a Peek's page and a split pane take the keyboard when they mount",
            window.isKeyWindow && peeked && split != nil && pane, "peek \(peeked), split \(split != nil), pane \(pane)")

        manager.selectedTabID = shown.id
        _ = await focused(shown)
        manager.selectSpace(away, animatePosition: false)
        let landed = await focused(beyond)
        record("page focus: a swipe's switch gives the keyboard to the page it brings in", window.isKeyWindow && landed, "landed \(landed)")

        manager.selectSpace(start, animatePosition: false)
        for tab in [shown, quiet, beyond] { manager.close(tab) }
        manager.deleteSpace(away)
        manager.undo.removeAllActions()
        manager.selectedTabID = previous
    }
}
#endif
