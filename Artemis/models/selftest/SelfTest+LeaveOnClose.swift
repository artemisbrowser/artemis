// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a Scout or incognito window over unsaved work waits for each page's leave prompt, and Stay leaves it as it was
    static func testLeaveOnClose(manager: TabManager) async {
        await testScoutLeave()
        await testIncognitoLeave()
        await testBackgroundTabLeave(manager)
    }

    /// `then` is script the page runs as it is asked
    private static func page(_ title: String, unsaved: Bool, colour: String = "#fff", then: String = "") -> String {
        """
        <title>\(title)</title><body style="background:\(colour)"><textarea></textarea><script>
        \(unsaved ? "addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = ''; \(then) })" : "")</script>
        """
    }

    private enum Tint: String {
        case green = "#6f6", blue = "#66f"
    }

    /// whether the page on screen in `tab`'s place is `tint` near its bottom left, clear of the question, dimmed or not
    private static func drawn(_ tab: BrowserTab, _ tint: Tint, in window: NSWindow) -> (ok: Bool, seen: [Int]) {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let page = window.convertToScreen(tab.webView.convert(tab.webView.bounds, to: nil))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let spot = CGRect(x: page.minX + 60, y: top - page.minY - 64, width: 4, height: 4)
        guard let image = createImage?(spot, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 4)?.takeRetainedValue()
        else { return (false, []) }
        var data = [UInt8](repeating: 0, count: 4)
        CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let seen = data.prefix(3).map(Int.init), lit = tint == .green ? seen[1] : seen[2]
        return (lit > 120 && lit > seen[0] + 40 && lit > (tint == .green ? seen[2] : seen[1]) + 40, seen)
    }

    private static func recordDrawn(_ name: String, _ tab: BrowserTab, _ tint: Tint, in window: NSWindow) async {
        await settle(.seconds(2)) { drawn(tab, tint, in: window).ok }
        // past the question's own fade
        try? await Task.sleep(for: .milliseconds(400))
        let now = drawn(tab, tint, in: window)
        record(name, now.ok && asks(tab), "\(now.seen), asking \(asks(tab))")
    }

    private static func write(_ text: String, in tab: BrowserTab) async {
        _ = try? await tab.webView.evaluateJavaScript("document.querySelector('textarea').value = '\(text)'; 0")
    }

    private static func text(in tab: BrowserTab) async -> String? {
        (try? await tab.webView.evaluateJavaScript("document.querySelector('textarea').value")) as? String
    }

    private static func asks(_ tab: BrowserTab) -> Bool { tab.pendingDialog?.kind == .leaveConfirm }

    private static func openScout(unsaved: Bool) async -> (window: NSWindow, manager: TabManager, tab: BrowserTab)? {
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        ScoutWindow.open(URL(string: "about:blank")!)
        guard let window = await scoutArrival(after: known), let scout = BrowserWindows.shared.manager(for: window),
            let tab = scout.selectedTab
        else { return nil }
        await load(tab, html: page("Scouted", unsaved: unsaved), at: "https://scout.leave.example/")
        return (window, scout, tab)
    }

    private static func testScoutLeave() async {
        guard let (window, scout, tab) = await openScout(unsaved: true) else { return record("leave: a Scout opens", false) }
        defer { window.close() }
        await write("half a message", in: tab)
        window.performClose(nil)
        await settle(.seconds(5)) { asks(tab) || !window.isVisible }
        let asked = asks(tab) && window.isVisible, first = tab.pendingDialog?.asked
        record("leave: closing a Scout over unsaved work asks first", asked)
        guard asked else { return }

        window.performClose(nil)
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "leave: closing it again while it asks keeps the one question",
            window.isVisible && asks(tab) && tab.pendingDialog?.asked == first)

        tab.answerDialog(false)
        // past the wait after which a page that never answered is closed
        try? await Task.sleep(for: .milliseconds(3500))
        let kept = await text(in: tab)
        record(
            "leave: Stay keeps the Scout, its page and what was typed",
            window.isVisible && scout.selectedTab === tab && tab.pendingDialog == nil && kept == "half a message", kept ?? "no page")

        window.performClose(nil)
        await settle(.seconds(5)) { asks(tab) }
        let again = asks(tab)
        tab.answerDialog(true)
        await settle(.seconds(5)) { !window.isVisible }
        record("leave: after Stay a Scout asks afresh, and Leave closes it", again && !window.isVisible)

        guard let clean = await openScout(unsaved: false) else { return record("leave: a second Scout opens", false) }
        clean.window.performClose(nil)
        await settle(.seconds(1)) { !clean.window.isVisible }
        record("leave: a Scout with nothing unsaved closes at once", !clean.window.isVisible)
        clean.window.close()

        guard let own = await openScout(unsaved: true) else { return record("leave: a third Scout opens", false) }
        own.tab.webViewDidClose(own.tab.webView)
        await settle(.seconds(1)) { !own.window.isVisible }
        record("leave: a page that closes itself takes its Scout along unasked", !own.window.isVisible)
        own.window.close()
    }

    private static func openIncognito() async -> (window: NSWindow, manager: TabManager)? {
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        IncognitoWindow.open()
        var found: NSWindow?
        await settle(.seconds(10)) {
            found = NSApp.windows.first {
                !known.contains(ObjectIdentifier($0)) && BrowserWindows.shared.manager(for: $0)?.kind == .incognito
            }
            return found != nil
        }
        guard let found, let manager = BrowserWindows.shared.manager(for: found) else { return nil }
        // SwiftUI goes on setting the window up after it registers
        try? await Task.sleep(for: .seconds(1))
        return (found, manager)
    }

    private static func testIncognitoLeave() async {
        guard let (window, manager) = await openIncognito() else { return record("leave: an incognito window opens", false) }
        defer { window.close() }
        var tabs: [BrowserTab] = []
        for (i, unsaved) in [true, false, true].enumerated() {
            let tab = manager.newTab(url: nil, select: true)
            let colour = [Tint.green.rawValue, "#fff", Tint.blue.rawValue][i]
            await load(tab, html: page("Tab \(i)", unsaved: unsaved, colour: colour), at: "https://tab\(i).leave.example/")
            await write("draft \(i)", in: tab)
            tabs.append(tab)
        }
        manager.isCommandBarVisible = false
        manager.focus(tabs[1])
        try? await Task.sleep(for: .seconds(1))
        let open = manager.currentSpace.tabs.map(\.id)
        func only(_ i: Int) -> Bool {
            window.isVisible && asks(tabs[i]) && manager.selectedTab === tabs[i]
                && tabs.indices.allSatisfy { $0 == i || tabs[$0].pendingDialog == nil }
        }

        window.performClose(nil)
        await settle(.seconds(5)) { asks(tabs[0]) || !window.isVisible }
        let first = only(0)
        record(
            "leave: closing an incognito window over unsaved work shows the first page that asks", first,
            "window open \(window.isVisible), asking \(tabs.map(asks)), shown \(tabs.firstIndex { $0 === manager.selectedTab } ?? -1)")
        guard first else { return }
        await recordDrawn("leave: the first page to ask is drawn behind its question", tabs[0], .green, in: window)
        tabs[0].answerDialog(true)
        await settle(.seconds(5)) { asks(tabs[2]) || !window.isVisible }
        record("leave: once that one lets go the next is shown and asks, one at a time", only(2))
        await recordDrawn("leave: the next page to ask is drawn behind its question", tabs[2], .blue, in: window)
        tabs[2].answerDialog(false)
        try? await Task.sleep(for: .milliseconds(3500))
        var kept: [String?] = []
        for tab in tabs { kept.append(await text(in: tab)) }
        record(
            "leave: Stay on the second keeps the window, every tab and what was typed",
            window.isVisible && manager.currentSpace.tabs.map(\.id) == open && kept == ["draft 0", "draft 1", "draft 2"]
                && tabs.allSatisfy { $0.pendingDialog == nil }, "\(kept)")

        manager.peek(URL(string: "about:blank")!)
        guard let peek = manager.peekTab else { return record("leave: a Peek opens", false) }
        await load(peek, html: page("Peeked", unsaved: true), at: "https://peek.leave.example/")
        window.performClose(nil)
        await settle(.seconds(5)) { asks(peek) || !window.isVisible }
        let onPeek = asks(peek) && manager.peekTab === peek && tabs.allSatisfy { $0.pendingDialog == nil }
        peek.answerDialog(true)
        await settle(.seconds(5)) { asks(tabs[0]) || !window.isVisible }
        record("leave: a Peek asks before the pages under it, which then ask clear of it", onPeek && only(0) && manager.peekTab == nil)
        tabs[0].answerDialog(true)
        await settle(.seconds(5)) { asks(tabs[2]) || !window.isVisible }
        let last = only(2)
        tabs[2].answerDialog(true)
        await settle(.seconds(5)) { !window.isVisible }
        record("leave: after Stay every page asks afresh, and Leave on all closes the window", last && !window.isVisible)

        guard let clean = await openIncognito() else { return record("leave: a second incognito window opens", false) }
        await load(clean.manager.newTab(url: nil, select: true), html: page("Clean", unsaved: false), at: "https://clean.leave.example/")
        clean.window.performClose(nil)
        await settle(.seconds(1)) { !clean.window.isVisible }
        record("leave: an incognito window with nothing unsaved closes at once", !clean.window.isVisible)
        clean.window.close()
    }

    /// a tab closed from the sidebar while another shows
    private static func testBackgroundTabLeave(_ manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("leave: a browser window", false) }
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        let draft = manager.newTab(url: nil, select: true)
        await load(draft, html: page("Draft", unsaved: true, colour: Tint.green.rawValue), at: "https://draft.leave.example/")
        await write("half a message", in: draft)
        // hangs the moment it is let go
        let hang = "setTimeout(() => { const end = Date.now() + 8000; while (Date.now() < end) {} }, 0)"
        let stuck = manager.newTab(url: nil, select: true)
        await load(stuck, html: page("Stuck", unsaved: true, then: hang), at: "https://stuck.leave.example/")
        let front = manager.newTab(url: nil, select: true)
        await load(front, html: page("Front", unsaved: false), at: "https://front.leave.example/")
        defer { for tab in [draft, stuck, front] { manager.close(tab, files: false) } }
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .seconds(1))
        func isOpen(_ tab: BrowserTab) -> Bool { manager.allTabs.contains { $0 === tab } }

        manager.requestClose(draft)
        await settle(.seconds(5)) { asks(draft) || !isOpen(draft) }
        record(
            "leave: closing a background tab over unsaved work shows it and asks", asks(draft) && manager.selectedTab === draft,
            "open \(isOpen(draft)), asking \(asks(draft)), shown \(manager.selectedTab === draft)")
        guard asks(draft) else { return }
        await recordDrawn("leave: a background tab is drawn behind its question", draft, .green, in: window)

        let question = draft.pendingDialog?.asked
        manager.requestClose(draft)
        draft.webView.reload()
        try? await Task.sleep(for: .milliseconds(3500))
        let one = asks(draft) && draft.pendingDialog?.asked == question
        draft.answerDialog(false)
        try? await Task.sleep(for: .milliseconds(500))
        let kept = await text(in: draft)
        record(
            "leave: a second close or a reload while it asks changes nothing, and Stay keeps what was typed",
            one && isOpen(draft) && draft.pendingDialog == nil && kept == "half a message", "one \(one), \(kept ?? "no page")")

        manager.focus(front)
        try? await Task.sleep(for: .milliseconds(500))
        manager.requestClose(draft)
        await settle(.seconds(5)) { asks(draft) || !isOpen(draft) }
        let again = asks(draft)
        draft.answerDialog(true)
        await settle(.seconds(3)) { !isOpen(draft) }
        record("leave: after Stay it asks afresh, and Leave closes it", again && !isOpen(draft))

        manager.focus(front)
        try? await Task.sleep(for: .milliseconds(500))
        let start = ContinuousClock.now
        manager.requestClose(stuck)
        await settle(.seconds(5)) { asks(stuck) || !isOpen(stuck) }
        let asked = asks(stuck) && isOpen(stuck)
        stuck.answerDialog(true)
        await settle(.seconds(3)) { !isOpen(stuck) }
        let took = ContinuousClock.now - start
        record(
            "leave: a background tab that hangs still gets its question, and Leave closes it while it hangs",
            asked && !isOpen(stuck) && took < .seconds(4), "asked \(asked), open \(isOpen(stuck)), \(took)")
    }
}
#endif
