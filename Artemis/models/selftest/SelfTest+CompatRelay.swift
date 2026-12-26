// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a content world relays its own rejections to the app through the background, and no error event: those it hears
    /// are the page's, or its own muted
    static func testCompatRelay() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("compatrelay: a main window", false) }
        // a script from another port is cross-origin: the page hears its error muted
        guard let other = serveFiles(["/cross.js": Data(#"setTimeout(() => { throw new Error("relaytest page cross error"); }, 900);"#.utf8)])
        else { return record("compatrelay: a loopback page is served", false) }
        defer { close(other.socket) }
        let page = """
            <html><body>relay<script src="http://127.0.0.1:\(other.port)/cross.js"></script><script>
            setTimeout(() => { throw new Error("relaytest page error"); }, 600);
            setTimeout(() => { Promise.reject(new Error("relaytest page rejection")); }, 700);
            setTimeout(() => { throw "relaytest page string"; }, 800);
            </script></body></html>
            """
        guard let server = serveFiles(["/page.html": Data(page.utf8)]) else { return record("compatrelay: a loopback page is served", false) }
        defer { close(server.socket) }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("selftest-compatrelay-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Relay Probe", "version": "1.0",
            "background": ["scripts": ["background.js"]], "host_permissions": ["<all_urls>"],
            "content_scripts": [["matches": ["http://127.0.0.1/*"], "js": ["content.js"], "run_at": "document_start"]],
        ] as [String: Any]).write(to: root.appendingPathComponent("manifest.json"))
        try? "chrome.runtime.onMessage.addListener(() => {});".write(
            to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try? #"""
            setTimeout(() => { throw new Error("relaytest own error"); }, 300);
            setTimeout(() => { Promise.reject(new Error("relaytest own rejection")); }, 400);
            setTimeout(() => { throw "relaytest own string"; }, 500);
            const seen = (what) => document.documentElement?.setAttribute("data-relay",
              (document.documentElement.getAttribute("data-relay") || "") + " " + what);
            addEventListener("error", (e) => seen(`error[${e.message}|${e.filename}|${e.error === null ? "null" : typeof e.error}]`));
            addEventListener("unhandledrejection", () => seen("rejection"));
            setTimeout(() => seen("ran"), 100);
            """#.write(to: root.appendingPathComponent("content.js"), atomically: true, encoding: .utf8)
        guard let probe = try? await manager.installFromDisk(root) else { return record("compatrelay: the probe installs", false) }
        defer { manager.remove(probe) }
        manager.setEnabled(probe, true, in: Profile.defaultID)
        await settle(.seconds(20)) { probe.context(in: Profile.defaultID).isLoaded }
        try? await Task.sleep(for: .milliseconds(600))

        let lines = { ExtensionProxyBridge.shared.consoleLog.filter { $0.contains(probe.id) } }
        let url = URL(string: "http://127.0.0.1:\(server.port)/page.html")!
        let tab = tabs.newTab(url: url, select: false)
        defer { tabs.close(tab) }
        let attribute = { (try? await tab.webView.evaluateJavaScript("document.documentElement.getAttribute('data-relay')")) as? String ?? "" }
        // the content script registers a beat after the context loads: a load before it runs none
        for attempt in 0..<3 {
            if attempt > 0 { tab.webView.load(URLRequest(url: url)) }
            for _ in 0..<30 { try? await Task.sleep(for: .milliseconds(100)) }
            if await attribute().contains("ran") { break }
        }
        await settle(.seconds(3)) { lines().contains { $0.contains("own rejection") } }
        try? await Task.sleep(for: .seconds(1))
        let heard = lines(), ran = await attribute()
        record("compatrelay: the probe's content script runs and hears the errors",
            ran.contains("ran") && ran.contains("rejection"), "heard \(ran)")
        record("compatrelay: a content script's own rejection reaches the app", heard.contains { $0.contains("own rejection") },
            heard.isEmpty ? "nothing relayed" : heard.joined(separator: " | "))
        let leaked = heard.filter { $0.contains("relaytest page") || $0.hasPrefix("[uncaught]") }
        record("compatrelay: a content world relays none of the error events it hears and none of the page's rejections",
            heard.contains { $0.contains("own rejection") } && leaked.isEmpty, leaked.isEmpty ? "none relayed" : leaked.joined(separator: " | "))
    }
}
#endif
