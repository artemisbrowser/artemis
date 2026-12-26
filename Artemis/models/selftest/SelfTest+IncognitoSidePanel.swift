// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// which window an add-on's side panel opens over; closes every browser window
    static func testIncognitoSidePanel(manager: TabManager) async {
        let defaults = UserDefaults.standard, wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let windows = BrowserWindows.shared, extensions = ExtensionManager.shared, bridge = ExtensionAPIBridge.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-incognitopanel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Panel Probe", "version": "1.0",
            "permissions": ["sidePanel"], "side_panel": ["default_path": "panel.html"], "action": [String: String](),
        ]).write(to: root.appendingPathComponent("manifest.json"))
        try? "<!doctype html><head><title>Panel</title></head><body>panel</body>".write(
            to: root.appendingPathComponent("panel.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await extensions.installFromDisk(root) else { return record("side panel: the probe installs", false) }
        defer { extensions.remove(ext) }
        extensions.setEnabled(ext, true)
        let context = ext.context(in: manager.currentProfile.id)
        await settle(.seconds(10)) { context.isLoaded }
        _ = await bridge.handle(["artemisCompat": "sidePanel.configure", "openPanelOnActionClick": true], for: context)

        func panel() -> NSWindow? {
            NSApp.windows.first { $0 is NSPanel && $0.title == ext.name && $0.contentView is WKWebView && $0.isVisible }
        }
        func bringForward(_ window: NSWindow) async -> Bool {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await settle { NSApp.mainWindow === window && windows.current === windows.manager(for: window) }
            return NSApp.mainWindow === window && windows.current === windows.manager(for: window)
        }
        /// the kind of window the panel hangs on after the add-on asks for it, or after its button is pressed
        func open(button: Bool = false) async -> String {
            if button {
                extensions.performAction(for: ext)
            } else {
                bridge.gestured(context)
                _ = await bridge.handle(["artemisCompat": "sidePanel.open"], for: context)
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard let shown = panel() else { return "no panel" }
            return windows.manager(for: shown.parent).map { "\($0.kind)" } ?? "a panel on no window of ours"
        }
        func close() async {
            _ = await bridge.handle(["artemisCompat": "sidePanel.close"], for: context)
            await settle { panel() == nil }
        }
        func browsers() -> [NSWindow] { windows.mainManagers.compactMap(windows.window(of:)) }

        guard let browser = browsers().first else { return record("side panel: a browser window is open", false) }
        let inFront = await bringForward(browser), control = await open()
        await close()
        record("side panel: over a browser window it opens there", inFront && control == "main", "in front \(inFront), \(control)")

        IncognitoWindow.open()
        let hidden = { windows.allManagers.first { $0.kind == .incognito } }
        await settle(.seconds(10)) { hidden().flatMap(windows.window(of:))?.isVisible == true }
        guard let incognito = hidden().flatMap(windows.window(of:)) else { return record("side panel: an incognito window opens", false) }

        func check(_ place: String, expects wanted: String) async {
            for (allowed, button) in [(true, false), (true, true), (false, false)] {
                extensions.setAllowsIncognito(ext, allowed)
                let inFront = await bringForward(incognito), got = await open(button: button)
                await close()
                record(
                    "side panel: incognito in front, \(place), \(allowed ? "allowed" : "not allowed") there, by \(button ? "its button" : "its own call"): \(wanted)",
                    inFront && got == wanted, "in front \(inFront), \(got)")
            }
        }
        await check("a browser window behind", expects: "main")
        for window in browsers() { window.miniaturize(nil) }
        await settle(.seconds(5)) { browsers().allSatisfy { $0.isMiniaturized } }
        record("side panel: the browser windows are minimised", !browsers().isEmpty && browsers().allSatisfy { $0.isMiniaturized })
        await check("the browser window minimised", expects: "no panel")

        browser.deminiaturize(nil)
        await settle(.seconds(5)) { !browser.isMiniaturized }
        let back = await bringForward(browser), left = await open()
        for window in browsers() { window.close() }
        await settle { windows.mainManagers.isEmpty }
        let listed = await bridge.handle(["artemisCompat": "contexts.list"], for: context)?["sidePanel"]
        record(
            "side panel: it closes with its window", back && left == "main" && windows.mainManagers.isEmpty && panel() == nil && listed == nil,
            "in front \(back), \(left), still kept \(listed != nil)")
        let returned = await bringForward(incognito), again = await open()
        await close()
        record(
            "side panel: one left from a closed window doesn't come back over an incognito one", returned && again == "no panel",
            "in front \(returned), \(again)")
        await check("no browser window open", expects: "no panel")
        await sentence(of: ext, in: incognito, context: context)
        await close()

        let popup = ScoutWindow.openPopup(
            configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()), features: WKWindowFeatures())?.window
        let popupInFront = if let popup { await bringForward(popup) } else { false }
        let overPopup = await open()
        await close()
        record(
            "side panel: over an incognito page's popup with no browser window open: no panel", popupInFront && overPopup == "no panel",
            "in front \(popupInFront), \(overPopup)")
        popup?.close()

        incognito.close()
        let scout = ScoutWindow.open(URL(string: "about:blank")!)
        defer { scout.close() }
        await settle(.seconds(5)) { windows.manager(for: scout) != nil && windows.allManagers.count == 1 }
        let scoutInFront = await bringForward(scout), overScout = await open()
        await close()
        record(
            "side panel: over a Scout window with no browser window open it opens there", scoutInFront && overScout == "scout",
            "in front \(scoutInFront), \(overScout)")
    }

    /// a press that can open no panel shows why in a tab of its own, once
    private static func sentence(of ext: InstalledExtension, in window: NSWindow, context: WKWebExtensionContext) async {
        ExtensionManager.shared.setAllowsIncognito(ext, true)
        guard let manager = BrowserWindows.shared.manager(for: window) else { return record("side panel: the incognito window is ours", false) }
        let page = URL(string: "panel.html", relativeTo: context.baseURL)?.absoluteURL
        let own = manager.newTab(url: URL(string: "about:blank")!), before = manager.currentSpace.tabs.count
        let added = { manager.currentSpace.tabs.count - before }

        ExtensionAPIBridge.shared.gestured(context)
        _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "sidePanel.open"], for: context)
        try? await Task.sleep(for: .milliseconds(500))
        record("side panel: refused to the add-on's own call, it opens no tab", added() == 0 && manager.selectedTab === own, "\(added()) more")

        manager.currentSpace.requiresUnlock = true
        let locked = SpaceLock.shared.isLocked(manager.currentSpace)
        ExtensionManager.shared.performAction(for: ext)
        try? await Task.sleep(for: .milliseconds(500))
        record("side panel: its button opens no tab in a locked window", locked && added() == 0, "locked \(locked), \(added()) more")
        manager.currentSpace.requiresUnlock = false

        ExtensionManager.shared.performAction(for: ext)
        await settle { manager.selectedTab?.loadError != nil }
        let shown = manager.selectedTab
        record(
            "side panel: its button says why none opened, in a tab beside the page in front",
            added() == 1 && shown !== own && manager.currentSpace.tabs.contains { $0 === own } && own.loadError == nil
                && shown?.loadError == BrowserTab.incognitoExtensionError && shown?.lastAttemptedURL == page,
            "\(added()) more, \(shown?.loadError ?? "no error")")
        ExtensionManager.shared.performAction(for: ext)
        try? await Task.sleep(for: .milliseconds(500))
        record("side panel: pressed again on that tab, it opens no other", added() == 1, "\(added()) more")
    }
}
#endif
