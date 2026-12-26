// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

@Observable @MainActor
private final class PopoverStage {
    var isShown = false
    var action: WKWebExtension.Action?
    @ObservationIgnored weak var page: WKWebView?
    var isUp: Bool { page?.window?.isVisible == true }
}

/// an add-on's popup in a real popover, as the toolbar shows it
private struct PopoverHost: View {
    @Bindable var stage: PopoverStage
    let window: TabManager

    var body: some View {
        Color.clear.popover(isPresented: $stage.isShown, arrowEdge: .bottom) {
            if let action = stage.action {
                ExtensionPopupContainer(action: action, window: window) { stage.isShown = false }
            }
        }
        .onChange(of: stage.isShown) { _, shown in if !shown { stage.action = nil } }
    }
}

extension SelfTest {
    /// a site an add-on's popup opens over an incognito window opens in that window, on its store, or not at all
    static func testIncognitoAddonPopup(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-incognitoaddonpopup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Incognito Popup Probe", "version": "1.0", "permissions": ["tabs"],
            "host_permissions": ["<all_urls>"], "action": ["default_popup": "popup.html"],
            "background": ["service_worker": "worker.js"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        let files = [
            "popup.html": "<!doctype html><title>Popup</title><body style='width:200px;height:120px'>popup<script src='popup.js'></script></body>",
            "popup.js": "const early = localStorage.getItem('early'); localStorage.removeItem('early'); if (early?.startsWith('create ')) chrome.windows.create({ url: early.slice(7) }); else if (early) window.open(early);",
            "worker.js": "chrome.runtime.onMessage.addListener((url) => { chrome.windows.create({ url }); });",
            "page.html": "<!doctype html><title>done</title><body>page</body>",
        ]
        for (name, body) in files {
            try? body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // each address sets a cookie, a stored value and a cached file of its name
        guard let server = LiveLoopback(reply: { path, _ in
            let name = path.split(separator: "/").last.map(String.init) ?? "root", cached = path.hasPrefix("/kept/")
            let body = cached ? "kept" : """
                <!doctype html><title>\(name)</title><body>site<script>localStorage.setItem("\(name)", 1); fetch("/kept/\(name)").then((r) => r.text()).then(() => { document.title = "done"; })</script></body>
                """
            let extra = cached ? "Cache-Control: max-age=86400" : "Cache-Control: no-store\r\nSet-Cookie: \(name)=1; Max-Age=86400; Path=/"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\(extra)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        }) else { return record("incognito add-on popup: a server", false) }
        defer { server.close() }
        let site = "http://127.0.0.1:\(server.port)/"

        guard let ext = try? await extensions.installFromDisk(root), let normal = BrowserWindows.shared.window(of: manager)
        else { return record("incognito add-on popup: the probe installs beside a browser window", false) }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true)
        let context = ext.context(in: manager.currentProfile.id)
        await settle(.seconds(10)) { context.isLoaded }
        let own = context.baseURL.appendingPathComponent("page.html").absoluteString

        let defaults = UserDefaults.standard, wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let front = { (window: NSWindow) in NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        let incognitoWindow = { () -> (browser: TabManager, frame: NSWindow) in
            let frame = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
            frame.isReleasedWhenClosed = false
            let browser = makeIncognito(from: manager)
            BrowserWindows.shared.register(browser, for: frame)
            return (browser, frame)
        }
        let (incognito, frame) = incognitoWindow()
        let shownThere = extensions.enabledExtensions(in: incognito).contains { $0 === ext }
        extensions.setAllowsIncognito(ext, true)
        record("incognito add-on popup: an extension not allowed in incognito has no button there, so no popup",
            !shownThere && extensions.enabledExtensions(in: incognito).contains { $0 === ext })

        let known = Set(BrowserWindows.shared.allManagers.flatMap(\.allTabs).map(\.id))
        /// the pages opened at an address ending in `name`, with the browser each is in
        func opened(_ name: String) -> [(browser: TabManager, page: BrowserTab)] {
            BrowserWindows.shared.allManagers.flatMap { browser in
                (browser.kind == .main ? browser.spaces : [browser.currentSpace]).flatMap(\.tabs).map { (browser, $0) }
            }
            .filter { $0.1.url?.absoluteString.hasSuffix(name) == true }
        }
        func landed(_ name: String) async -> String {
            await settle(.seconds(5)) { !opened(name).isEmpty }
            await settle(.seconds(5)) { opened(name).allSatisfy { $0.page.webView.title == "done" } }
            // time for a second one
            try? await Task.sleep(for: .seconds(1))
            let places = opened(name).map { browser, page in
                "\(browser.kind == .incognito ? "incognito" : browser.kind == .main ? "normal" : "other") window, \(page.isPrivate ? "its own" : "the profile's") store"
            }
            return places.isEmpty ? "nothing" : places.joined(separator: " and ")
        }
        let popups = NSHashTable<WKWebView>.weakObjects()
        /// where `script`, run in the popup shown over `browser`, opened the page called `name`; `meanwhile` runs
        /// once the page has run it all, before the app hears of it. a popup that `stays` is still up when the call
        /// arrives, any other closes as another window comes to the front
        func ask(
            _ name: String, over browser: TabManager, _ script: String, stays: Bool = false, meanwhile: (() -> Void)? = nil
        ) async -> String {
            if let window = BrowserWindows.shared.window(of: browser) { front(window) }
            await settle { BrowserWindows.shared.current === browser }
            guard let action = extensions.action(for: ext), action.presentsPopup else { return "no popup" }
            let host = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.contentView = NSHostingView(rootView: ExtensionPopupContainer(action: action, window: browser) { [weak host] in
                if !stays { host?.contentView = nil }
            })
            host.orderBack(nil)
            defer {
                action.closePopup()
                host.orderOut(nil)
            }
            // the page can still be in the window the popup before it had
            await settle(.seconds(8)) { action.loadedPopupWebView?.window === host }
            guard let view = action.loadedPopupWebView, view.window === host else { return "popup not shown" }
            popups.add(view)
            if let meanwhile {
                view.evaluateJavaScript(script) { _, _ in }
                usleep(500_000)
                meanwhile()
            } else {
                _ = try? await view.evaluateJavaScript(script)
            }
            return await landed(name)
        }
        let open = { (name: String) in "window.open('\(site)\(name)'); 0" }
        let sized = { (name: String) in "window.open('\(site)\(name)', '_blank', 'width=420,height=320'); 0" }
        let there = "incognito window, its own store", usual = "normal window, the profile's store"

        // over a normal window, which also shows what a kept page leaves
        let plain = await ask("normal-open", over: manager, open("normal-open"))
        let plainSized = await ask("normal-sized", over: manager, sized("normal-sized"))
        let plainOwn = await ask("page.html#normal-own", over: manager, "window.open('\(own)#normal-own'); 0")
        let kept = await ask("normal-kept", over: manager, open("normal-kept"), stays: true) { front(frame) }
        let gone = await ask("normal-gone", over: manager, open("normal-gone")) { front(frame) }
        emit("incognitoaddonpopup probe: a popup over a normal window closed before its window.open arrives: \(gone)")
        _ = await ask("nothing-yet", over: manager, "0")
        let plainAgain = await ask("normal-again", over: manager, open("normal-again"))
        record("incognito add-on popup: shown a second time on one tab it still opens a site, over a normal window",
            plainAgain == usual, plainAgain)
        record("incognito add-on popup: over a normal window a site, sized or not, and an own page open there once",
            [plain, plainSized, plainOwn, kept].allSatisfy { $0 == usual },
            "site \(plain), sized \(plainSized), own page \(plainOwn), with an incognito window in front \(kept)")

        // over an incognito window: with no page, then with one
        for tab in incognito.currentSpace.tabs { incognito.close(tab) }
        let empty = await ask("over-empty", over: incognito, open("over-empty"))
        record("incognito add-on popup: over an incognito window with no page a site opens in that window", empty == there, empty)
        let over = await ask("over-open", over: incognito, open("over-open"))
        let overSized = await ask("over-sized", over: incognito, sized("over-sized"))
        record("incognito add-on popup: over an incognito page a site, sized or not, opens in that window once",
            over == there && overSized == there, "site \(over), sized \(overSized)")
        _ = await ask("nothing-yet", over: incognito, "0")
        let overAgain = await ask("over-again", over: incognito, open("over-again"))
        record("incognito add-on popup: and over an incognito one", overAgain == there, overAgain)
        let behind = await ask("over-behind", over: incognito, open("over-behind"), stays: true) { front(normal) }
        record("incognito add-on popup: and still there once a normal window is in front", behind == there, behind)
        let switched = await ask("over-left", over: incognito, open("over-left")) { front(normal) }
        record("incognito add-on popup: there or nowhere when the popup closed as that window came to the front",
            switched == there || switched == "nothing", switched)
        let ownPage = await ask("page.html#over-own", over: incognito, "window.open('\(own)#over-own'); 0")
        record("incognito add-on popup: an own page opens in a normal window, as tabs.create opens it", ownPage == usual, ownPage)
        let blank = Set(manager.allTabs.map(\.id))
        let steered = await ask(
            "over-steered", over: incognito,
            "const w = window.open(''); setTimeout(() => { if (w) w.location = '\(site)over-steered'; }, 500); 0")
        record("incognito add-on popup: a blank page to steer opens nowhere", steered == "nothing" && Set(manager.allTabs.map(\.id)) == blank, steered)
        let ownSteered = await ask(
            "over-ownsteered", over: incognito,
            "const o = window.open('\(own)#steer'); setTimeout(() => { if (o) o.location = '\(site)over-ownsteered'; }, 500); 0",
            stays: true
        ) { front(normal) }
        record("incognito add-on popup: nor can its own page be steered to a site, a normal window in front", ownSteered == "nothing", ownSteered)
        for page in manager.allTabs where !blank.contains(page.id) { manager.close(page) }
        let refused = await ask("over-data", over: incognito, "window.open('data:text/html,over-data'); 0")
        record("incognito add-on popup: nor does a data address", refused == "nothing" && Set(manager.allTabs.map(\.id)) == blank, refused)

        // a popup that opens its site as its own page loads
        _ = await ask("nothing-yet", over: incognito, "localStorage.setItem('early', '\(site)over-early'); 0")
        // a tab with no popup yet, or the page made for the last one shows again and loads nothing
        incognito.newTab(url: URL(string: site + "page-fresh"), opensBar: false)
        let early = await ask("over-early", over: incognito, "0")
        record("incognito add-on popup: a site opened as the popup loads opens in that window too", early == there, early)

        let created = await ask("over-create", over: incognito, "chrome.tabs.create({ url: '\(site)over-create' }); 0")
        emit("incognitoaddonpopup probe: tabs.create: \(created)")

        let create = { (name: String) in "chrome.windows.create({ url: '\(site)\(name)' }); 0" }
        let made = await ask("over-window", over: incognito, create("over-window"))
        record("incognito add-on popup: windows.create of a site opens in that window once", made == there, made)
        let madeBehind = await ask("over-windowbehind", over: incognito, create("over-windowbehind")) { front(normal) }
        record("incognito add-on popup: and still there once a normal window is in front", madeBehind == there, madeBehind)
        let leaving = await ask(
            "over-leaving", over: incognito, "chrome.windows.create({ url: '\(site)over-leaving' }); window.close(); 0") {}
        record("incognito add-on popup: and there too when the popup closes itself before the app gets to it", leaving == there, leaving)
        _ = await ask("nothing-yet", over: incognito, "localStorage.setItem('early', 'create \(site)over-earlywindow'); 0")
        incognito.newTab(url: URL(string: site + "page-fresher"), opensBar: false)
        let earlyMade = await ask("over-earlywindow", over: incognito, "0")
        record("incognito add-on popup: and one made as the popup loads", earlyMade == there, earlyMade)
        let ownMade = await ask("page.html#over-ownwindow", over: incognito, "chrome.windows.create({ url: '\(own)#over-ownwindow' }); 0")
        record("incognito add-on popup: windows.create of its own page opens a normal window's tab", ownMade == usual, ownMade)
        let shape = await ask(
            "over-shape", over: incognito,
            """
            chrome.windows.create({ url: '\(site)over-shape' }).then(async (made) => {
                const pages = await chrome.tabs.query({ windowId: made.id });
                localStorage.setItem('shape', JSON.stringify([made.id, made.incognito, pages.length, pages[0]?.incognito]));
            }); 0
            """)
        let held = incognito.currentSpace.tabs.count, ownTab = opened("page.html#over-ownwindow").first?.page
        _ = try? await ownTab?.webView.evaluateJavaScript(
            "chrome.tabs.create({ windowId: JSON.parse(localStorage.getItem('shape'))[0], url: '\(site)over-inwindow' }); 0")
        let inside = await landed("over-inwindow")
        record("incognito add-on popup: a site it later adds to that window opens in incognito too", inside == there, inside)
        let told = try? await ownTab?.webView.callAsyncJavaScript(
            """
            const [id, ...shape] = JSON.parse(localStorage.getItem('shape') ?? '[]');
            await chrome.windows.remove(id);
            return shape.join(' ');
            """, contentWorld: .page) as? String
        await settle { opened("over-shape").isEmpty }
        record("incognito add-on popup: what it gets back is an incognito window of that one page, and removing it closes only that",
            shape == there && told == "true 1 true" && opened("over-shape").isEmpty && incognito.currentSpace.tabs.count == held,
            "\(shape), \(told ?? "nil"), tabs \(held) then \(incognito.currentSpace.tabs.count)")
        let mixed = await ask(
            "over-mixed", over: incognito, "chrome.windows.create({ url: ['\(own)#over-mixed-own', '\(site)over-mixed'] }); 0")
        let mixedOwn = await landed("page.html#over-mixed-own")
        record("incognito add-on popup: its own page and a site in one windows.create open in a normal and in that window",
            mixed == there && mixedOwn == usual, "the site \(mixed), its own page \(mixedOwn)")

        let otherRoot = root.appendingPathExtension("other")
        try? FileManager.default.copyItem(at: root, to: otherRoot)
        // an add-on of a name already installed is refused
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Other Popup Probe", "version": "1.0", "permissions": ["tabs"],
            "host_permissions": ["<all_urls>"],
        ]).write(to: otherRoot.appendingPathComponent("manifest.json"))
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let other = try? await extensions.installFromDisk(otherRoot)
        defer { other.map { extensions.remove($0) } }
        if let other {
            extensions.setEnabled(other, true)
            extensions.setAllowsIncognito(other, true)
        }
        let otherContext = other?.context(in: manager.currentProfile.id)
        await settle(.seconds(10)) { otherContext?.isLoaded == true }
        let otherPage = otherContext.flatMap { extensions.openTab($0.baseURL.appendingPathComponent("page.html"), for: $0, select: false) }
        await settle(.seconds(10)) { otherPage?.webView.title == "done" }

        let tell = { (name: String) in
            _ = try? await ownTab?.webView.evaluateJavaScript("chrome.runtime.sendMessage('\(site)\(name)'); 0")
        }
        /// the popup in a real popover over `browser`, anchored in `anchor`
        let popover = { (stage: PopoverStage, browser: TabManager, anchor: NSWindow) async -> Bool in
            if let window = BrowserWindows.shared.window(of: browser) { front(window) }
            await settle { BrowserWindows.shared.current === browser }
            anchor.contentView = NSHostingView(rootView: PopoverHost(stage: stage, window: browser))
            anchor.orderFront(nil)
            stage.action = extensions.action(for: ext)
            stage.page = stage.action?.loadedPopupWebView
            stage.isShown = true
            await settle(.seconds(10)) { stage.isUp }
            return stage.isUp
        }
        /// seconds since that popover left the screen, closed here and then left for `delay`
        let close = { (stage: PopoverStage, delay: Duration) async -> Double in
            stage.isShown = false
            await settle { !stage.isUp }
            let gone = ContinuousClock.now
            try? await Task.sleep(until: gone + delay)
            return stage.isUp ? -1 : gone.duration(to: .now) / .seconds(1)
        }
        let stage = PopoverStage()
        let base = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: false)
        base.isReleasedWhenClosed = false
        let first = await popover(stage, incognito, base)
        await tell("over-worker")
        let whileOpen = await landed("over-worker")
        record("incognito add-on popup: while the popover shows, the worker's windows.create opens in that window too",
            first && whileOpen == there, "popover shown \(first), \(whileOpen)")
        // the tab that opened took the popover's place, and with it the popover
        await settle { !stage.isShown && !stage.isUp }
        var shown = await popover(stage, incognito, base), late = await close(stage, .milliseconds(500))
        await tell("over-lateworker")
        let lateWorker = await landed("over-lateworker")
        record("incognito add-on popup: half a second after the popover closed the worker's still opens there",
            shown && (0.5..<1.5).contains(late) && lateWorker == there, "shown \(shown), \(late) s, \(lateWorker)")
        (shown, late) = (await popover(stage, incognito, base), await close(stage, .milliseconds(500)))
        stage.page?.evaluateJavaScript(create("over-latepage")) { _, _ in }
        let latePage = await landed("over-latepage")
        record("incognito add-on popup: and so does the closed page's own",
            shown && (0.5..<1.5).contains(late) && latePage == there, "shown \(shown), \(late) s, \(latePage)")
        (shown, late) = (await popover(stage, incognito, base), await close(stage, .milliseconds(500)))
        _ = try? await otherPage?.webView.evaluateJavaScript("chrome.windows.create({ url: '\(site)normal-other' }); 0")
        let others = await landed("normal-other")
        record("incognito add-on popup: another add-on's opens in a normal window meanwhile",
            otherPage != nil && shown && (0.5..<1.5).contains(late) && others == usual,
            "its page open \(otherPage != nil), shown \(shown), \(late) s, \(others)")
        (shown, late) = (await popover(stage, incognito, base), await close(stage, .seconds(3)))
        await tell("normal-later")
        let later = await landed("normal-later")
        record("incognito add-on popup: three seconds after it closed the worker's opens in a normal window again",
            shown && later == usual, "shown \(shown), \(late) s, \(later)")
        base.close()

