// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// `userScripts.execute` runs its sources in order in the document it was asked for, and in no other
    static func testUserScriptExecute() async {
        let manager = ExtensionManager.shared
        await settle(.seconds(10)) { manager.hasRehydrated }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-userexecute-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Execute Probe", "version": "1.0",
                 "permissions": ["userScripts", "scripting", "nativeMessaging"], "host_permissions": ["http://127.0.0.1/*"],
                 "background": {"service_worker": "background.js"},
                 "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["own.js"], "run_at": "document_end"}]}
                """,
            "own.js": """
                document.addEventListener("artemis-execute", (event) => chrome.runtime.sendMessage(JSON.parse(event.detail)));
                document.documentElement.dataset.own = "1";
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const report = (kind, text) => api.runtime.sendNativeMessage("app.artemis.compat",
                  { artemisCompat: "probe.report", executeProbe: kind, text });
                api.runtime.onMessage.addListener((message, sender) => {
                  api.userScripts.execute({ target: { tabId: sender.tab.id }, js: message.code.map((code) => ({ code })) })
                    .then((frames) => report(message.name, "result " + JSON.stringify(frames[0].result)),
                      (error) => report(message.name, "error " + error.message));
                });
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // a page it leaves for arrives while the slow sources are still running
        let server = LiveLoopback { path, _ in
            if path.contains("away") { Thread.sleep(forTimeInterval: 0.3) }
            let page = "<!doctype html><title>\(path)</title><body>page</body>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
        }
        guard let tabs = manager.tabManager, let server, let ext = try? await manager.installFromDisk(folder) else {
            return record("userScripts.execute: a window, a server and the probe extension", false)
        }
        defer { server.close() }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let site = "http://127.0.0.1:\(server.port)", stranger = "http://localhost:\(server.port)"
        let tab = tabs.newTab(url: URL(string: site + "/start"), select: true)
        defer {
            tabs.close(tab)
            manager.remove(ext)
        }
        let read = { (name: String) async -> String in
            (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''") as? String) ?? ""
        }
        let answer = { (name: String) in
            ExtensionProxyBridge.shared.probeReports.first { $0["executeProbe"] as? String == name }?["text"] as? String
        }
        /// asks the extension, from a fresh page at `/start`, to execute `code` in it
        let ask = { (name: String, code: [String]) async in
            tab.load(URL(string: "\(site)/start?\(name)")!)
            await settle(.seconds(25)) {
                let ready = await read("own") == "1"
                return ready && tab.url?.query() == name && !tab.isLoading
            }
            _ = try? await tab.webView.callAsyncJavaScript(
                "document.dispatchEvent(new CustomEvent('artemis-execute', { detail: JSON.stringify({ name, code }) }))",
                arguments: ["name": name, "code": code], contentWorld: .page)
        }
        let slow = Array(repeating: """
            { const root = document.documentElement, until = performance.now() + 30;
              while (performance.now() < until) {}
              root.dataset.ran = +(root.dataset.ran || 0) + 1; }
            """, count: 40)
        let refused = "error Couldn't run the script in that tab."

        await ask("stays", [
            "// ==UserScript== https://a.test// one\n/* two */ 'use strict';\n"
                + "document.documentElement.dataset.strict = (function () { return this === undefined; })();",
            "throw new Error('its own');",
            "var kept = 'kept'; document.documentElement.dataset.sloppy = (function () { return this === undefined; })();",
            "kept + ' ' + location.pathname",
        ])
        await settle(.seconds(45)) { answer("stays") != nil }
        let modes = [await read("strict"), await read("sloppy")]
        record("userScripts.execute: every source runs in order, one that throws stops none, and strict code stays strict",
            answer("stays") == #"result "kept /start""# && modes == ["true", "false"],
            "\(answer("stays") ?? "no answer"), strict and sloppy \(modes)")

        await ask("leaves", ["location.href = '/away?last'; 'left'"])
        await settle(.seconds(45)) { answer("leaves") != nil && tab.url?.path() == "/away" }
        record("userScripts.execute: a script that ends by leaving its page still gives its result",
            answer("leaves") == #"result "left""#, answer("leaves") ?? "no answer")

        for (name, next, claim) in [
            ("stranger", stranger, "a site the extension can't reach"), ("same", site, "another page of the same site"),
        ] {
            await ask(name, ["location.href = '\(next)/away?\(name)'"] + slow)
            await settle(.seconds(45)) { answer(name) != nil && tab.url?.path() == "/away" && !tab.isLoading }
            // every source left over has had its time
            try? await Task.sleep(for: .seconds(2))
            let ran = await read("ran")
            record("userScripts.execute: once the tab goes to \(claim), no source left runs there and the extension gets an error",
                tab.url?.absoluteString == "\(next)/away?\(name)" && ran.isEmpty && answer(name) == refused,
                "at \(tab.url?.absoluteString ?? "nil"), ran there \(ran.isEmpty ? "0" : ran), \(answer(name) ?? "no answer")")
        }

        await ask("revoked", slow)
        await settle(.seconds(45)) { (Int(await read("ran")) ?? 0) >= 3 }
        ext.contexts[Profile.defaultID]?.setPermissionStatus(.deniedExplicitly, for: URL(string: site + "/start?revoked")!)
        await settle(.seconds(45)) { answer("revoked") != nil }
        let ran = Int(await read("ran")) ?? 0
        record("userScripts.execute: site access taken away part way stops the sources left, with an error",
            (3..<slow.count).contains(ran) && answer("revoked") == refused,
            "\(ran) of \(slow.count) ran, \(answer("revoked") ?? "no answer")")
    }
}
#endif
