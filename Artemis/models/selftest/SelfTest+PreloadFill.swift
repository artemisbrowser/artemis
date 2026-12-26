// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// Bitwarden on a login page the command bar preloaded and Return adopted, against the same page reached with
    /// preloading off. needs the lab vault (tools/parity-vault/vault.sh up); only when named
    static func testPreloadFill(manager: TabManager) async {
        let em = ExtensionManager.shared
        let defaults = UserDefaults.standard
        let was = defaults.object(forKey: TabManager.preloadsTopHitKey)
        defer {
            manager.dropTopHit()
            defaults.set(was, forKey: TabManager.preloadsTopHitKey)
        }
        em.isMasterEnabled = true
        for _ in 0..<100 where !em.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("preload fill: a window", false) }
        guard let leaf = await labVaultCertificate(URL(string: "https://127.0.0.1:8222/alive")!) else {
            return note("preload fill: skipped, no lab vault (tools/parity-vault/vault.sh up)")
        }
        guard let server = LiveLoopback(reply: { _, _ in
            let body = Data(parityPage("/login").utf8)
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }) else { return record("preload fill: a local login page", false) }
        defer { server.close() }
        let host = "127.0.0.1:\(server.port)"
        let kept = Set(manager.allTabs.map(\.id))
        defer { for other in manager.allTabs where !kept.contains(other.id) { manager.close(other) } }

        let bitwarden: InstalledExtension
        do {
            bitwarden = try await em.installFromStore(
                pageURL: URL(string: "https://addons.mozilla.org/firefox/addon/bitwarden-password-manager/")!)
        } catch { return record("preload fill: Bitwarden installs from AMO", false, error.localizedDescription) }
        em.setEnabled(bitwarden, true, in: Profile.defaultID)
        defer { em.remove(bitwarden) }
        let context = bitwarden.context(in: Profile.defaultID)
        await settle(.seconds(10)) { context.value(forKey: "_backgroundWebView") != nil }
        let background = context.value(forKey: "_backgroundWebView") as? WKWebView
        VaultTrust.install(on: background, leaf: leaf)

        // an open tab on the host makes it the bar's pick
        let seed = manager.newTab(url: URL(string: "http://\(host)/seed")!, select: true)
        await seed.settle()
        try? await Task.sleep(for: .seconds(3))
        for tab in manager.currentSpace.tabs where tab !== seed && !kept.contains(tab.id) { manager.close(tab) }
        func front(_ tab: BrowserTab) {
            becomeKey(window)
            manager.selectedTabID = tab.id
            window.makeFirstResponder(tab.webView)
        }
        func popup() async -> WKWebView? {
            em.action(for: bitwarden)?.closePopup()
            em.performAction(for: bitwarden)
            var view: WKWebView?
            await settle(.seconds(10)) {
                view = em.action(for: bitwarden)?.loadedPopupWebView
                return view?.window?.isVisible == true
            }
            VaultTrust.install(on: view, leaf: leaf)
            return view?.window?.isVisible == true ? view : nil
        }
        func closePopup() async {
            _ = try? await em.action(for: bitwarden)?.loadedPopupWebView?.evaluateJavaScript("setTimeout(() => window.close(), 0); 0")
            await settle(.seconds(3)) { !em.shownPopups.contains(bitwarden.id) }
        }
        func until(_ view: WKWebView?, _ js: String, _ timeout: Duration) async -> Bool {
            var done = false
            await settle(timeout) {
                done = (try? await view?.callAsyncJavaScript(js, contentWorld: .page)) as? Bool == true
                return done
            }
            return done
        }
        front(seed)
        let signedIn = await until(await popup(), bitwardenSignIn, .seconds(90))
        await closePopup()
        guard signedIn else { return record("preload fill: Bitwarden signs in to the lab vault", false) }

        /// the bar opened, "12" typed toward the host, Return; the tab it leaves selected, which with preloading on
        /// must be the held page itself, never reloaded
        func viaBar(_ preload: Bool) async -> BrowserTab? {
            defaults.set(preload, forKey: TabManager.preloadsTopHitKey)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(300))
            manager.openNewTabBar()
            await settle(.seconds(6)) { barHasKeyboard(window) }
            try? await Task.sleep(for: .milliseconds(150))
            guard let field = window.firstResponder as? NSTextView, barHasKeyboard(window) else { return nil }
            for letter in "12" {
                field.insertText(String(letter), replacementRange: field.selectedRange())
                try? await Task.sleep(for: .milliseconds(150))
            }
            var held: BrowserTab?
            if preload {
                guard let tab = manager.heldTopHit?.tab, manager.heldTopHit?.host == host else { return nil }
                await settle(.seconds(10)) { tab.url != nil && !tab.isLoading }
                try? await Task.sleep(for: .seconds(2))
                _ = try? await tab.webView.evaluateJavaScript("window.__held = true; 0")
                held = tab
            }
            let before = manager.selectedTab
            field.insertNewline(nil)
            await settle(.seconds(10)) { manager.selectedTab !== before && manager.selectedTab?.isLoading == false }
            try? await Task.sleep(for: .seconds(2))
            guard let adopted = manager.selectedTab, adopted !== before else { return nil }
            if let held {
                let kept = (try? await adopted.webView.evaluateJavaScript("window.__held === true")) as? Bool == true
                guard adopted === held, kept else { return nil }
            }
            return adopted
        }
        func inlineMenu(_ tab: BrowserTab) async -> Bool {
            front(tab)
            _ = try? await tab.webView.evaluateJavaScript("document.activeElement?.blur(); window.__kids = \(customCount); 0")
            try? await Task.sleep(for: .milliseconds(500))
            _ = try? await tab.webView.evaluateJavaScript("const u = document.querySelector('#user'); u.focus(); u.click(); 0")
            let shown = await until(tab.webView, "return \(customCount) > window.__kids", .seconds(6))
            _ = try? await tab.webView.evaluateJavaScript("document.activeElement?.blur(); 0")
            try? await Task.sleep(for: .seconds(1))
            return shown
        }
        func shortcut(_ tab: BrowserTab) async -> Bool {
            front(tab)
            _ = try? await tab.webView.evaluateJavaScript("for (const f of document.querySelectorAll('input')) f.value = ''; 0")
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "L", charactersIgnoringModifiers: "l",
                isARepeat: false, keyCode: 37), context.performCommand(for: event)
            else { return false }
            return await until(tab.webView, filled, .seconds(8))
        }
        func listed(_ tab: BrowserTab) async -> Bool {
            front(tab)
            let view = await popup()
            let found = await until(view, "return [...document.querySelectorAll('button')].some(b => b.innerText.trim() == 'Fill')", .seconds(10))
            await closePopup()
            return found
        }
        func check(_ label: String, _ tab: BrowserTab) async {
            let menu = await inlineMenu(tab)
            let fill = await shortcut(tab)
            let popupLists = await listed(tab)
            record(
                "preload fill: \(label): inline menu on focus, ⌘⇧L fills, the popup lists the login",
                menu && fill && popupLists, "menu \(menu), shortcut \(fill), popup \(popupLists)")
        }

        guard let adopted = await viaBar(true) else {
            return record("preload fill: Return adopts the held page without reloading it", false)
        }
        await check("preloaded", adopted)

        guard let plain = await viaBar(false) else { return record("preload fill: Return opens the page with preloading off", false) }
        await check("preloading off", plain)
    }

    /// custom elements in the page, which is all Bitwarden's inline menu shows of itself
    private static let customCount = "[...document.querySelectorAll('*')].filter(e => e.tagName.includes('-')).length"

    /// the saved login in the page's fields
    private static let filled = """
        return document.querySelector('#user').value == 'lab-user' && document.querySelector('#pass').value == 'lab-password-42'
        """
}
#endif
