// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a page that plays by key and mouse: no beep at the keys it reads, and the mouse is its own only
    /// from a click to the next Esc, prompt, sheet, lock or change of tab
    static func testGameInput(manager: TabManager) async {
        guard let window = mainWindow() else { return record("game input: a window", false) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(10)) { NSApp.isActive && window.isKeyWindow }
        guard window.isKeyWindow else { return record("game input: its window is in front", false) }
        let site = URL(string: "https://game.selftest.example/")!
        let game = """
            <body style='margin:0'><canvas id=c style='position:fixed;inset:0;width:100%;height:100%'></canvas><script>
            seen = 0
            const ask = () => { try { c.requestPointerLock()?.catch?.(() => {}) } catch {} }
            c.onclick = ask
            addEventListener('keydown', e => { seen++; if (e.key == 'l') ask() })
            </script>
            """
        func open() async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: true)
            tab.webView.loadHTMLString(game, baseURL: site)
            await settle(.seconds(10)) { tab.url == site && !tab.isLoading && tab.webView.window === window }
            return tab
        }
        func key(_ characters: String, _ code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code
                ).map(NSApp.sendEvent)
            }
        }
        func number(_ js: String, on tab: BrowserTab) async -> Int { (try? await tab.webView.evaluateJavaScript(js)) as? Int ?? -1 }
        func holds(_ tab: BrowserTab) async -> Bool { await number("document.pointerLockElement ? 1 : 0", on: tab) == 1 }
        func take(_ tab: BrowserTab) async -> Bool {
            await pressNatively(on: tab.webView)
            await settle { await holds(tab) }
            return await holds(tab)
        }
        func notice() -> Bool {
            NSApp.windows.contains { panel in
                panel.isVisible && panel.ignoresMouseEvents && panel.parent === window
                    && labels(under: panel).contains("game.selftest.example is using your mouse. Press Esc to get it back.")
            }
        }

        let tab = await open()
        window.makeFirstResponder(tab.webView)
        let end = KeyRecorder(), next = window.nextResponder
        window.nextResponder = end
        key("w", 13)
        await settle { await number("seen", on: tab) == 1 }
        await settle(.seconds(1)) { end.keys > 0 }
        window.nextResponder = next
        let seen = await number("seen", on: tab)
        record("game input: a key the page reads doesn't beep", seen == 1 && end.keys == 0, "page saw \(seen), left over \(end.keys)")

        var decided: PermissionDecision?
        manager.requestPermission([.location], origin: site.absoluteString, tab: tab) { decided = $0 }
        try? await Task.sleep(for: .milliseconds(600))
        window.makeFirstResponder(tab.webView)
        key("\u{1b}", 53)
        await settle { decided != nil }
        record("game input: Esc still answers a prompt over the page", decided == .deny, "\(decided?.rawValue ?? "open")")
        manager.currentPermissionRequest.map { manager.answer($0, .deny, remember: false) }

        window.makeFirstResponder(tab.webView)
        key("l", 37)
        try? await Task.sleep(for: .milliseconds(600))
        record("game input: a key alone doesn't give a page the mouse", await !holds(tab))

        let held = await take(tab), named = notice()
        record("game input: a click gives a page the mouse it asks for", held && PointerLock.isHeld)
        record("game input: and a notice says which site has it", named)
        guard held else { return manager.close(tab) }

        key("\u{1b}", 53)
        await settle { await !holds(tab) }
        let freed = await !holds(tab)
        record("game input: Esc gives it back and takes the notice down", freed && !PointerLock.isHeld && !notice())
        key("l", 37)
        try? await Task.sleep(for: .milliseconds(600))
        record("game input: after Esc the page needs another click", await !holds(tab))

        /// takes the mouse, lets `interrupt` happen, and reads what the page holds once `undo` has run
        func frees(_ what: String, _ interrupt: () async -> Void, undo: () async -> Void) async {
            let had = await take(tab)
            await interrupt()
            await settle { !PointerLock.isHeld }
            let released = !PointerLock.isHeld
            await undo()
            await settle { await !holds(tab) }
            let gone = await !holds(tab)
            record("game input: \(what) gives it back", had && released && gone, "had \(had), released \(released), page let go \(gone)")
        }
        await frees("a page's own dialog") {
            _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => alert('paused'), 0); 0")
            await settle { tab.pendingDialog != nil }
        } undo: { tab.pendingDialog?.answer(true) }
        await frees("a permission question") {
            manager.requestPermission([.location], origin: site.absoluteString, tab: tab) { _ in }
        } undo: { manager.currentPermissionRequest.map { manager.answer($0, .deny, remember: false) } }
        let space = manager.currentSpace, wasRequired = space.requiresUnlock
        await frees("locking the space") { space.requiresUnlock = true } undo: { space.requiresUnlock = wasRequired }
        window.makeFirstResponder(tab.webView)
        let hadMouse = await take(tab), before = await number("seen", on: tab)
        space.requiresUnlock = true
        await settle { !PointerLock.isHeld }
        // once as the page is let go of, once with the lock settled
        var focused: [String] = []
        for _ in 0..<2 {
            await Task.yield()
            key("x", 7)
            key("\u{1b}", 53)
            focused.append(window.firstResponder.map { "\(type(of: $0))" } ?? "nothing")
            try? await Task.sleep(for: .seconds(1))
        }
        let isShut = SpaceLock.shared.isLocked(space)
        space.requiresUnlock = wasRequired
        await settle { tab.webView.window === window }
        let after = await number("seen", on: tab)
        record(
            "game input: a page in a locked space gets no keys after it had the mouse",
            hadMouse && isShut && before >= 0 && after == before,
            "had \(hadMouse), locked \(isShut), page saw \(before) then \(after), focus \(focused)")
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        await frees("a sheet") { window.beginSheet(sheet) } undo: { window.endSheet(sheet) }
        await settle { window.isKeyWindow }

        let stalled = await take(tab)
        _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => { const t = Date.now(); while (Date.now() - t < 6000); }, 0); 0")
        try? await Task.sleep(for: .milliseconds(200))
        let asked = ContinuousClock.now
        key("\u{1b}", 53)
        await settle { !PointerLock.isHeld }
        let took = ContinuousClock.now - asked
        record("game input: Esc works while the page hangs", stalled && !PointerLock.isHeld && took < .seconds(3), "had \(stalled), \(took)")
        await settle(.seconds(15)) { await number("1", on: tab) == 1 }

        var other: BrowserTab?
        await frees("another tab") { other = await open() } undo: {}
        _ = try? await tab.webView.evaluateJavaScript("ask(); 0")
        try? await Task.sleep(for: .milliseconds(600))
        record("game input: a page out of sight can't take it", await !holds(tab) && !PointerLock.isHeld)
        other.map { manager.close($0) }
        manager.close(tab)
        await testMouseInFullScreen(manager: manager)
    }

    /// a page in full screen can't shorten, hide or flicker the notice that says so by giving the mouse back
    private static func testMouseInFullScreen(manager: TabManager) async {
        let site = URL(string: "https://game.selftest.example/full")!, name = "game.selftest.example is full screen"
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab) }
        tab.webView.loadHTMLString("""
            <body style="margin:0;height:100vh"><script>
            const give = () => document.exitPointerLock()
            const ask = () => document.body.requestPointerLock()?.catch?.(() => {})
            let turns = 0
            document.addEventListener('pointerlockchange', () => { turns++ })
            addEventListener('click', () => { document.fullscreenElement ? ask() : document.documentElement.requestFullscreen() })
            </script>
            """, baseURL: site)
        await settle(.seconds(10)) { tab.url == site && !tab.isLoading }
        func run(_ js: String) async -> Int { (try? await tab.webView.evaluateJavaScript(js)) as? Int ?? -1 }
        func notice() -> NSWindow? {
            NSApp.windows.first { panel in
                panel.isVisible && panel.ignoresMouseEvents && panel.parent != nil && panel.parent === tab.webView.window
                    && labels(under: panel).contains { $0.hasPrefix(name) }
            }
        }
        func take() async -> Bool {
            await pressNatively(on: tab.webView)
            await settle { PointerLock.isHeld }
            return PointerLock.isHeld
        }
        await pressNatively(on: tab.webView)
        await settle(.seconds(5)) { tab.webView.fullscreenState == .inFullscreen }
        await settle { notice() != nil }
        guard tab.webView.fullscreenState == .inFullscreen else { return record("game input: the page goes full screen", false) }

        let had = await take()
        await settle(.seconds(8)) { notice() == nil }
        let hid = notice() == nil
        _ = await run("give(); 0")
        await settle { !PointerLock.isHeld }
        let gave = !PointerLock.isHeld
        await settle { notice() != nil }
        let start = ContinuousClock.now, back = notice() != nil
        await settle(.seconds(8)) { notice() == nil }
        let shown = ContinuousClock.now - start
        record("game input: a full-screen page's own exitPointerLock gives the mouse back", had && gave, "had \(had), gave \(gave)")
        record(
            "game input: and it is named as full screen again, for the notice's normal time",
            hid && back && shown > .seconds(3) && shown < .seconds(6), "gone before \(hid), back \(back), for \(shown)")

        let again = await take(), panel = notice()
        _ = await run("turns = 0; window.loop = setInterval(() => document.pointerLockElement ? give() : ask(), 120); 0")
        var missing = 0, changed = 0, samples = 0
        let end = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < end {
            let now = notice()
            samples += 1
            if now == nil { missing += 1 } else if now !== panel { changed += 1 }
            try? await Task.sleep(for: .milliseconds(30))
        }
        let turns = await run("clearInterval(loop); turns")
        record(
            "game input: a full-screen page taking and giving back the mouse in a loop neither hides nor flickers the notice",
            again && panel != nil && turns >= 6 && missing == 0 && changed == 0,
            "\(turns) turns, \(samples) looks: \(missing) without it, \(changed) on another panel")
        _ = await run("give(); document.exitFullscreen().catch(() => {}); 0")
        await settle(.seconds(5)) { tab.webView.fullscreenState == .notInFullscreen }
        await settle { notice() == nil }
        record("game input: leaving full screen takes the notice down", notice() == nil && tab.webView.fullscreenState == .notInFullscreen)
    }

    private static func labels(under e: NSObject, depth: Int = 0) -> [String] {
        guard depth < 30 else { return [] }
        let own = ["accessibilityLabel", "accessibilityValue"].compactMap { e.responds(to: Selector(($0))) ? e.value(forKey: $0) as? String : nil }
        let children = e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil
        return own + (children ?? []).flatMap { ($0 as? NSObject).map { labels(under: $0, depth: depth + 1) } ?? [] }
    }
}

/// counts the keys that reach the end of a window's responder chain, where AppKit beeps
private final class KeyRecorder: NSResponder {
    var keys = 0
    override func keyDown(with event: NSEvent) { keys += 1 }
}
#endif
