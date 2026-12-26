// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import os
import WebKit

extension SelfTest {
    /// the command bar's top hit loading unseen: started by the pick, kept by Return, let go by anything else
    static func testPreloadTopHit(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let was = defaults.object(forKey: TabManager.preloadsTopHitKey)
        defaults.set(true, forKey: TabManager.preloadsTopHitKey)
        defer {
            manager.dropTopHit()
            defaults.set(was, forKey: TabManager.preloadsTopHitKey)
        }
        await testTopHitReturn(manager: manager)
        await testTopHitTyping(manager: manager)
        await testTopHitNever(manager: manager)
        await testTopHitAsks(manager: manager)
        await testTopHitMedia(manager: manager)
        await testTopHitGuards(manager: manager)
    }

    /// a page served on loopback, counting the requests for its root
    private static func topHitServer(_ html: String, status: String = "200 OK") -> (host: String, socket: Int32, hits: OSAllocatedUnfairLock<Int>)? {
        let hits = OSAllocatedUnfairLock(initialState: 0)
        guard let served = serveLoopback(html, status: status, seen: { line in
            if line.hasPrefix("GET / ") { hits.withLock { $0 += 1 } }
        }) else { return nil }
        return ("127.0.0.1:\(served.port)", served.socket, hits)
    }

    private static func stop(_ socket: Int32) {
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }

    private static func retired(_ tab: BrowserTab?) -> Bool {
        tab.map { $0.madeWebView?.navigationDelegate !== $0 } ?? false
    }

