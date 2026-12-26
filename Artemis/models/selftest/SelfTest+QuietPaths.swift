// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a dormant pin closed back to its address has no page; a Dark Boost covering every site leaves it without one
    static func testBoostDormantPin(manager: TabManager) async {
        let name = "boosts: a Dark Boost on every site makes no page for a dormant pin closed back to its address"
        guard PerfFlags.makesWebViewsLazily, BoostInjection.isEnabled else {
            return record(name, false, "lazy \(PerfFlags.makesWebViewsLazily), Boosts \(BoostInjection.isEnabled)")
        }
        let space = manager.currentSpace
        let pin = BrowserTab(restoring: URL(string: "https://dormant-pin.selftest.example/")!, pinned: true)
        space.tabs.append(pin)
        defer { space.tabs.removeAll { $0 === pin } }
        pin.closeToPinned()
        let dormant = pin.url != nil && pin.madeWebView == nil
        var dark = Boost(host: Boost.everySite)
        dark.style = BoostStyle(dark: true)
        BoostStore.shared.put(dark, saving: false, unsaved: true)
        let (made, darkened) = (pin.madeWebView != nil, pin.boostDark)
        BoostStore.shared.remove(dark)
        record(name, dormant && !made && darkened, "dormant \(dormant), page made \(made), dark \(darkened)")
    }

    /// only a pinned tab or a favourite is ever renamed, so another tab's settled title asks Intelligence nothing
    static func testTidyPlainTab(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let was = defaults.object(forKey: IntelligenceKeys.tidyTitles)
        defaults.set(true, forKey: IntelligenceKeys.tidyTitles)
        defer { defaults.set(was, forKey: IntelligenceKeys.tidyTitles) }
        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        let before = Addons.canRunAsked
        tab.onDidSettleTitle?(URL(string: "https://plain.selftest.example/")!, "A long page title that a pin would have shortened")
        let asked = Addons.canRunAsked - before
        record(
            "tidyplain: a settled title in a tab neither pinned nor a favourite asks Intelligence nothing",
            tab.onDidSettleTitle != nil && !tab.isPinned && !tab.isEssential && asked == 0, "asked \(asked)")
    }

    /// a badge set for a tab the buttons don't show leaves them alone; one for the shown tab redraws them
    static func testActionBackgroundTab() async {
        let name = "actionbackground: a badge for a background tab redraws no button, one for the shown tab does"
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        guard let tabs = manager.tabManager else { return record(name, false, "no main window") }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-actionbackground-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Background Badge", "version": "1.0", "action": [:],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? "<html><body>badge</body></html>".write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await manager.installFromDisk(root) else { return record(name, false, "the probe didn't install") }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true)
        for _ in 0..<100 where ext.contexts[Profile.defaultID]?.isLoaded != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let context = ext.contexts[Profile.defaultID], context.isLoaded else { return record(name, false, "the probe didn't load") }
        let url = context.baseURL.appendingPathComponent("page.html")
        let behind = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: false)
        defer { tabs.close(behind) }
        behind.load(url)
        let shown = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
        defer { tabs.close(shown) }
        shown.load(url)
        for _ in 0..<100 where [behind, shown].contains(where: { $0.webView.url == nil || $0.webView.isLoading }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let id = { (tab: BrowserTab) async -> Int in
            (try? await tab.webView.callAsyncJavaScript("return (await chrome.tabs.getCurrent())?.id ?? -1", contentWorld: .page)) as? Int ?? -1
        }
        let badge = { (tab: BrowserTab, text: String) async -> String in
            let tabID = await id(tab)
            return (try? await shown.webView.callAsyncJavaScript("""
                try { await chrome.action.setBadgeText({ tabId: \(tabID), text: "\(text)" }); return "ok"; } catch (e) { return String(e); }
                """, contentWorld: .page)) as? String ?? "no reply"
        }
        let start = ext.actionRevision
        let setBehind = await badge(behind, "3")
        try? await Task.sleep(for: .milliseconds(800))
        let behindBumps = ext.actionRevision - start
        let behindBadge = context.action(for: behind)?.badgeText ?? "nil"
        let setShown = await badge(shown, "4")
        for _ in 0..<40 where ext.actionRevision == start + behindBumps { try? await Task.sleep(for: .milliseconds(50)) }
        let shownBumps = ext.actionRevision - start - behindBumps
        record(
            name,
            behindBadge == "3" && behindBumps == 0 && shownBumps > 0 && manager.actionTab === shown,
            "behind \(setBehind) badge \(behindBadge) bumps \(behindBumps), shown \(setShown) bumps \(shownBumps), "
                + "action tab is shown \(manager.actionTab === shown)")
    }
}
#endif
