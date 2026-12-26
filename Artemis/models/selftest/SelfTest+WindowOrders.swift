// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

/// Open in Incognito Window on a link, and the space New Window starts on
extension SelfTest {
    /// the menu a real right-click at `point`, in the page's own coordinates, raises over `tab`; closed as it opens
    private static func linkMenu(of tab: BrowserTab, at point: NSPoint) async -> NSMenu? {
        guard let window = tab.webView.window else { return nil }
        var menu: NSMenu?
        var closed = false
        let center = NotificationCenter.default
        // a menu told to close as its tracking begins can miss it; the next turn of its own loop can't
        let opens = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                menu = note.object as? NSMenu
                RunLoop.main.perform(inModes: [.eventTracking, .common]) { MainActor.assumeIsolated { menu?.cancelTracking() } }
            }
        }
        let closes = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { closed = true }
        }
        defer { [opens, closes].forEach(center.removeObserver) }
        let view = tab.webView
        let spot = view.convert(NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y), to: nil)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ).map(window.sendEvent)
        }
        await settle(.seconds(5)) { menu != nil && closed }
        note("window orders: menu \(menu != nil), closed \(closed), window key \(window.isKeyWindow)")
        return menu
    }

    static func testOpenInIncognito(manager: TabManager) async {
        let windows = BrowserWindows.shared, title = "Open in Incognito Window"
        func incognitos() -> [TabManager] { windows.allManagers.filter { $0.kind == .incognito } }
        incognitos().forEach { windows.window(of: $0)?.close() }
        guard let echo = serveEcho(header: "Set-Cookie: planted_selftest=1\r\n"), let window = windows.window(of: manager) else {
            return record("open in incognito: a server and a window", false)
        }
        let link = URL(string: "http://127.0.0.1:\(echo.port)/incognito-selftest-link")!
        guard let served = serveLoopback(
            """
            <!doctype html><style>a { position: fixed; left: 0; width: 100%; height: 100px }</style>
            <a style="top: 0" href="\(link)">page</a><a style="top: 120px" href="mailto:nobody@selftest.example">mail</a>
            """)
        else { return record("open in incognito: a server and a window", false) }
        let page = URL(string: "http://127.0.0.1:\(served.port)/links")!
        let before = manager.selectedTabID
        let planting = manager.newTab(url: URL(string: "http://127.0.0.1:\(echo.port)/plant")!, select: false)
        let tab = manager.newTab(url: page, select: true)
        defer {
            incognitos().forEach { windows.window(of: $0)?.close() }
            [planting, tab].forEach { manager.close($0) }
            manager.selectedTabID = before
            close(echo.socket)
            close(served.socket)
        }
        func text(_ tab: BrowserTab?) async -> String {
            (try? await tab?.webView.evaluateJavaScript("(opener ? 'OPENER ' : '') + document.body.innerText") as? String) ?? ""
        }
        /// the pages in incognito windows that have shown the link
        func opened() -> [BrowserTab] { incognitos().flatMap(\.currentSpace.tabs).filter { $0.url == link && !$0.isLoading } }
        func choose(_ item: NSMenuItem?) { item.flatMap { item in item.action.map { _ = NSApp.sendAction($0, to: item.target, from: item) } } }

        await settle(.seconds(10)) { !planting.isLoading && planting.url != nil && !tab.isLoading && tab.url == page }
        planting.webView.reload()
        var planted = ""
        await settle(.seconds(5)) { planted = await text(planting); return planted.contains("planted_selftest=1") }
        manager.isCommandBarVisible = false
        becomeKey(window)
        await settle { tab.webView.window === window }
        try? await Task.sleep(for: .milliseconds(500))

        let menu = await linkMenu(of: tab, at: NSPoint(x: 60, y: 50))
        let titles = menu?.items.map(\.title) ?? []
        let mail = await linkMenu(of: tab, at: NSPoint(x: 60, y: 170))?.items.map(\.title) ?? []
        record(
            "open in incognito: the item follows Open Link in New Tab on a web link",
            titles.firstIndex(of: title).map { $0 > 0 && titles[$0 - 1] == "Open Link in New Tab" } == true, "\(titles)")
        record("open in incognito: a mail link has no such item", !mail.isEmpty && !mail.contains(title), "\(mail)")

        let tabs = manager.allTabs.count
        choose(menu?.items.first { $0.title == title })
        await settle(.seconds(8)) { !opened().isEmpty }
        let head = await text(opened().first)
        record(
            "open in incognito: with none open, a new incognito window shows the page, with no command bar over it",
            incognitos().count == 1 && opened().count == 1 && incognitos().first?.isCommandBarVisible == false
                && incognitos().first?.currentSpace.tabs.count == 1,
            "windows \(incognitos().count), pages \(opened().count)")
        record(
            "open in incognito: the load carries no cookie, no referrer and no opener",
            planted.contains("planted_selftest=1") && head.contains("GET /incognito-selftest-link")
                && !["cookie:", "referer:", "opener"].contains { head.lowercased().contains($0) }, head)
        try? await Task.sleep(for: .seconds(1))
        let session = (try? JSONEncoder().encode(manager.sessionSnapshot())).map { String(decoding: $0, as: UTF8.self) } ?? ""
        record(
            "open in incognito: history, the saved session and the browser window never hold the link",
            HistoryStore.search("incognito-selftest-link", in: manager.profiles.map(\.history)).isEmpty
                && !session.isEmpty && !session.contains("incognito-selftest-link")
                && manager.allTabs.filter { $0.url == link && !$0.isPrivate }.isEmpty && !manager.closedTabs.contains { $0.url == link },
            "tabs \(tabs) → \(manager.allTabs.count)")

        guard let hush = incognitos().first, let privateWindow = windows.window(of: hush) else {
            return record("open in incognito: the front incognito window takes the next link", false)
        }
        let own = hush.newTab(url: page, select: true)
        await settle(.seconds(8)) { !own.isLoading && own.url == page && own.webView.window === privateWindow }
        becomeKey(privateWindow)
        try? await Task.sleep(for: .milliseconds(500))
        let inside = await linkMenu(of: own, at: NSPoint(x: 60, y: 50))?.items.map(\.title) ?? []
        record(
            "open in incognito: an incognito window keeps only Open Link in New Tab",
            inside.contains("Open Link in New Tab") && !inside.contains(title), "\(inside)")

        SpaceLock.shared.requireUnlock(for: hush.currentSpace)
        SpaceLock.shared.relock()
        becomeKey(window)
        choose(await linkMenu(of: tab, at: NSPoint(x: 60, y: 50))?.items.first { $0.title == title })
        await settle(.seconds(8)) { opened().count == 2 }
        let shut = SpaceLock.shared.isLocked(hush.currentSpace)
        let hidden = hush.selectedTab?.webView.window == nil
        let front = NSApp.orderedWindows.first { windows.manager(for: $0) != nil } === privateWindow
        await SpaceLock.shared.unlock(hush.currentSpace)
        await settle(.seconds(5)) { hush.selectedTab?.webView.window === privateWindow }
        record(
            "open in incognito: a locked front incognito window takes the link and stays locked, then shows it once unlocked",
            incognitos().count == 1 && opened().count == 2 && front && shut && hidden && hush.selectedTab?.url == link
                && hush.selectedTab?.webView.window === privateWindow,
            "windows \(incognitos().count), pages \(opened().count), front \(front), locked \(shut), hidden \(hidden), "
                + "shows \(hush.selectedTab?.url?.path() ?? "nil")")
    }

    static func testNewWindowSpace(manager: TabManager) async {
        let windows = BrowserWindows.shared
        let home = manager.currentSpace
        guard let first = manager.spaces.first, let item = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
            .first(where: { $0.title == ShortcutCommand.newWindow.title }), let action = item.action
        else { return record("new window: a space and the menu item", false) }
        let other = manager.createSpace(
            name: "SelfTest Second", icon: "star.fill", appearance: SpacePreset.all[1].appearance, profileID: first.profileID)
        manager.isCommandBarVisible = false
        let wasLocked = first.requiresUnlock
        defer {
            first.requiresUnlock = wasLocked
            manager.selectSpace(home)
            manager.deleteSpace(other)
            manager.undo.removeAllActions()
            manager.isCommandBarVisible = false
        }
        /// what `open` opened, looked at by `check`, then closed
        func opening(_ name: String, _ open: () async -> Void, _ check: (TabManager) -> Bool) async {
            let known = windows.mainManagers.map(ObjectIdentifier.init)
            await open()
            var made: TabManager?
            await settle(.seconds(6)) {
                made = windows.mainManagers.first { !known.contains(ObjectIdentifier($0)) }
                return made != nil
            }
            try? await Task.sleep(for: .milliseconds(700))
            record(
                name, made.map(check) == true && manager.currentSpace === other,
                "opened on \(made?.currentSpace.name ?? "nothing"), strip at \(made?.spacePagePosition ?? -1), first is \(first.name)")
            made.flatMap(windows.window(of:))?.close()
        }
        func choose() { NSApp.sendAction(action, to: item.target, from: item) }
        let usual = first.selectedTab?.id ?? first.firstOpenTab?.id

        await opening("new window: opens on the first space with its usual tab, whatever space the window in front shows", { choose() }) {
            $0.currentSpace === first && $0.spacePagePosition == 0 && ($0.selectedTab?.isEssential == true || $0.selectedTab?.id == usual)
        }
        SpaceLock.shared.requireUnlock(for: first)
        SpaceLock.shared.relock()
        await opening("new window: a locked first space opens locked", { choose() }) {
            $0.currentSpace === first && SpaceLock.shared.isLocked(first) && $0.selectedTab?.webView.window == nil
        }
        first.requiresUnlock = wasLocked
        await opening("new window: with every window closed before, the kept window comes back on the first space", {
            windows.seed = TabManager(kind: .main, startingOn: other.id)
            choose()
        }) { $0.currentSpace === first && $0.spacePagePosition == 0 }
        await opening("new window: the Dock icon brings the kept window back on the space it had", {
            windows.seed = TabManager(kind: .main, startingOn: other.id)
            IncognitoWindow.chooseNewWindowItem(.newWindow)
        }) { $0.currentSpace === other }
        await opening("new window: AppleScript's opens on the front window's space as before", {
            _ = await Scripting.openWindow(incognito: false)
        }) { $0.currentSpace === other }
    }
}
#endif
