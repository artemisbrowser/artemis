// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import os
import WebKit

extension SelfTest {
    /// ⌘W on an incognito window's last tab drops the page and leaves the window open and empty
    /// over the same jar; only closing the window takes the jar
    static func testIncognitoLastTab() async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        weak var page: WKWebView?
        weak var store: WKWebsiteDataStore?
        weak var shell: NSWindow?
        do {
            guard let incognito = await Scripting.openWindow(incognito: true), let window = BrowserWindows.shared.window(of: incognito)
            else { return record("incognito last tab: a new incognito window opens", false) }
            shell = window
            let space = incognito.currentSpace
            do {
                let tab = incognito.newTab(url: URL(string: "https://last-tab.selftest.example/"), select: true)
                await tab.settle()
                page = tab.webView
                store = tab.dataStore
            }
            incognito.isCommandBarVisible = false
            incognito.closeSelectedTab()
            await settle { space.tabs.isEmpty }
            try? await Task.sleep(for: .milliseconds(500))
            let open = window.isVisible && BrowserWindows.shared.manager(for: window) === incognito
            record(
                "incognito last tab: closing it leaves the window open and empty, over the same jar",
                open && space.tabs.isEmpty && store != nil && incognito.dataStore(for: space) === store,
                "open \(open) · \(space.tabs.count) tabs · jar \(store == nil ? "gone" : "held")")
            let dropped = { page.map { $0.spiValue(forKey: "_isClosed") as? Bool == true } ?? true }
            await settle { dropped() }
            record("incognito last tab: its page closes with it", dropped())
            // on a closed window the manager falls back to a browser space: no ⌘W there
            if open {
                incognito.closeSelectedTab()
                try? await Task.sleep(for: .milliseconds(500))
            }
            record(
                "incognito last tab: ⌘W on the empty window leaves it open, as on an empty browser window",
                open && window.isVisible && space.tabs.isEmpty)
            window.performClose(nil)
        }
        await settle(.seconds(10)) { store == nil && shell?.isVisible != true }
        record(
            "incognito last tab: closing the window then takes the jar", store == nil && shell?.isVisible != true,
            "jar \(store == nil ? "gone" : "held")")
    }

    /// a popup from an incognito page is part of incognito after its window closes: what incognito remembers stays
    /// until the popup goes too, and an exception raised meanwhile logs no reason
    static func testIncognitoPopup(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let windows = BrowserWindows.shared, permissions = manager.currentProfile.sitePermissions
        let origin = "https://incognito-popup.selftest.example"
        let counted = { Diagnostics.privateWindows.withLock { $0 } }
        let before = counted()
        guard let incognito = await Scripting.openWindow(incognito: true), let window = windows.window(of: incognito)
        else { return record("incognito popup: a new incognito window opens", false) }
        let opener = incognito.newTab(url: nil, select: true, opensBar: false)
        let page = ScoutWindow.openPopup(
            configuration: opener.webView.configuration, features: WKWindowFeatures(), like: incognito.currentSpace)
        func popup() -> TabManager? { windows.allManagers.first { $0.selectedTab?.madeWebView === page } }
        await settle { popup() != nil }
        guard let popupWindow = popup().flatMap(windows.window(of:)) else {
            window.close()
            return record("incognito popup: its window opens", false)
        }
        let both = counted()
        window.performClose(nil)
        await settle { windows.window(of: incognito) == nil }
        let alone = counted()
        permissions.set(.allow, for: origin, .camera, ephemeral: true)
        Diagnostics.record(
            raised: NSException(name: NSExceptionName("SelfTestPopup"), reason: "no layout for secret.example", userInfo: nil))
        let logged = Diagnostics.recent.last { $0.message.hasPrefix("SelfTestPopup") }?.message ?? "nothing logged"
        record(
            "incognito popup: with only a popup left an exception loses its reason, and the popup still counts",
            both == before + 2 && alone == before + 1 && logged.hasPrefix("SelfTestPopup: in a private window"),
            "\(before) \(both) \(alone), \(logged.prefix(60))")

        let second = await Scripting.openWindow(incognito: true)
        second.flatMap(windows.window(of:))?.performClose(nil)
        await settle { second.flatMap(windows.window(of:)) == nil }
        let kept = permissions.decision(for: origin, .camera, ephemeral: true) == .allow
        popupWindow.performClose(nil)
        await settle { popup() == nil }
        let forgotten = permissions.decision(for: origin, .camera, ephemeral: true) == nil
        record(
            "incognito popup: a remembered answer lasts while a popup is open, and goes as the last one closes",
            second != nil && kept && forgotten && counted() == before,
            "second window \(second != nil), kept \(kept), forgotten \(forgotten), counted \(before) then \(counted())")
        permissions.forget(origin, .camera, ephemeral: true)
    }
}
#endif
