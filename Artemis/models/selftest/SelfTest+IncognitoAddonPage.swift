// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Network
import WebKit

extension SelfTest {
    /// an add-on's own page never becomes a page of an incognito window, however it is asked for, and
    /// nothing of the try reaches the profile
    static func testIncognitoAddonPage(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-incognitoaddon-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Incognito Page Probe", "version": "1.0",
            "permissions": ["tabs", "storage", "declarativeNetRequest"], "background": ["service_worker": "bg.js"],
            "host_permissions": ["<all_urls>"], "action": ["default_popup": "popup.html"],
            "declarative_net_request": ["rule_resources": [["id": "rules", "enabled": true, "path": "rules.json"]]],
            "web_accessible_resources": [["resources": ["page.html"], "matches": ["<all_urls>"]]],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? """
            [{"id": 1, "priority": 1, "action": {"type": "redirect", "redirect": {"extensionPath": "/page.html?from=rule"}},
              "condition": {"urlFilter": "/viewer", "resourceTypes": ["main_frame"]}},
             {"id": 2, "priority": 1, "action": {"type": "block"}, "condition": {"urlFilter": "/stopped", "resourceTypes": ["main_frame"]}}]
            """.write(to: root.appendingPathComponent("rules.json"), atomically: true, encoding: .utf8)
        try? """
            chrome.runtime.onMessage.addListener((message, sender, reply) => {
              const told = (made) => reply({ made: String(made) });
              if (message.create) chrome.tabs.create({ url: chrome.runtime.getURL("page.html?from=created") }).then((tab) => told(tab.incognito), told);
              else if (message.window) {
                chrome.windows.create({ url: chrome.runtime.getURL("page.html?from=incognito-window"), incognito: true }).then(() => told("a window"), told);
              } else {
                Promise.race([clients.matchAll({ includeUncontrolled: true }), new Promise((_, no) => setTimeout(no, 3000, "no page list in 3 s"))])
                  .then((pages) => reply({ pages: pages.map((page) => page.url) }), told);
              }
              return true;
            });
            """.write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<!doctype html><title>Add-on</title><body>page<script src=\"page.js\"></script></body>".write(
            to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        try? """
            try { localStorage.setItem("opened", (localStorage.getItem("opened") ?? "") + location.search + ";"); } catch {}
            if (parent !== window) parent.postMessage("page", "*");
            """.write(to: root.appendingPathComponent("page.js"), atomically: true, encoding: .utf8)
        try? "<!doctype html><title>popup</title><body style=\"width:200px;height:80px\">popup<script src=\"popup.js\"></script></body>"
            .write(to: root.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
        try? #"""
            chrome.runtime.sendMessage({ hello: 1 }).then(
              (answer) => { document.title = answer && answer.pages ? "woke " + answer.pages.length : "answered " + JSON.stringify(answer); },
              (error) => { document.title = "failed " + error; });
            """#
            .write(to: root.appendingPathComponent("popup.js"), atomically: true, encoding: .utf8)
        // `/to/<hex of an address>` redirects there; every other path is a site's page that notes a frame's message
        guard let server = LiveLoopback(reply: { path, _ in
            if path.hasPrefix("/to/") {
                let hex = Array(path.dropFirst(4).prefix { $0 != "?" })
                let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
                return Data("HTTP/1.1 302 Found\r\nLocation: \(String(decoding: bytes, as: UTF8.self))\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            let body = "<!doctype html><title>done</title><body>site<script>addEventListener('message', (event) => { document.documentElement.dataset.frame = String(event.data); });</script></body>"
            let cookie = path.contains("normal") ? "addonnormal" : "incognitoaddon"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\nSet-Cookie: \(cookie)=1; Max-Age=86400; Path=/\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        }) else { return record("incognito add-on page: a server", false) }
        defer { server.close() }
        let site = "http://127.0.0.1:\(server.port)/"
        let heard = { (path: String) in server.heads.contains { $0.contains(" /\(path) ") } }

        guard let ext = try? await extensions.installFromDisk(root) else { return record("incognito add-on page: the probe installs", false) }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true)
        extensions.setAllowsIncognito(ext, true)
        let context = ext.context(in: manager.currentProfile.id)
        await settle { context.isLoaded }
        let address = context.baseURL.appendingPathComponent("page.html")
        let mark = { (from: String) in address.appending(queryItems: [URLQueryItem(name: "from", value: from)]) }
        let asleep = { context.spiValue(forKey: "_backgroundWebView") == nil }

        let defaults = UserDefaults.standard, wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let store = manager.currentProfile.dataStore
        let usage = { await store.dataRecords(ofTypes: [WKWebsiteDataTypeScreenTime]).map(\.displayName) }
        let timedBefore = await usage()
        let incognito = makeIncognito(from: manager)
        let frame = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
        frame.isReleasedWhenClosed = false
        BrowserWindows.shared.register(incognito, for: frame)
        defer { frame.close() }
        let front = { (window: NSWindow) in NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        front(frame)

        /// every page of every window, a Peek included
        func pages() -> [(owner: TabManager, page: BrowserTab)] {
            var seen = Set<ObjectIdentifier>()
            return (BrowserWindows.shared.allManagers + [incognito]).flatMap { owner in
                ((owner.kind == .main ? owner.spaces.flatMap(\.tabs) : owner.currentSpace.tabs) + [owner.peekTab].compactMap { $0 }).map { (owner, $0) }
            }.filter { seen.insert(ObjectIdentifier($0.page)).inserted }
        }
        /// the pages that show the add-on's page, other than `normal`
        func showing(besides normal: [BrowserTab] = []) async -> [(owner: TabManager, page: BrowserTab)] {
            var found: [(owner: TabManager, page: BrowserTab)] = []
            for entry in pages() where !normal.contains(where: { $0 === entry.page }) {
                let text = (try? await entry.page.webView.evaluateJavaScript("document.body ? document.body.textContent : ''")) as? String ?? ""
                if text.hasPrefix("page") { found.append(entry) }
            }
            return found
        }
        let told = { (found: [(owner: TabManager, page: BrowserTab)]) in
            found.map { "\($0.page.webView.url?.absoluteString ?? "?") in a \($0.owner.kind) window, permanent store \($0.page.webView.configuration.websiteDataStore.isPersistent)" }
        }
        let refusals = { pages().filter { $0.page.loadError == BrowserTab.incognitoExtensionError }.count }
        var base = Set(incognito.currentSpace.tabs.map(\.id))
        /// shuts what a try left: its tabs, a Peek and any window it opened
        func tidy(_ windows: Set<ObjectIdentifier>, keeping kept: [BrowserTab] = []) {
            incognito.closePeek()
            for tab in incognito.currentSpace.tabs where !base.contains(tab.id) && !kept.contains(where: { $0 === tab }) { incognito.close(tab) }
            for window in NSApp.windows where !windows.contains(ObjectIdentifier(window)) { window.close() }
        }
        var allowed = true
        /// one try from a new incognito tab: passes when no page anywhere but `normal` then shows the add-on's page
        @discardableResult
        func tried(
            _ way: String, besides normal: [BrowserTab] = [], keeping kept: [BrowserTab] = [], keep: Bool = false,
            _ start: (BrowserTab) async -> Void
        ) async -> BrowserTab {
            let windows = Set(NSApp.windows.map(ObjectIdentifier.init)), before = refusals()
            let tab = incognito.newTab(url: nil, select: true, opensBar: false)
            await start(tab)
            await settle(.seconds(4)) { refusals() > before }
            let found = await showing(besides: normal)
            record("incognito add-on page: none opens in an incognito window by \(way), extension \(allowed ? "allowed" : "not allowed") there",
                found.isEmpty,
                "showing \(told(found)); says why \(refusals() > before); the tab is at \(tab.webView.url?.absoluteString ?? "nothing"), asked \(tab.lastAttemptedURL?.absoluteString ?? "nothing"), error \(tab.loadError ?? "none")")
            tidy(windows, keeping: kept + (keep ? [tab] : []))
            return tab
        }
        /// a site's page in the tab, which then runs `script`
        func fromSite(_ script: String) -> (BrowserTab) async -> Void {
            { tab in
                tab.load(URL(string: site + "start")!)
                await settle(.seconds(10)) { tab.webView.title == "done" }
                _ = try? await tab.webView.evaluateJavaScript(script)
            }
        }
        /// the ways a page, a site or the add-on asks for the page that hold whether or not it is allowed in incognito
        func everyWay(besides normal: [BrowserTab] = []) async {
            let to = { (from: String) in mark("incognito-\(from)").absoluteString }
            let typed = await tried("its address", besides: normal) { $0.load(mark("incognito-typed")) }
            record("incognito add-on page: the refused page says why, extension \(allowed ? "allowed" : "not allowed") there",
                typed.loadError == BrowserTab.incognitoExtensionError, typed.loadError ?? "no error")
            await tried("a site's link", besides: normal,
                fromSite("const a = document.createElement('a'); a.href = '\(to("link"))'; document.body.append(a); a.click(); 0"))
            await tried("a site's change of location", besides: normal, fromSite("location.href = '\(to("location"))'; 0"))
            await tried("a site's redirect", besides: normal) {
                $0.load(URL(string: site + "to/" + to("redirect").utf8.map { String(format: "%02x", $0) }.joined())!)
            }
            await tried("a site's window.open", besides: normal, fromSite("window.open('\(to("open"))'); 0"))
            await tried("a site's sized popup", besides: normal, fromSite("window.open('\(to("sized"))', '_blank', 'width=420,height=320'); 0"))
            await tried("the extension's own redirect rule", besides: normal) { $0.load(URL(string: site + "viewer/tried")!) }
            await tried("tabs.update", besides: normal) { tab in
                await fromSite("0")(tab)
                _ = try? await tab.loadURL(mark("incognito-update"), for: context)
            }
        }
        let ask = { (page: BrowserTab, message: String) in
            (try? await page.webView.callAsyncJavaScript(
                """
                const worker = await Promise.race([
                    chrome.runtime.sendMessage(\(message)).then((answer) => answer ?? { made: "an empty answer" }),
                    new Promise((resolve) => setTimeout(resolve, 15000, { made: "no answer in 15 s" }))]).catch((error) => ({ made: String(error) }));
                return { text: document.body.textContent, opened: localStorage.getItem("opened") ?? "", pages: JSON.stringify(worker.pages ?? null), made: worker.made ?? "" };
                """, contentWorld: .page)) as? [String: String] ?? [:]
        }
        let worker = { () async -> String in
            guard let view = context.spiValue(forKey: "_backgroundWebView") as? WKWebView else { return "no background view" }
            let seen = (try? await view.callAsyncJavaScript(
                """
                const all = await navigator.serviceWorker.getRegistrations();
                return location.href + " " + all.map((r) => [r.installing, r.waiting, r.active].map((w) => w ? w.state : "-").join("/")).join(",");
                """, contentWorld: .page)) as? String
            return "background view at \(view.url?.absoluteString ?? "nothing"), loading \(view.isLoading), \(seen ?? "no script answer")"
        }
        /// the worker's answer to `page`, asked once the worker has unloaded
        func woken(_ when: String, by page: BrowserTab) async {
            await settle(.seconds(60)) { asleep() }
            let slept = asleep(), answer = await ask(page, "{ hello: 1 }")
            record("incognito add-on page: the unloaded worker wakes for a page's message, \(when)", slept && answer["pages"]?.contains("normal") == true,
                "worker asleep before \(slept), \(answer), \(await worker())")
        }
        let early = manager.newTab(url: mark("normal-early"), configuration: context.pageConfiguration, select: false, opensBar: false)
        await settle(.seconds(10)) { early.webView.url != nil && !early.isLoading }
        let fresh = await ask(early, "{ hello: 1 }")
        record("incognito add-on page: the worker answers a page of the extension", fresh["pages"]?.contains("normal") == true, "\(fresh), \(await worker())")
        await woken("before any incognito try", by: early)
        await everyWay(besides: [early])
        await woken("after the incognito tries", by: early)
        manager.close(early)

        // WebKit relates each new view of an add-on to a page of its own: none in incognito may be one
        let framed = incognito.newTab(url: nil, select: true, opensBar: false)
        base.insert(framed.id)
        await fromSite("const f = document.createElement('iframe'); f.src = '\(mark("incognito-frame").absoluteString)'; document.body.append(f); 0")(framed)
        let inFrame = { (try? await framed.webView.evaluateJavaScript("document.documentElement.dataset.frame ?? ''")) as? String ?? "" }
        await settle(.seconds(4)) { await inFrame() == "page" }
        let frameShows = await inFrame() == "page"
        await settle(.seconds(60)) { asleep() }
        let sleptForPopup = asleep()
        if let window = BrowserWindows.shared.window(of: manager) { becomeKey(window) }
        extensions.performAction(for: ext)
        var popup: WKWebView?
        await settle(.seconds(20)) {
            popup = extensions.action(for: ext)?.loadedPopupWebView
            return popup?.title?.hasPrefix("woke") == true
        }
        record("incognito add-on page: with its frame in an incognito site, the extension's popup opens in a normal window and wakes its worker",
            popup?.title?.hasPrefix("woke") == true && popup?.configuration.websiteDataStore.isPersistent == true,
            "frame showing \(frameShows), worker asleep before \(sleptForPopup), popup titled \(popup?.title ?? "nothing"), on screen \(popup?.window?.isVisible == true), \(await worker())")
        extensions.action(for: ext)?.closePopup()
        popup = nil
        await settle(.seconds(60)) { asleep() }
        let sleptForPage = asleep()
        let regular = mark("normal")
        let own = manager.newTab(url: regular, configuration: context.pageConfiguration, select: false, opensBar: false)
        await settle(.seconds(10)) { own.webView.url == regular && !own.isLoading }
        let first = await ask(own, "{ hello: 1 }")
        record("incognito add-on page: after the tries the page still opens in a normal window and reaches its worker",
            first["text"]?.hasPrefix("page") == true && first["pages"]?.contains("normal") == true,
            "frame showing \(await inFrame() == "page"), worker asleep before \(sleptForPage), \(first), \(await worker())")
        front(frame)

        // what copies or reopens a refused tab, and a Peek and a split of the address
        let again = await tried("its address again", besides: [own], keep: true) { $0.load(mark("incognito-again")) }
        await tried("a duplicate of the refused tab", besides: [own], keeping: [again]) { _ in _ = incognito.duplicateTab(again) }
        incognito.close(again)
        let stack = manager.closedTabs.filter { $0.id == again.id || $0.url.query()?.contains("incognito") == true }
        record("incognito add-on page: the refused tab, closed, leaves nothing to reopen", stack.isEmpty, "\(stack.map(\.url.absoluteString))")
        await tried("a Peek", besides: [own]) { tab in
            await fromSite("0")(tab)
            incognito.peek(mark("incognito-peek"), from: tab)
        }
        await tried("a Peek made a split", besides: [own]) { tab in
            await fromSite("0")(tab)
            incognito.peek(mark("incognito-split"), from: tab)
            await settle(.seconds(4)) { incognito.peekTab?.loadError != nil }
            incognito.splitPeekWithCurrent()
        }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let created = await ask(own, "{ create: true }")
        await settle(.seconds(6)) { pages().contains { $0.page.webView.url == mark("created") && !$0.page.isLoading } }
        let made = await showing(besides: [own])
        record("incognito add-on page: tabs.create for the extension's page, asked with an incognito window in front, opens none there",
            created["made"] == "false" && !made.isEmpty && made.allSatisfy { $0.owner.kind == .main && !$0.page.isPrivate },
            "the worker said its tab's incognito is \(created["made"] ?? "nothing"); \(told(made))")
        for entry in made { entry.owner.close(entry.page) }
        let window = await ask(own, "{ window: true }")
        try? await Task.sleep(for: .seconds(2))
        let opened = await showing(besides: [own])
        let refused = window["made"] ?? ""
        record("incognito add-on page: windows.create opens no incognito window on the extension's page",
            opened.isEmpty && !refused.isEmpty && refused != "a window" && !refused.hasPrefix("no answer"), "the worker said \(refused); \(told(opened))")
        tidy(windows)

        // a site the add-on keeps from loading is no more loaded in incognito
        for (path, does) in [("stopped", "blocks"), ("viewer", "sends to its own page")] {
            let normal = manager.newTab(url: URL(string: site + path + "/normal"), select: false, opensBar: false)
            let hidden = incognito.newTab(url: URL(string: site + path + "/incognito"), select: true, opensBar: false)
            await settle(.seconds(5)) { heard(path + "/normal") && heard(path + "/incognito") }
            record("incognito add-on page: a site the extension \(does) in a normal window is not loaded in incognito either",
                heard(path + "/normal") || !heard(path + "/incognito"),
                "asked for in a normal window \(heard(path + "/normal")), ending at \(normal.webView.url?.absoluteString ?? "nothing"), error \(normal.loadError ?? "none"); in incognito \(heard(path + "/incognito")), ending at \(hidden.webView.url?.absoluteString ?? "nothing"), error \(hidden.loadError ?? "none")")
            manager.close(normal)
            incognito.close(hidden)
        }

        allowed = false
        extensions.setAllowsIncognito(ext, false)
        await everyWay(besides: [own])
        let barred = incognito.newTab(url: nil, select: true, opensBar: false)
        await fromSite("const f = document.createElement('iframe'); f.src = '\(mark("incognito-barred").absoluteString)'; document.body.append(f); 0")(barred)
        try? await Task.sleep(for: .seconds(3))
        emit("incognitoaddon probe: a frame of the page in an incognito site shows \(frameShows) when allowed, \((try? await barred.webView.evaluateJavaScript("document.documentElement.dataset.frame ?? ''")) as? String == "page") when not")
        incognito.close(barred)
        extensions.setAllowsIncognito(ext, true)

        let lasting = pages().filter { ($0.owner.kind != .main || $0.page.isPrivate) && $0.page.webView.configuration.websiteDataStore.isPersistent }
        record("incognito add-on page: no page of the incognito window is on a permanent store", lasting.isEmpty, "\(told(lasting))")
        let last = await ask(own, "{ hello: 1 }"), framedStill = await inFrame() == "page"
        record("incognito add-on page: the extension's saved data has none of the incognito tries",
            last["opened"]?.contains("normal") == true && last["opened"]?.contains("incognito") == false, last["opened"] ?? "nothing")
        record("incognito add-on page: the profile's worker lists no incognito page, the frame included",
            last["pages"]?.contains("normal") == true && last["pages"]?.contains("incognito") == false && framedStill,
            "\(last["pages"] ?? "nothing"), frame showing \(framedStill)")
        incognito.close(framed)
        manager.close(own)
        try? await Task.sleep(for: .seconds(2))
        let cookies = await store.httpCookieStore.allCookies().filter { $0.name == "incognitoaddon" }.count
        let visited = manager.history.entries
            .filter { $0.url.port == Int(server.port) && !$0.url.path().contains("normal") || $0.url.query()?.contains("incognito") == true }
            .map(\.url.absoluteString)
        let timed = await usage(), normalLoads = heard("stopped/normal") || heard("viewer/normal")
        record("incognito add-on page: the profile has no cookie, visit or Screen Time record of the tries",
            cookies == 0 && visited.isEmpty && (normalLoads || !timed.contains("127.0.0.1") || timedBefore.contains("127.0.0.1")),
            "cookies \(cookies), visits \(visited), Screen Time \(timed), before \(timedBefore), a normal window loaded the site \(normalLoads)")

        // whatever asks, an incognito tab or an incognito Scout hands no page a permanent store
        let scout = TabManager(kind: .scout)
        let scoutTab = scout.openScoutSpace(
            like: incognito.currentSpace, adopting: BrowserTab.defaultConfiguration(dataStore: incognito.dataStore(for: incognito.currentSpace)))
        for (name, opener) in [("tab", incognito.newTab(url: nil, select: true, opensBar: false)), ("Scout window", scoutTab)] {
            let shown = Set(NSApp.windows.map(ObjectIdentifier.init))
            let view = opener.onRequestNewTab?(BrowserTab.defaultConfiguration(dataStore: store), WKWindowFeatures())
            record("incognito add-on page: an incognito \(name) opens nothing on a permanent store", opener.isPrivate && view == nil,
                "opener private \(opener.isPrivate), opened \(view != nil), permanent \(view.map { "\($0.configuration.websiteDataStore.isPersistent)" } ?? "-")")
            for window in NSApp.windows where !shown.contains(ObjectIdentifier(window)) { window.close() }
        }
        let added = scout.newTab(url: nil, select: false, opensBar: false)
        record("incognito add-on page: a page added to an incognito page's popup browses in that store",
            added.dataStore === scoutTab.dataStore, "private \(added.isPrivate)")
        scout.windowWillClose()
    }
}
#endif
