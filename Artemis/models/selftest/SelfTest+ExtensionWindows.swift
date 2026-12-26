// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// `windows.create`: its pages open as tabs of this window, grouped as one extension window
    static func testExtensionWindows() async {
        let name = "extension windows: create opens one unselected tab getAll sees, its close fires onRemoved, file and incognito are refused"
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record(name, false, "no browser window") }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-windows-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Windows Probe", "version": "1.0", "permissions": ["tabs"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? "<!doctype html><title>probe</title>"
            .write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await manager.installFromDisk(root) else { return record(name, false, "install failed") }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let context = ext.contexts[Profile.defaultID] else { return record(name, false, "no context") }
        let probe = tabs.newTab(url: context.baseURL.appendingPathComponent("page.html"), configuration: context.pageConfiguration)
        defer { tabs.close(probe) }
        for _ in 0..<80 where probe.webView.title != "probe" { try? await Task.sleep(for: .milliseconds(100)) }
        let script = """
            const removed = [];
            chrome.windows.onRemoved.addListener((id) => removed.push(id));
            const refused = (options) => chrome.windows.create(options).then(() => "opened", () => "refused");
            const made = await chrome.windows.create({ url: "page.html", focused: false });
            const pages = await chrome.tabs.query({ windowId: made.id });
            const seen = (await chrome.windows.getAll()).some((each) => each.id === made.id);
            const file = await refused({ url: "file:///etc/hosts" });
            const incognito = await refused({ url: "page.html", incognito: true });
            await chrome.tabs.remove(pages.map((page) => page.id));
            for (let i = 0; i < 50 && !removed.length; i++) await new Promise((done) => setTimeout(done, 100));
            return [pages.length, seen, removed[0] === made.id, file, incognito].join(" ");
            """
        let told: String
        do {
            told = try await probe.webView.callAsyncJavaScript(script, contentWorld: .page) as? String ?? "nil"
        } catch { told = "threw \(error.localizedDescription)" }
        record(
            name, told == "1 true true refused refused" && tabs.selectedTab === probe,
            "\(told), probe selected \(tabs.selectedTab === probe)")
        let moving = """
            const tab = await chrome.tabs.create({ url: "page.html", active: false });
            const before = (await chrome.tabs.query({ windowId: tab.windowId })).length;
            const made = await chrome.windows.create({ tabId: tab.id, focused: false });
            const after = (await chrome.tabs.query({ windowId: tab.windowId })).length;
            const pages = await chrome.tabs.query({ windowId: made.id });
            const shown = await chrome.tabs.create({ url: "page.html", active: false });
            await chrome.windows.create({ tabId: shown.id, focused: true });
            const active = (await chrome.tabs.get(shown.id)).active;
            await chrome.tabs.remove([...new Set([tab.id, shown.id, ...pages.map((page) => page.id)])]);
            return pages.map((page) => page.id === tab.id).join() + " " + (after - before) + " " + active;
            """
        let moved: String
        do {
            moved = try await probe.webView.callAsyncJavaScript(moving, contentWorld: .page) as? String ?? "nil"
        } catch { moved = "threw \(error.localizedDescription)" }
        tabs.selectedTabID = probe.id
        record("extension windows: create with a tab's id takes that tab, shows it when focused, and opens no blank one",
            moved == "true 0 true", moved)

        tabs.peek(URL(string: "about:blank")!)
        let peek = tabs.peekTab
        try? await peek?.close(for: context)
        record("extension windows: tabs.remove closes a Peek", peek != nil && tabs.peekTab == nil)

        let window = ScoutWindow.open(URL(string: "https://scout-remove.selftest.example/")!)
        await settle { BrowserWindows.shared.manager(for: window)?.selectedTab?.lastAttemptedURL != nil }
        let page = BrowserWindows.shared.manager(for: window)?.selectedTab
        let archived = tabs.archive.entries.count
        try? await page?.close(for: context)
        await settle { !window.isVisible }
        let isGone = !window.isVisible && BrowserWindows.shared.manager(for: window) == nil
        record(
            "extension windows: tabs.remove on a Scout's page closes its window, and files nothing",
            page != nil && isGone && tabs.archive.entries.count == archived,
            "page \(page != nil), window gone \(isGone), filed \(tabs.archive.entries.count - archived)")
        if !isGone { window.close() }
    }
}
#endif
