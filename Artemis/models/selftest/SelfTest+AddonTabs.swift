// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the tab an add-on is told is active is the page on screen, and a tab browsing in another profile
    /// than its space's is its own profile's add-ons' alone
    static func testAddonTabs(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-addontabs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Tabs Probe", "version": "1.0",
            "permissions": ["tabs", "sessions", "contextMenus", "search"], "action": ["default_title": "Tabs Probe"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? "<!doctype html><head><title>probe</title></head>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let server = LiveLoopback(reply: { path, _ in
            let body = "<!doctype html><title>\(path.dropFirst())</title><body>site"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        }) else { return record("add-on tabs: a server", false) }
        defer { server.close() }
        guard let ext = try? await extensions.installFromDisk(root) else { return record("add-on tabs: the probe installs", false) }
        defer { extensions.remove(ext) }

        let home = manager.currentSpace, homeShown = manager.selectedTabID
        let space = manager.createSpace(name: "Add-on Tabs", icon: "circle", appearance: home.appearance, profileID: home.profileID)
        manager.isCommandBarVisible = false
        let stage = AddonTabsStage(manager: manager, ext: ext, site: "http://127.0.0.1:\(server.port)/", space: space)
        let favourite = BrowserTab(restoring: stage.url("favourite"), pinned: false)
        favourite.isEssential = true
        manager.wire(favourite)
        manager.essentials.append(favourite)
        defer {
            manager.essentials.removeAll { $0 === favourite }
            manager.selectSpace(home)
            manager.deleteSpace(space)
            manager.selectedTabID = homeShown
        }
        guard let own = await stage.probe(in: space) else { return record("add-on tabs: the probe's page opens", false) }
        let plain = await stage.page("plain"), other = await stage.page("other")

        manager.selectedTabID = plain.id
        let overSpace = await stage.active(own)
        manager.selectedTabID = favourite.id
        await settle(.seconds(10)) { favourite.url != nil && !favourite.isLoading }
        let overFavourite = await stage.active(own)
        record(
            "add-on tabs: the active tab is the page on screen, a favourite over its space's own tab too",
            overSpace == "/plain" && overFavourite == "/favourite", "tab in front \(overSpace), favourite in front \(overFavourite)")

        manager.selectedTabID = plain.id
        // what another window showing this space last picked
        space.selectedTabID = other.id
        let picked = await stage.active(own), shown = manager.selectedTab === plain
        space.selectedTabID = plain.id
        record(
            "add-on tabs: the active tab is this window's own pick, not the last one made in any window",
            shown && picked == "/plain", "on screen still \(shown), active \(picked)")
        await tabOfAnotherProfile(stage, own: own, plain: plain)
    }

    private static func tabOfAnotherProfile(_ stage: AddonTabsStage, own: BrowserTab, plain: BrowserTab) async {
        let (manager, ext, space) = (stage.manager, stage.ext, stage.space)
        let extensions = ExtensionManager.shared, bridge = ExtensionAPIBridge.shared
        let wasOn = UserDefaults.standard.object(forKey: TabProfiles.key)
        let profile = manager.createProfile(name: "Add-on Tabs Other", icon: "briefcase")
        let away = manager.createSpace(name: "Add-on Tabs Away", icon: "circle", appearance: space.appearance, profileID: profile.id)
        manager.isCommandBarVisible = false
        let bangs = Bangs.custom, engine = manager.core.profile(of: space).searchEngine
        defer {
            Bangs.setCustom(bangs)
            manager.core.profile(of: space).searchEngine = engine
            manager.endTabProfiles()
            manager.selectSpace(space)
            manager.deleteSpace(away)
            manager.deleteProfile(profile)
            UserDefaults.standard.set(wasOn, forKey: TabProfiles.key)
        }
        // a loopback engine, so search.query reaches nothing outside the Mac
        guard let theirs = await stage.probe(in: away),
            let local = Bangs.make(trigger: "selftestaddontabs", name: "Tabs", template: stage.site + "found?q={q}", suggest: "")
        else { return record("add-on tabs: the other profile's probe opens", false) }
        Bangs.setCustom(bangs + [local])
        manager.core.profile(of: space).searchEngine = .bang(local.trigger)
        for (probe, name) in [(own, "Space Item"), (theirs, "Tab Item")] {
            _ = await stage.ask(
                probe,
                """
                globalThis.clicked = [];
                chrome.action.onClicked.addListener((tab) => clicked.push(tab?.url ? new URL(tab.url).pathname : "no tab"));
                await new Promise((made) => chrome.contextMenus.create({ id: "item", title: "\(name)", contexts: ["all"] }, made));
                return "ready";
                """)
        }
        /// what the space's add-on hears of a press on its button
        func press() async -> String {
            _ = await stage.ask(own, "clicked.length = 0; return ''")
            extensions.performAction(for: ext)
            var heard = ""
            await settle(.seconds(5)) {
                heard = await stage.ask(own, "return clicked.join(' ')")
                return !heard.isEmpty
            }
            return heard
        }
        func offered(on tab: BrowserTab) -> String {
            let menu = NSMenu()
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: tab.webView.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return "no event" }
            tab.webView.willOpenMenu(menu, with: event)
            return menu.items.map(\.title).filter { ["Space Item", "Tab Item"].contains($0) }.joined(separator: ", ")
        }

        manager.selectSpace(space)
        let moved = await stage.page("moved")
        manager.selectedTabID = moved.id
        let before = await stage.tabs(own, "{}"), pressedBefore = await press(), offeredBefore = offered(on: moved)
        UserDefaults.standard.set(true, forKey: TabProfiles.key)
        manager.changeProfile(of: [moved], to: profile.id)
        await settle(.seconds(10)) { moved.profileID == profile.id && moved.url == stage.url("moved") && !moved.isLoading }

        let ownTabs = await stage.tabs(own, "{}"), ownActive = await stage.active(own)
        record(
            "add-on tabs: a tab moved to another profile leaves its space's add-ons, the active tab included",
            before == "/favourite /moved /other /plain" && ownTabs == "/favourite /other /plain" && ownActive.isEmpty,
            "before [\(before)], after [\(ownTabs)], active [\(ownActive)]")
        let theirTabs = await stage.tabs(theirs, "{}"), theirActive = await stage.active(theirs)
        record(
            "add-on tabs: and is its new profile's add-ons', active while it is on screen",
            theirTabs == "/moved" && theirActive == "/moved", "their tabs [\(theirTabs)], active [\(theirActive)]")

        manager.toggleEssential(moved)
        let kept = moved.isEssential && manager.selectedTab === moved && moved.profileID == profile.id
        let favouriteTabs = await stage.tabs(theirs, "{}"), favouriteActive = await stage.active(theirs)
        let besideFavourite = await stage.tabs(own, "{}")
        manager.toggleEssential(moved)
        record(
            "add-on tabs: made a favourite there, it stays its own profile's add-ons', listed and active",
            kept && favouriteTabs == "/moved" && favouriteActive == "/moved" && besideFavourite == "/favourite /other /plain",
            "a favourite in front \(kept), their tabs [\(favouriteTabs)], active [\(favouriteActive)], the space's [\(besideFavourite)]")

        let home = await stage.page("home", in: away)
        // this window's own pick in each space
        manager.selectSpace(away)
        manager.selectedTabID = home.id
        manager.selectSpace(space)
        manager.selectedTabID = moved.id
        space.requiresUnlock = true
        let isShut = SpaceLock.shared.isLocked(space) && manager.selectedTab === moved
        let shutTabs = await stage.tabs(theirs, "{}"), shutActive = await stage.active(theirs)
        space.requiresUnlock = false
        record(
            "add-on tabs: with that space locked, its new profile's add-ons see their own space",
            isShut && shutTabs == "/home" && shutActive == "/home",
            "locked with the tab in front \(isShut), their tabs [\(shutTabs)], active [\(shutActive)]")
        let pressed = await press()
        record(
            "add-on tabs: a press on the space's add-on doesn't hand it that tab",
            pressedBefore == "/moved" && pressed == "no tab", "before [\(pressedBefore)], after [\(pressed)]")
        let items = offered(on: moved), plainItems = offered(on: plain)
        record(
            "add-on tabs: a page's menu holds the items of its own profile's add-ons",
            offeredBefore == "Space Item" && items == "Tab Item" && plainItems == "Space Item",
            "before [\(offeredBefore)], moved [\(items)], a tab left alone [\(plainItems)]")

        let known = Set(manager.allTabs.map(\.id))
        let searched = await bridge.handle(
            ["artemisCompat": "search.query", "text": "selftest", "disposition": "CURRENT_TAB"], for: ext.context(in: space.profileID))
        let made = manager.allTabs.filter { !known.contains($0.id) }
        record(
            "add-on tabs: a search the space's add-on asks for in the current tab opens beside that tab, never in it",
            searched?["ok"] as? Bool == true && moved.lastAttemptedURL?.path() != "/found" && moved.url == stage.url("moved") && made.count == 1,
            "answered \(searched ?? [:]), moved at \(moved.url?.path() ?? "nothing"), \(made.count) made")
        made.forEach { manager.close($0) }

        let id = moved.id.uuidString, plainID = plain.id.uuidString
        manager.close(moved)
        manager.close(plain)
        let closed = "return (await chrome.sessions.getRecentlyClosed()).filter((one) => (one.tab?.url ?? '').startsWith('\(stage.site)'))"
            + ".map((one) => new URL(one.tab.url).pathname).join(' ')"
        let ownClosed = await stage.ask(own, closed), theirClosed = await stage.ask(theirs, closed)
        let restore = { (id: String) in "return (await chrome.sessions.restore('\(id)'))?.tab?.url ?? 'refused'" }
        let ownRestore = await stage.ask(own, restore(id)), stillClosed = manager.closedTabs.contains { $0.id == moved.id }
        let theirRestore = await stage.ask(theirs, restore(id))
        let back = manager.allTabs.first { $0.id == moved.id }
        record(
            "add-on tabs: once closed, only its own profile's add-ons list it and can bring it back, on that profile",
            ownClosed.contains("/plain") && !ownClosed.contains("/moved") && theirClosed == "/moved"
                && ownRestore == "refused" && stillClosed && theirRestore == stage.url("moved").absoluteString && back?.profileID == profile.id,
            "space's [\(ownClosed)] \(ownRestore), tab's [\(theirClosed)] \(theirRestore), back on its profile \(back?.profileID == profile.id)")
        let plainRestore = await stage.ask(own, restore(plainID))
        record(
            "add-on tabs: the answer to bringing a tab back names its address",
            plainRestore == stage.url("plain").absoluteString && manager.allTabs.contains { $0.id == plain.id }, plainRestore)
    }

    /// the probe's pages and sites, and what each instance answers
    private struct AddonTabsStage {
        let manager: TabManager
        let ext: InstalledExtension
        let site: String
        let space: Space

        func url(_ name: String) -> URL { URL(string: site + name)! }

        /// the add-on's own page in `space`, run by that space's profile
        func probe(in space: Space) async -> BrowserTab? {
            ExtensionManager.shared.setEnabled(ext, true, in: space.profileID)
            let context = ext.context(in: space.profileID)
            await SelfTest.settle(.seconds(10)) { context.isLoaded }
            let tab = manager.newTab(
                url: context.baseURL.appendingPathComponent("page.html"), configuration: context.pageConfiguration, select: false,
                in: space, opensBar: false)
            await SelfTest.settle(.seconds(10)) { tab.webView.title == "probe" }
            return tab.webView.title == "probe" ? tab : nil
        }

        func page(_ name: String, in other: Space? = nil) async -> BrowserTab {
            let tab = manager.newTab(url: url(name), select: false, in: other ?? space, opensBar: false)
            await SelfTest.settle(.seconds(10)) { tab.url == url(name) && !tab.isLoading }
            return tab
        }

        func ask(_ probe: BrowserTab, _ script: String) async -> String {
            do {
                return try await probe.webView.callAsyncJavaScript(script, contentWorld: .page) as? String ?? "no text"
            } catch { return "failed: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)" }
        }

        /// the sites' paths in `query`, in name order
        func tabs(_ probe: BrowserTab, _ query: String) async -> String {
            await ask(
                probe,
                "return (await chrome.tabs.query(\(query))).filter((tab) => (tab.url ?? '').startsWith('\(site)'))"
                    + ".map((tab) => new URL(tab.url).pathname).sort().join(' ')")
        }

        func active(_ probe: BrowserTab) async -> String { await tabs(probe, "{ active: true, currentWindow: true }") }
    }
}
#endif