        front(frame)
        _ = try? await ownTab?.webView.evaluateJavaScript("chrome.windows.create({ url: '\(site)normal-nopopup' }); 0")
        let noPopup = await landed("normal-nopopup")
        record("incognito add-on popup: with no popup open windows.create opens a normal window's tab, an incognito window in front",
            noPopup == usual, noPopup)
        let plainMade = await ask("normal-window", over: manager, create("normal-window"))
        record("incognito add-on popup: and over a normal window too", plainMade == usual, plainMade)

        let (locking, lockingFrame) = incognitoWindow()
        let locked = await ask("over-locked", over: locking, open("over-locked"), stays: true) { locking.currentSpace.requiresUnlock = true }
        locking.currentSpace.requiresUnlock = false
        let lockedMade = await ask("over-lockedwindow", over: locking, create("over-lockedwindow")) { locking.currentSpace.requiresUnlock = true }
        locking.currentSpace.requiresUnlock = false
        let closed = await ask("over-closed", over: locking, open("over-closed"), stays: true) { lockingFrame.close() }
        record("incognito add-on popup: once its window has locked or closed nothing opens", locked == "nothing" && closed == "nothing",
            "locked \(locked), closed \(closed)")
        let (closing, closingFrame) = incognitoWindow()
        closingFrame.setFrame(CGRect(x: 200, y: 200, width: 300, height: 200), display: false)
        let last = PopoverStage(), wasUp = await popover(last, closing, closingFrame)
        last.page?.evaluateJavaScript(create("over-closedwindow")) { _, _ in }
        usleep(500_000)
        closingFrame.close()
        let closedMade = await landed("over-closedwindow")
        let (leavingLast, leavingFrame) = incognitoWindow()
        leavingFrame.setFrame(CGRect(x: 200, y: 200, width: 300, height: 200), display: false)
        let fourth = PopoverStage(), fourthUp = await popover(fourth, leavingLast, leavingFrame)
        leavingFrame.close()
        leavingFrame.contentView = nil
        await tell("over-lateclosed")
        let lateClosed = await landed("over-lateclosed")
        let (lockedLast, lockedFrame) = incognitoWindow()
        let third = PopoverStage(), thirdUp = await popover(third, lockedLast, base)
        lockedLast.currentSpace.requiresUnlock = true
        _ = await close(third, .milliseconds(500))
        await tell("over-latelocked")
        let lateLocked = await landed("over-latelocked")
        lockedLast.currentSpace.requiresUnlock = false
        lockedFrame.close()
        record("incognito add-on popup: nor does what its worker asks for just after",
            fourthUp && lateClosed == "nothing" && thirdUp && lateLocked == "nothing",
            "shown \(fourthUp), closed \(lateClosed), shown \(thirdUp), locked \(lateLocked)")
        record("incognito add-on popup: nor does windows.create", lockedMade == "nothing" && wasUp && closedMade == "nothing",
            "locked \(lockedMade), popover shown \(wasUp), closed \(closedMade)")