    /// typed into the real bar, then Return
    private static func testTopHitReturn(manager: TabManager) async {
        guard let server = topHitServer("<html><head><title>Held</title></head><body>held</body></html>") else {
            return record("preload top hit: the page is served", false)
        }
        defer { stop(server.socket) }
        // an open tab on the host makes it the bar's pick, unless a visit to another port outranks it
        manager.history.forget { $0.url.host() == "127.0.0.1" }
        let seed = manager.newTab(url: URL(string: "http://\(server.host)/seed")!, select: false)
        defer { manager.close(seed) }
        await seed.settle()
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("preload top hit: the window is up", false) }
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(300))
        manager.openNewTabBar()
        await settle(.seconds(6)) { barHasKeyboard(window) }
        try? await Task.sleep(for: .milliseconds(150))
        guard barHasKeyboard(window) else {
            manager.isCommandBarVisible = false
            return note("preload top hit: skipped the bar, its field never took the keyboard")
        }
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        func type(_ text: String) async {
            for letter in text {
                field().map { $0.insertText(String(letter), replacementRange: $0.selectedRange()) }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        await type("12")
        guard let held = manager.heldTopHit, held.host == server.host else {
            manager.isCommandBarVisible = false
            return record("preload top hit: the bar's pick starts a hidden load", false, manager.heldTopHit?.host ?? "nothing held, field \(field()?.string ?? "-")")
        }
        let tab = held.tab
        await settle(.seconds(10)) { tab.url != nil && !tab.isLoading }
        await type("7")
        record("preload top hit: typing on along the pick keeps the one hidden page", manager.heldTopHit?.tab === tab)
        let root = URL(string: "http://\(server.host)/")!
        let history = manager.currentProfile.history
        let visitedEarly = history.entries.contains { $0.url.host() == root.host() && $0.url.port == root.port && $0.url.path() == "/" }
        record("preload top hit: nothing reaches history before Return", !visitedEarly)
        let early = ExtensionManager.shared.sentTabEvents.filter { $0.0 == tab.id }.map(\.1)
        record(
            "preload top hit: extensions hear the hidden page open once, before its load",
            early.filter { $0 == [] }.count == 1 && (early.firstIndex(of: []) ?? .max) < (early.firstIndex(of: .URL) ?? -1),
            "\(early.map(\.rawValue))")
        record("preload top hit: the hidden page is in no space", !manager.allTabs.contains { $0 === tab })
        await testTopHitAgentList(manager: manager, hidden: tab)

        let before = server.hits.withLock { $0 }
        field()?.insertNewline(nil)
        await settle { manager.selectedTab === tab }
        try? await Task.sleep(for: .milliseconds(800))
        let after = server.hits.withLock { $0 }
        record(
            "preload top hit: Return shows the hidden page itself, one request in all",
            manager.selectedTab === tab && before == 1 && after == 1 && !tab.isHeld,
            "selected held \(manager.selectedTab === tab), requests \(before) then \(after)")
        await settle { history.entries.contains { $0.url.host() == root.host() && $0.url.port == root.port } }
        record(
            "preload top hit: Return records the visit",
            history.entries.contains { $0.url.host() == root.host() && $0.url.port == root.port && $0.url.path() == "/" })
        let heard = ExtensionManager.shared.sentTabEvents.filter { $0.0 == tab.id }.map(\.1)
        record(
            "preload top hit: Return opens no second tab to extensions", heard.filter { $0 == [] }.count == 1,
            "\(heard.map(\.rawValue))")
        manager.isCommandBarVisible = false
        manager.close(tab)
    }

    private static func testTopHitAgentList(manager: TabManager, hidden: BrowserTab) async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        defer {
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
        }
        guard let fd = agentConnect(task: nil) else { return record("preload top hit: an agent client attaches", false) }
        defer { close(fd) }
        let listed = await agentCall(fd, "list_tabs")
        record(
            "preload top hit: an agent's tab list never shows the hidden page",
            !listed.failed && !listed.text.contains(hidden.id.uuidString), listed.failed ? listed.text : "")
    }

    /// Esc, a character off the pick and a whole host typed out, in the real bar
    private static func testTopHitTyping(manager: TabManager) async {
        let host = "kvasirhold.selftest.example"
        let seed = manager.newTab(url: URL(string: "https://\(host)/")!, select: false)
        defer { manager.close(seed) }
        guard let window = BrowserWindows.shared.window(of: manager) else { return }
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        func type(_ text: String) async {
            for letter in text {
                field().map { $0.insertText(String(letter), replacementRange: $0.selectedRange()) }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        func open() async -> Bool {
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(300))
            manager.openNewTabBar()
            await settle(.seconds(6)) { barHasKeyboard(window) }
            try? await Task.sleep(for: .milliseconds(150))
            return barHasKeyboard(window)
        }
        guard await open() else {
            manager.isCommandBarVisible = false
            return note("preload top hit: skipped typing, the bar's field never took the keyboard")
        }
        await type("kv")
        let first = manager.heldTopHit?.tab
        await type(String(host.dropFirst(2)))
        record(
            "preload top hit: the whole host typed out keeps the page it completed to",
            first != nil && manager.heldTopHit?.tab === first && manager.heldTopHit?.host == host,
            "field \(field()?.string ?? "-") held \(manager.heldTopHit?.host ?? "nothing")")
        await type(" x")
        record("preload top hit: a search typed on lets the page go", manager.heldTopHit == nil && retired(first))

        guard await open() else { return }
        await type("kva")
        let again = manager.heldTopHit?.tab
        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53)
        escape.map(window.sendEvent)
        try? await Task.sleep(for: .milliseconds(200))
        record("preload top hit: Esc tears the page down", again != nil && manager.heldTopHit == nil && retired(again))

        guard await open() else { return }
        await type("kva")
        let closing = manager.heldTopHit?.tab
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(200))
        record("preload top hit: closing the bar tears the page down", closing != nil && manager.heldTopHit == nil && retired(closing))
    }

    /// where no page is ever held, and a pick that moves on
    private static func testTopHitNever(manager: TabManager) async {
        guard let server = topHitServer("<html><body>never</body></html>") else { return }
        defer { stop(server.socket) }
        manager.holdTopHit(server.host)
        let first = manager.heldTopHit?.tab
        manager.holdTopHit("127.0.0.2")
        record(
            "preload top hit: a new pick tears the old page down",
            first != nil && retired(first) && manager.heldTopHit?.host == "127.0.0.2")
        record(
            "preload top hit: extensions hear a dropped page close",
            first.map { ExtensionManager.shared.sentTabCloses.contains($0.id) } ?? false)
        let search = manager.currentProfile.searchEngine.searchURL(for: "kvasir hold")!
        record(
            "preload top hit: Return on a search never shows the held page, and lets it go",
            !manager.adoptTopHit(search) && manager.heldTopHit == nil)

        if let incognito = await Scripting.openWindow(incognito: true) {
            incognito.holdTopHit(server.host)
            let held = incognito.heldTopHit != nil
            incognito.dropTopHit()
            BrowserWindows.shared.window(of: incognito)?.close()
            record("preload top hit: an incognito window never holds a page", !held)
        } else {
            record("preload top hit: an incognito window opens", false)
        }

        UserDefaults.standard.set(false, forKey: TabManager.preloadsTopHitKey)
        manager.holdTopHit(server.host)
        let off = manager.heldTopHit == nil
        try? await Task.sleep(for: .milliseconds(800))
        record("preload top hit: switched off, nothing loads", off && server.hits.withLock { $0 } == 0)
        UserDefaults.standard.set(true, forKey: TabManager.preloadsTopHitKey)
    }

    /// whatever a held page asks for is refused and ends it, with nothing on screen
    private static func testTopHitAsks(manager: TabManager) async {
        let script = { (js: String) in "<html><body><a id=a href=\"/file.bin\" download>f</a><script>\(js)</script></body></html>" }
        let asks: [(String, String, String)] = [
            ("an alert", script("alert('hi')"), "200 OK"),
            ("a confirm", script("confirm('sure?')"), "200 OK"),
            ("a prompt", script("prompt('name?')"), "200 OK"),
            ("a notification request", script("Notification.requestPermission()"), "200 OK"),
            ("a download", script("document.getElementById('a').click()"), "200 OK"),
            ("a sign-in challenge", "", "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"held\""),
            ("an app link", script("location.href = 'mailto:held@selftest.example'"), "200 OK"),
            ("a passkey", script("navigator.credentials.get({ publicKey: { challenge: new Uint8Array(32) } }).catch(() => {})"), "200 OK"),
            (
                "a passkey for its login suggestions",
                script("navigator.credentials.get({ mediation: 'conditional', publicKey: { challenge: new Uint8Array(32) } }).catch(() => {})"),
                "200 OK"
            ),
        ]
        let downloads = DownloadManager.shared.items.count
        for (what, html, status) in asks {
            guard let server = topHitServer(html, status: status) else { continue }
            manager.holdTopHit(server.host)
            let tab = manager.heldTopHit?.tab
            await settle(.seconds(8)) { manager.heldTopHit == nil }
            record(
                "preload top hit: \(what) from the hidden page is refused and ends it",
                tab != nil && manager.heldTopHit == nil && retired(tab) && manager.permissionQueue.isEmpty)
            manager.dropTopHit()
            stop(server.socket)
        }
        record("preload top hit: no download started", DownloadManager.shared.items.count == downloads)

        // WebKit holds a hidden page's location request until it shows
        if let server = topHitServer(script("navigator.geolocation.getCurrentPosition(() => {}, () => {}); document.title = 'ran'")) {
            manager.holdTopHit(server.host)
            let tab = manager.heldTopHit?.tab
            await settle(.seconds(5)) { tab?.title == "ran" }
            try? await Task.sleep(for: .milliseconds(500))
            record(
                "preload top hit: a location request from the hidden page asks nothing while hidden",
                tab?.title == "ran" && manager.permissionQueue.isEmpty && tab?.pendingDialog == nil)
            manager.dropTopHit()
            stop(server.socket)
        }

        // WebKit refuses a popup without a press before asking
        guard let server = topHitServer(script("window.open('/x'); document.title = 'ran'")) else { return }
        defer { stop(server.socket) }
        let tabs = manager.allTabs.count, windows = BrowserWindows.shared.allManagers.count
        manager.holdTopHit(server.host)
        let tab = manager.heldTopHit?.tab
        await settle(.seconds(5)) { tab?.title == "ran" }
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "preload top hit: a popup from the hidden page opens nothing",
            tab?.title == "ran" && manager.allTabs.count == tabs && BrowserWindows.shared.allManagers.count == windows)
        manager.dropTopHit()
    }

    /// Return never shows a held page outside its own open space, and a page held unseen stays silent and untouched
    private static func testTopHitGuards(manager: TabManager) async {
        guard let server = topHitServer("<html><body>guard</body></html>") else { return }
        defer { stop(server.socket) }
        let home = manager.currentSpace
        let url = URL(string: "http://\(server.host)/")!
        let before = manager.sessionSnapshot()
        let profile = manager.createProfile(name: "SelfTest Held", icon: "star")
        var made: [Space] = []
        defer {
            manager.selectSpace(home)
            manager.isCommandBarVisible = false
            for space in made { manager.deleteSpace(space) }
            manager.deleteProfile(profile)
            SessionStore.save(before)
            manager.reloadFromDisk()
        }
        /// a page held in `store`'s jar, as a bar left open across a switch would have it
        func hold(in store: WKWebsiteDataStore) -> BrowserTab {
            manager.dropTopHit()
            let tab = BrowserTab(holdingIn: store) {}
            tab.webView.setFrameSize(manager.pageSize)
            manager.heldTopHit = (server.host, url, tab, Timer(timeInterval: 30, repeats: false) { _ in })
            tab.load(url)
            return tab
        }

        manager.holdTopHit(server.host)
        let crossed = manager.heldTopHit?.tab
        let other = manager.createSpace(name: "Held Other", icon: "star", appearance: home.appearance, profileID: profile.id)
        made.append(other)
        record("preload top hit: a space switch lets the page go", crossed != nil && manager.heldTopHit == nil && retired(crossed))
        let foreign = hold(in: manager.dataStore(for: home))
        let adopted = manager.adoptTopHit(url)
        let fallback = adopted ? nil : manager.newTab(url: url)
        record(
            "preload top hit: Return in a space of another profile opens its own page there",
            !adopted && manager.heldTopHit == nil && retired(foreign) && fallback?.dataStore === manager.dataStore(for: other))

        let vault = manager.createSpace(name: "Held Locked", icon: "lock.fill", appearance: home.appearance, profileID: home.profileID)
        made.append(vault)
        vault.requiresUnlock = true
        SpaceLock.shared.relock()
        let locked = hold(in: manager.dataStore(for: vault))
        record(
            "preload top hit: Return in a locked space never shows the held page",
            SpaceLock.shared.isLocked(vault) && !manager.adoptTopHit(url) && manager.heldTopHit == nil && retired(locked)
                && !vault.tabs.contains { $0 === locked })
        vault.requiresUnlock = false
        manager.selectSpace(home)
        manager.isCommandBarVisible = false

        guard let context = await throwawayContext([:]) else { return record("preload top hit: an extension context", false) }
        manager.holdTopHit(server.host)
        let driven = manager.heldTopHit?.tab
        var refused = false
        do { try await driven?.loadURL(URL(string: "http://\(server.host)/elsewhere")!, for: context) } catch { refused = true }
        await settle(.seconds(3)) { manager.heldTopHit == nil }
        record(
            "preload top hit: an extension driving the hidden page is refused and ends it",
            driven != nil && refused && manager.heldTopHit == nil && retired(driven))

        manager.holdTopHit(server.host)
        let saving = manager.heldTopHit?.tab
        let downloads = DownloadManager.shared.items.count
        saving.map { $0.webView($0.webView, saveDataToFile: Data("x".utf8), suggestedFilename: "held.txt", mimeType: "text/plain", originatingURL: url) }
        await settle(.seconds(3)) { manager.heldTopHit == nil }
        record(
            "preload top hit: a save from the hidden page is refused and ends it",
            saving != nil && manager.heldTopHit == nil && retired(saving) && DownloadManager.shared.items.count == downloads)

        manager.holdTopHit(server.host)
        let ended = manager.heldTopHit?.tab
        if let ended { await settle(.seconds(5)) { ended.url != nil && !ended.isLoading } }
        ended.map { $0.webViewWebContentProcessDidTerminate($0.webView) }
        await settle(.seconds(3)) { manager.heldTopHit == nil }
        record(
            "preload top hit: a hidden page whose process ended is let go, never shown",
            ended != nil && manager.heldTopHit == nil && !manager.adoptTopHit(url))

    }

    /// a muted looping sound, which WebKit lets play without a press
    private static let heldSound = """
        <html><body><script>
        const rate = 8000, n = rate * 2, data = new DataView(new ArrayBuffer(44 + n * 2));
        const text = (at, s) => [...s].forEach((c, i) => data.setUint8(at + i, c.charCodeAt(0)));
        text(0, 'RIFF'); data.setUint32(4, 36 + n * 2, true); text(8, 'WAVEfmt '); data.setUint32(16, 16, true);
        data.setUint16(20, 1, true); data.setUint16(22, 1, true); data.setUint32(24, rate, true);
        data.setUint32(28, rate * 2, true); data.setUint16(32, 2, true); data.setUint16(34, 16, true);
        text(36, 'data'); data.setUint32(40, n * 2, true);
        for (let i = 0; i < n; i++) data.setInt16(44 + i * 2, Math.sin(i / 8) * 8000, true);
        const a = document.createElement('audio');
        a.muted = true; a.loop = true; a.autoplay = true;
        a.src = URL.createObjectURL(new Blob([data.buffer], { type: 'audio/wav' }));
        document.body.append(a); a.play().catch(() => {}); window.heldSound = a;
        </script></body></html>
        """

    /// a held page's media waits, and plays once Return shows it in the web view it loaded in
    private static func testTopHitMedia(manager: TabManager) async {
        guard let server = topHitServer(heldSound) else { return }
        defer { stop(server.socket) }
        manager.holdTopHit(server.host)
        guard let tab = manager.heldTopHit?.tab else { return record("preload top hit: a media page is held", false) }
        let view = tab.webView
        func at() async -> Double { (try? await tab.webView.evaluateJavaScript("window.heldSound?.currentTime ?? -1")) as? Double ?? -1 }
        func advance() async -> Double {
            let start = await at()
            try? await Task.sleep(for: .milliseconds(1500))
            return await at() - start
        }
        await settle(.seconds(5)) { tab.url != nil && !tab.isLoading }
        try? await Task.sleep(for: .seconds(1))
        let held = await advance()
        let adopted = manager.adoptTopHit(URL(string: "http://\(server.host)/")!)
        defer { if adopted { manager.close(tab) } }
        let sameView = tab.webView === view
        let shown = await advance()
        record(
            "preload top hit: a hidden page's media waits, and plays once shown in the same web view",
            adopted && held < 0.2 && shown > 0.5 && sameView,
            String(format: "adopted %@, held %.2f s, shown %.2f s, same view %@", adopted ? "yes" : "no", held, shown, sameView ? "yes" : "no"))
    }
}
#endif
