// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// a user-script manager's scripts run in a world of their own: no extension API but the
    /// messaging the manager configured, none of its storage, and its own content scripts untouched
    static func testUserScriptWorld() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("user scripts: a browser window", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-userscripts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis User Script Probe", "version": "1.0",
                 "permissions": ["userScripts", "scripting", "storage", "tabs", "webNavigation"],
                 "host_permissions": ["https://example.com/*"],
                 "background": {"service_worker": "background.js"},
                 "content_scripts": [{"matches": ["https://example.com/*"], "js": ["own.js"], "run_at": "document_end"}]}
                """,
            "own.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const root = document.documentElement;
                root.dataset.own = "1";
                api.runtime.onMessage.addListener((message, sender, respond) => {
                  if (message && message.toContent) respond({ from: "content", got: message.toContent });
                });
                document.addEventListener("artemis-probe", () => {
                  api.runtime.sendMessage({ do: root.dataset.ask }).then((done) => { root.dataset.step = String(done); });
                });
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const heard = [];
                const probe = `/* artemis-world-probe */ (async () => {
                  const out = {}, real = globalThis.chrome || {};
                  real.runtime.onMessage.addListener((message, sender, respond) => {
                    if (!message || !message.toUser) return;
                    document.documentElement.dataset.told = JSON.stringify(
                      [message.toUser, sender.id === real.runtime.id, Object.keys(sender).join(",")]);
                    respond({ from: "user", got: message.toUser });
                  });
                  out.apis = Object.keys(real).sort().join(",");
                  out.runtime = Object.keys(real.runtime || {}).sort().join(",");
                  out.browser = globalThis.browser === globalThis.chrome;
                  try { out.storage = JSON.stringify(await real.storage.local.get(null)); } catch (e) { out.storage = "none"; }
                  try { out.reply = JSON.stringify(await real.runtime.sendMessage({ text: "hello" })); } catch (e) { out.reply = "error"; }
                  try {
                    out.port = await new Promise((resolve) => {
                      const port = real.runtime.connect({ name: "probe" });
                      port.onMessage.addListener((message) => resolve(JSON.stringify(message)));
                      port.postMessage("ping");
                      setTimeout(() => resolve("timeout"), 4000);
                    });
                  } catch (e) { out.port = "error"; }
                  try { out.heard = String(await real.runtime.sendMessage({ ask: "heard" })); } catch (e) { out.heard = "error"; }
                  document.documentElement.dataset.user = JSON.stringify(out);
                })();`;
                api.runtime.onMessage.addListener((message, sender, reply) => {
                  if (!message || !message.do) { heard.push("plain"); return; }
                  const told = message.do === "tell-user" ? { toUser: "ping" } : { toContent: "ping" };
                  const done = message.do === "update"
                    ? api.userScripts.update([{ id: "probe", matches: ["<all_urls>"],
                        js: [{ code: "document.documentElement.dataset.updated = '1';" }] }]).then(() => message.do)
                    : message.do === "unregister" ? api.userScripts.unregister().then(() => message.do)
                      : message.do === "main-update" ? api.userScripts.update([{ id: "main",
                          js: [{ code: "document.documentElement.dataset.main = 'v2';" }] }]).then(() => message.do)
                      : message.do === "tell-document" ? api.webNavigation.getFrame({ tabId: sender.tab.id, frameId: 0 })
                        .then((frame) => api.tabs.sendMessage(sender.tab.id, told, { documentId: frame.documentId, frameId: 0 }))
                        .then((answer) => message.do + " " + JSON.stringify(answer))
                      : api.tabs.sendMessage(sender.tab.id, told).then((answer) => message.do + " " + JSON.stringify(answer));
                  done.then(reply, (error) => reply("failed " + error));
                  return true;
                });
                api.runtime.onUserScriptMessage.addListener((message, sender, reply) => {
                  if (message.ask) return reply(heard.join(","));
                  heard.push("user " + message.text + " " + (sender.tab ? "tab" : "no tab") + " " + sender.url);
                  reply({ echo: message.text });
                });
                api.runtime.onUserScriptConnect.addListener((port) => {
                  port.onMessage.addListener((message) => port.postMessage(
                    { echo: message, name: port.name, tab: !!(port.sender && port.sender.tab) }));
                });
                (async () => {
                  await api.storage.local.set({ secret: "manager-only" });
                  await api.userScripts.configureWorld({ messaging: true });
                  await api.userScripts.unregister();
                  await api.userScripts.register([{ id: "probe", matches: ["https://example.com/*"],
                    runAt: "document_end", js: [{ code: probe }] },
                    { id: "main", world: "MAIN", matches: ["https://example.com/*"],
                      js: [{ code: "document.documentElement.dataset.main = 'v1';" }] }]);
                })();
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("user scripts: the probe extension installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let registry = ExtensionInstaller.resourceURL(forStoredID: ext.id)?
            .appendingPathComponent("__artemis/user/registry.json")
        for _ in 0..<100
        where registry.flatMap({ try? String(contentsOf: $0, encoding: .utf8) })?.contains("\"probe\"") != true {
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(500))

        let site = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
        let read = { (name: String) async -> String in
            (try? await site.webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''") as? String) ?? ""
        }
        /// loads `host` and waits for its page, then for `name` to be set on it when one is given
        let open = { (host: String, name: String?) async in
            site.load(URL(string: "https://\(host)/")!)
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                let state = try? await site.webView.evaluateJavaScript("location.host + ' ' + document.readyState") as? String
                if state == "\(host) complete" { break }
            }
            for _ in 0..<100 {
                guard let name, await read(name).isEmpty else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        let ask = { (step: String) async in
            _ = try? await site.webView.evaluateJavaScript(
                "document.documentElement.dataset.ask = '\(step)'; document.dispatchEvent(new Event('artemis-probe')); 0")
            // a loaded lab can hold the service worker's onMessage back 20 s and more
            for _ in 0..<450 {
                guard await !read("step").hasPrefix(step) else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        await open("example.com", "user")
        let seen = (try? JSONSerialization.jsonObject(with: Data(await read("user").utf8))) as? [String: Any] ?? [:]
        let text = { (key: String) in seen[key] as? String ?? "nil" }
        record(
            "user scripts: a registered script's `chrome` is only the runtime messaging the manager configured",
            text("apis") == "runtime" && text("runtime") == "connect,id,onConnect,onMessage,sendMessage" && seen["browser"] as? Bool == true,
            "apis \(text("apis")), runtime \(text("runtime"))")
        record("user scripts: a registered script cannot read the manager's storage.local",
            text("storage") == "none", text("storage"))
        record(
            "user scripts: a script's messages and ports reach only onUserScriptMessage and onUserScriptConnect, with the sender's tab",
            text("heard") == "user hello tab https://example.com/" && text("reply") == #"{"echo":"hello"}"#
                && text("port") == #"{"echo":"ping","name":"probe","tab":true}"#,
            "heard \(text("heard")), reply \(text("reply")), port \(text("port"))")

        await ask("tell-user")
        let told = [await read("step"), await read("told")]
        record("user scripts: a registered script hears the manager's tabs.sendMessage on runtime.onMessage, and its answer comes back",
            told == [#"tell-user {"from":"user","got":"ping"}"#, #"["ping",true,"id"]"#], "\(told)")
        await ask("tell-content")
        let content = await read("step")
        record("user scripts: the extension's own content scripts hear and answer tabs.sendMessage as before",
            content == #"tell-content {"from":"content","got":"ping"}"#, content)
        await ask("tell-document")
        let document = await read("step")
        record("user scripts: tabs.sendMessage naming a documentId and its frameId reaches the content script, as in Chrome",
            document == #"tell-document {"from":"content","got":"ping"}"#, document)
        let first = await read("main")
        await ask("main-update")
        await open("example.com", nil)
        let second = await read("main")
        record("user scripts: an updated MAIN-world script runs its new code on the next load",
            [first, second] == ["v1", "v2"], "\([first, second])")

        let marked = { (controller: WKUserContentController) in
            controller.userScripts.contains { $0.source.contains("artemis-world-probe") }
        }
        let own = SharedWebContent.userContentController(for: Profile.defaultID)
        let incognito = SharedWebContent.userContentController(for: Profile.defaultID, isPrivate: true)
        let before = [marked(own), marked(incognito), marked(SharedWebContent.userContentController(for: UUID()))]
        manager.setAllowsIncognito(ext, true)
        let allowed = marked(incognito)

        await ask("update")
        await open("example.org", nil)
        let elsewhere = await read("updated")
        await open("example.com", "updated")
        let updated = [await read("updated"), await read("user"), await read("own")]
        await ask("unregister")
        await open("example.org", nil)
        await open("example.com", "own")
        let unregistered = [await read("updated"), await read("own")]
        record("user scripts: update and unregister leave the extension's own content scripts in place",
            updated == ["1", "", "1"] && unregistered == ["", "1"], "updated \(updated), unregistered \(unregistered)")
        record("user scripts: a script runs only where its extension has host access", elsewhere.isEmpty)

        tabs.close(site)
        manager.remove(ext)
        record(
            "user scripts: the world is in its own profile's pages, in incognito's once allowed, and gone with the extension",
            before == [true, false, false] && allowed && !marked(own) && !marked(incognito),
            "before \(before), allowed \(allowed), after \([marked(own), marked(incognito)])")
    }
}
#endif