        for (browser, page) in BrowserWindows.shared.allManagers.flatMap({ browser in browser.allTabs.map { (browser, $0) } })
        where browser !== incognito && !known.contains(page.id) { browser.close(page) }
        frame.close()
        front(normal)
        try? await Task.sleep(for: .seconds(2))

        let store = manager.currentProfile.dataStore
        let cookies = Set(await store.httpCookieStore.allCookies().filter { $0.domain == "127.0.0.1" }.map(\.name))
        let visited = Set(manager.history.entries.filter { $0.url.port == Int(server.port) }.map { $0.url.lastPathComponent })
        let names = [
            "over-empty", "over-open", "over-sized", "over-again", "over-behind", "over-switched", "over-steered", "over-ownsteered", "over-early", "over-locked", "over-closed", "over-create",
            "over-window", "over-windowbehind", "over-leaving", "over-earlywindow", "over-shape", "over-inwindow", "over-mixed", "over-worker",
            "over-lateworker", "over-latepage", "over-lateclosed", "over-latelocked",
            "over-lockedwindow", "over-closedwindow",
        ]
        let after = manager.newTab(url: URL(string: site + "after"), select: false, opensBar: false)
        await settle(.seconds(10)) { after.webView.title == "done" }
        let found = (try? await after.webView.callAsyncJavaScript(
            """
            const cached = [];
            for (const name of names)
                try { if ((await fetch("/kept/" + name, { cache: "only-if-cached", mode: "same-origin" })).ok) cached.push(name); } catch {}
            return { cached, stored: Object.keys(localStorage) };
            """, arguments: ["names": names + ["normal-open"]], contentWorld: .page)) as? [String: [String]] ?? [:]
        manager.close(after)
        let left = { (name: String) in
            [("cookie", cookies), ("history", visited), ("stored value", Set(found["stored"] ?? [])), ("cached file", Set(found["cached"] ?? []))]
                .filter { $0.1.contains(name) }.map(\.0)
        }
        record("incognito add-on popup: the check sees what a normal page leaves in the profile", left("normal-open").count == 4, "\(left("normal-open"))")
        let leaks = names.map { ($0, left($0)) }.filter { !$0.1.isEmpty }
        record("incognito add-on popup: nothing opened over incognito leaves a cookie, history, a stored value or a cached file in the profile",
            leaks.isEmpty, leaks.map { "\($0): \($1)" }.joined(separator: "; "))
        let living = { autoreleasepool { popups.allObjects.count } }
        let on = living()
        extensions.setEnabled(ext, false)
        await settle(.seconds(10)) { living() == 0 }
        record("incognito add-on popup: with the extension off no popup page is left", on > 0 && living() == 0, "\(on) before, \(living()) after")
    }
}
#endif
