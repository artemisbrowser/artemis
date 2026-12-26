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
                 "content_scripts": [{"matches": ["https://example.com/*"], "js": ["own.js"], "run_at": "document_end"},
                   {"matches": ["https://example.com/*"], "js": ["main.js"], "world": "MAIN", "run_at": "document_end"}]}
                """,
            "main.js": """
                document.documentElement.dataset.pageBrowser = typeof browser === "object"
                  ? Object.getOwnPropertyNames(browser).join() || "empty" : typeof browser;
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
                  for (const name of ["once-a", "once-b"]) {
                    const port = real.runtime.connect({ name });
                    port.postMessage("sent");
                    port.disconnect();
                  }
                  try { out.ends = String(await real.runtime.sendMessage({ ask: "ends" })); } catch (e) { out.ends = "error"; }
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
                const ends = [];
                api.runtime.onUserScriptMessage.addListener((message, sender, reply) => {
                  if (message.ask) return reply((message.ask === "ends" ? ends : heard).join(","));
                  heard.push("user " + message.text + " " + (sender.tab ? "tab" : "no tab") + " " + sender.url);
                  reply({ echo: message.text });
                });
                api.runtime.onUserScriptConnect.addListener((port) => {
                  if (port.name.startsWith("once")) {
                    ends.push(port.name + " open");
                    port.onMessage.addListener((message) => ends.push(port.name + " " + message));
                    port.onDisconnect.addListener(() => ends.push(port.name + " end"));
                    return;
                  }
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
            .appendingPathComponent("__artemis/userscripts/registry.json")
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
        let pageBrowser = await read("pageBrowser")
        record("compat: an extension's main-world content script leaves the page's `browser` as the page has it",
            pageBrowser == "empty", pageBrowser)
        record("user scripts: a registered script cannot read the manager's storage.local",
            text("storage") == "none", text("storage"))
        record(
            "user scripts: a script's messages and ports reach only onUserScriptMessage and onUserScriptConnect, with the sender's tab",
            text("heard") == "user hello tab https://example.com/" && text("reply") == #"{"echo":"hello"}"#
                && text("port") == #"{"echo":"ping","name":"probe","tab":true}"#,
            "heard \(text("heard")), reply \(text("reply")), port \(text("port"))")
        record("user scripts: two ports a script opens, posts on and ends back to back each reach the extension whole, in order",
            text("ends") == "once-a open,once-a sent,once-a end,once-b open,once-b sent,once-b end", text("ends"))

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
        await recordLockedUserScripts(tabs: tabs)
        await recordUserScriptPortEnds(tabs: tabs)
        await recordUserScriptPortCuts(tabs: tabs)
    }

    /// a user script's messaging with its extension, both ways, while its page's space is locked, then once it opens
    private static func recordLockedUserScripts(tabs: TabManager) async {
        let manager = ExtensionManager.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lockedscripts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Locked User Script Probe", "version": "1.0",
                 "permissions": ["userScripts", "nativeMessaging"], "host_permissions": ["https://example.com/*"],
                 "background": {"service_worker": "background.js"}}
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const ports = [];
                const report = (kind, text) => api.runtime.sendNativeMessage("app.artemis.compat",
                  { artemisCompat: "probe.report", lockProbe: kind, text: String(text) });
                api.runtime.onUserScriptMessage.addListener((message, sender, reply) => {
                  report("message", message.text);
                  if (message.text === "slow") { setTimeout(() => reply("got slow"), 1500); return true; }
                  if (message.text === "poke") for (const port of ports) try { port.postMessage("poked"); } catch (e) {}
                  if (message.text === "shut") for (const port of ports) if (port.name === "shut") port.disconnect();
                  reply("got " + message.text);
                });
                api.runtime.onUserScriptConnect.addListener((port) => {
                  report("connect", port.name);
                  ports.push(port);
                  port.onMessage.addListener((message) => report("post", message));
                  port.onDisconnect.addListener(() => report("left", port.name));
                });
                (async () => {
                  await api.userScripts.configureWorld({ messaging: true });
                  await api.userScripts.unregister();
                  await api.userScripts.register([{ id: "lock", matches: ["https://example.com/*"], runAt: "document_end",
                    js: [{ code: `(() => {
                      const real = globalThis.chrome, root = document.documentElement, late = location.hash === "#late";
                      const start = () => {
                        real.runtime.onMessage.addListener((message, sender, respond) => {
                          if (message !== "slow") return respond(root.dataset.lockSay || "quiet");
                          root.dataset.lockAsked = "1";
                          setTimeout(() => respond("late"), 1500);
                          return true;
                        });
                        const port = real.runtime.connect({ name: late ? "late" : "lock" });
                        port.onMessage.addListener((message) => { root.dataset.lockHeard = String(message); });
                        port.onDisconnect.addListener(() => { root.dataset.lockGone = String(+(root.dataset.lockGone || 0) + 1); });
                        if (!late) {
                          real.runtime.connect({ name: "shut" }).onDisconnect.addListener(() => { root.dataset.lockShut = "1"; });
                          const leaving = real.runtime.connect({ name: "leave" });
                          document.addEventListener("artemis-lock-leave", () => leaving.disconnect(), { once: true });
                        }
                        document.addEventListener("artemis-lock-probe", () => {
                          const said = root.dataset.lockSay;
                          real.runtime.sendMessage({ text: said })
                            .then((reply) => { root.dataset.lockReply = String(reply); root.dataset["said" + said] = String(reply); });
                          port.postMessage(said);
                        });
                      };
                      if (late) document.addEventListener("artemis-lock-late", start, { once: true }); else start();
                      root.dataset.lockReady = "1";
                    })();` }] }]);
                  report("ready", "1");
                })();
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("locked space: the user-script lock probe installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let reports = { (kind: String) in
            ExtensionProxyBridge.shared.probeReports.filter { $0["lockProbe"] as? String == kind }.compactMap { $0["text"] as? String }
        }
        await settle(.seconds(25)) { !reports("ready").isEmpty }
        try? await Task.sleep(for: .milliseconds(500))

        let vault = Space(name: "SelfTest Locked Scripts", icon: "lock.fill", profileID: Profile.defaultID)
        tabs.spaces.append(vault)
        SpaceLock.shared.requireUnlock(for: vault)
        let secret = tabs.newTab(url: URL(string: "https://example.com/"), select: false, in: vault)
        let late = tabs.newTab(url: URL(string: "https://example.com/#late"), select: false, in: vault)
        let open = tabs.newTab(url: URL(string: "https://example.com/"), select: false)
        let read = { (tab: BrowserTab, name: String) async -> String in
            (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''") as? String) ?? ""
        }
        let say = { (tab: BrowserTab, text: String) async in
            _ = try? await tab.webView.evaluateJavaScript(
                "document.documentElement.dataset.lockSay = '\(text)'; document.dispatchEvent(new Event('artemis-lock-probe')); 0")
        }
        await settle(.seconds(25)) {
            let ready = [await read(secret, "lockReady"), await read(open, "lockReady"), await read(late, "lockReady")]
            return ready == ["1", "1", "1"]
        }
        try? await Task.sleep(for: .milliseconds(500))
        let keyOf = { (tab: BrowserTab) async in
            (try? await tab.webView.evaluateJavaScript(UserScriptWorld.frameKey, contentWorld: .defaultClient)) as? String
        }
        let key = await keyOf(secret), lateKey = await keyOf(late)
        let tellIn = { (key: String?, message: String) async -> String in
            guard let key, let context = ext.contexts[Profile.defaultID] else { return "no key" }
            let told = await UserScriptWorld.handle(
                "userScripts.tabMessage", ["keys": [key], "message": message], for: context, in: Profile.defaultID)
            return "\(told["heard"] as? Bool ?? false) \(told["reply"] as? String ?? "nil")"
        }
        let tell = { await tellIn(key, #""ping""#) }

        await say(secret, "open")
        await settle(.seconds(25)) { reports("message").contains("open") && reports("post").contains("open") }
        let opened = (reports("message") + reports("post")).filter { $0 == "open" }.count == 2
        let openTold = await tell()
        // asked while open, answered once locked
        await say(secret, "slow")
        await settle(.seconds(25)) { reports("message").contains("slow") }
        let slowTold = Task { await tellIn(key, #""slow""#) }
        await settle(.seconds(5)) { await read(secret, "lockAsked") == "1" }

        SpaceLock.shared.relock()
        let lockedAway = secret.isLockedAway && !open.isLockedAway
        await say(secret, "locked")
        let lockedTold = await tell()
        await say(open, "poke")
        await settle(.seconds(25)) {
            let heard = await read(open, "lockHeard")
            return reports("message").contains("poke") && heard == "poked"
        }
        try? await Task.sleep(for: .seconds(1))
        let leaked = (reports("message") + reports("post")).filter { $0 == "locked" }
        let lockedHeard = await read(secret, "lockHeard"), lockedReply = await read(secret, "lockReply")
        let openHeard = await read(open, "lockHeard")
        let slowAnswer = await slowTold.value
        await settle(.seconds(5)) { await !read(secret, "saidslow").isEmpty }
        let slowReply = await read(secret, "saidslow")
        // starts listening and connects while locked
        _ = try? await late.webView.evaluateJavaScript("document.dispatchEvent(new Event('artemis-lock-late')); 0")
        try? await Task.sleep(for: .seconds(1))
        let lateLocked = [await tellIn(lateKey, #""ping""#), reports("connect").contains("late") ? "connected" : "held"]
        // each side ends a port while locked
        await say(open, "shut")
        await settle(.seconds(25)) {
            let shut = await read(open, "lockShut")
            return reports("message").contains("shut") && shut == "1"
        }
        _ = try? await secret.webView.evaluateJavaScript("document.dispatchEvent(new Event('artemis-lock-leave')); 0")
        try? await Task.sleep(for: .seconds(1))
        let endsLocked = [await read(secret, "lockShut"), "\(reports("left").filter { $0 == "leave" }.count)"]

        SpaceLock.shared.requireUnlock(for: vault)
        await say(secret, "back")
        await settle(.seconds(25)) { reports("message").contains("back") && reports("post").contains("back") }
        let backBoth = (reports("message") + reports("post")).filter { $0 == "back" }.count == 2
        let backTold = await tell()
        await say(open, "poke")
        await settle(.seconds(25)) { [await read(secret, "lockHeard"), await read(late, "lockHeard")] == ["poked", "poked"] }
        let backHeard = await read(secret, "lockHeard")
        let lateOpen = [await tellIn(lateKey, #""ping""#), reports("connect").contains("late") ? "connected" : "held",
            await read(late, "lockHeard")]
        await settle(.seconds(10)) { await read(secret, "lockShut") == "1" && reports("left").contains("leave") }
        let endsOpen = [await read(secret, "lockShut"), "\(reports("left").filter { $0 == "leave" }.count)"]

        // locked again: one page put to sleep, then the extension turned off
        SpaceLock.shared.relock()
        late.hibernate()
        let slept = late.isHibernated
        try? await Task.sleep(for: .seconds(3))
        let sleptLeft = reports("left").filter { $0 == "late" }.count
        SpaceLock.shared.requireUnlock(for: vault)
        await settle(.seconds(10)) { reports("left").contains("late") }
        try? await Task.sleep(for: .seconds(1))
        let sleptOpen = reports("left").filter { $0 == "late" }.count
        SpaceLock.shared.relock()
        manager.setEnabled(ext, false, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(2))
        let goneLocked = await read(secret, "lockGone")
        SpaceLock.shared.requireUnlock(for: vault)
        await settle(.seconds(10)) { await read(secret, "lockGone") == "1" }
        try? await Task.sleep(for: .seconds(1))
        let goneOpen = await read(secret, "lockGone")

        tabs.close(secret)
        tabs.close(late)
        tabs.close(open)
        tabs.spaces.removeAll { $0 === vault }
        manager.remove(ext)
        record(
            "locked space: a user script in its page can't message or post to its extension, until it opens",
            lockedAway && opened && leaked.isEmpty && lockedReply != "got locked" && backBoth,
            "open \(opened), locked away \(lockedAway), leaked \(leaked), reply \(lockedReply), back \(backBoth)")
        record(
            "locked space: an extension's tabs.sendMessage and port messages don't reach a user script in its page, until it opens",
            openTold == #"true "open""# && lockedTold == "false nil" && lockedHeard.isEmpty && openHeard == "poked"
                && backTold == #"true "back""# && backHeard == "poked",
            "told \(openTold) → \(lockedTold) → \(backTold), port \(lockedHeard.isEmpty ? "-" : lockedHeard) → \(backHeard), open page \(openHeard)")
        record("locked space: an extension's tabs.sendMessage answered after its page locks gets no answer",
            slowAnswer == "true nil", slowAnswer)
        record("locked space: a user script's message answered after its page locks gets no answer",
            reports("message").contains("slow") && slowReply == "undefined", slowReply)
        record("locked space: a user script that starts listening while locked hears tabs.sendMessage once it opens",
            lateLocked.first == "false nil" && lateOpen.first == #"true "quiet""#, "\(lateLocked) → \(lateOpen)")
        record("locked space: a port its extension ends while the page is locked ends in the page only once it opens",
            endsLocked.first == "" && endsOpen.first == "1", "\(endsLocked) → \(endsOpen)")
        record("locked space: a port a user script ends while locked ends for its extension only once it opens",
            endsLocked.last == "0" && endsOpen.last == "1", "\(endsLocked) → \(endsOpen)")
        record("locked space: a page put to sleep while locked ends its ports for its extension only once it opens",
            slept && sleptLeft == 0 && sleptOpen == 1, "slept \(slept), left \(sleptLeft) → \(sleptOpen)")
        record("locked space: a port whose extension stops while its page is locked ends in the page once, when it opens",
            goneLocked == "" && goneOpen == "1", "\(goneLocked.isEmpty ? "-" : goneLocked) → \(goneOpen.isEmpty ? "-" : goneOpen)")
        record("locked space: a port a user script opens while locked reaches its extension once it opens",
            lateLocked.last == "held" && lateOpen.dropFirst().elementsEqual(["connected", "poked"]), "\(lateLocked) → \(lateOpen)")
    }

    /// a user script's ports end for its extension however its page goes
    private static func recordUserScriptPortEnds(tabs: TabManager) async {
        let manager = ExtensionManager.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-portends-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis User Script Port Ends Probe", "version": "1.0",
                 "permissions": ["userScripts", "nativeMessaging"], "host_permissions": ["https://example.com/*"],
                 "background": {"service_worker": "background.js"},
                 "content_scripts": [{"matches": ["https://example.com/*"], "js": ["own.js"], "run_at": "document_end"}]}
                """,
            "own.js": """
                document.addEventListener("artemis-ends-register", () => chrome.runtime.sendMessage("register"));
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const report = (kind, text) => api.runtime.sendNativeMessage("app.artemis.compat",
                  { artemisCompat: "probe.report", endsProbe: kind, text: String(text) });
                const code = `/* artemis-ends-probe */ (() => {
                  const real = globalThis.chrome, root = document.documentElement, tag = location.search.slice(1);
                  const port = real.runtime.connect({ name: tag });
                  port.onDisconnect.addListener(() => { root.dataset.endsGone = String(+(root.dataset.endsGone || 0) + 1); });
                  addEventListener("pageshow", (event) => { if (event.persisted) root.dataset.endsCached = "1"; });
                  document.addEventListener("artemis-ends", () => {
                    const say = root.dataset.endsSay;
                    if (say === "again") return real.runtime.connect({ name: tag + "-again" });
                    if (say === "unregister") return real.runtime.sendMessage({ text: say });
                    try { port.postMessage(say); } catch (e) { root.dataset.endsThrew = String(e); }
                  });
                })();`;
                const register = () => api.userScripts.register([{ id: "ends", matches: ["https://example.com/*"],
                  runAt: "document_end", js: [{ code }] }]);
                api.runtime.onUserScriptMessage.addListener((message) => {
                  if (message.text === "unregister") api.userScripts.unregister().then(() => report("unregistered", "1"));
                });
                api.runtime.onMessage.addListener((message) => {
                  if (message === "register") register().then(() => report("registered", "1"));
                });
                api.runtime.onUserScriptConnect.addListener((port) => {
                  report("connect", port.name);
                  port.onMessage.addListener((message) => report("post", port.name + " " + message));
                  port.onDisconnect.addListener(() => report("left", port.name));
                });
                (async () => {
                  await api.userScripts.configureWorld({ messaging: true });
                  await api.userScripts.unregister();
                  await register();
                  report("ready", "1");
                })();
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("user-script ports: the port ends probe installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        let reports = { (kind: String) in
            ExtensionProxyBridge.shared.probeReports.filter { $0["endsProbe"] as? String == kind }.compactMap { $0["text"] as? String }
        }
        let count = { (kind: String, text: String) in reports(kind).filter { $0 == text }.count }
        let read = { (tab: BrowserTab, name: String) async -> String in
            (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''") as? String) ?? ""
        }
        let say = { (tab: BrowserTab, text: String) async in
            _ = try? await tab.webView.evaluateJavaScript(
                "document.documentElement.dataset.endsSay = '\(text)'; document.dispatchEvent(new Event('artemis-ends')); 0")
        }
        let marked = {
            SharedWebContent.userContentController(for: Profile.defaultID).userScripts.contains { $0.source.contains("artemis-ends-probe") }
        }
        await settle(.seconds(25)) { !reports("ready").isEmpty && marked() }
        try? await Task.sleep(for: .milliseconds(500))

        // no script left registered, then one registered again
        let kept = tabs.newTab(url: URL(string: "https://example.com/?kept"), select: false)
        await settle(.seconds(25)) { reports("connect").contains("kept") }
        await say(kept, "unregister")
        await settle(.seconds(25)) { !reports("unregistered").isEmpty && !marked() }
        try? await Task.sleep(for: .milliseconds(500))
        await say(kept, "after")
        await settle(.seconds(10)) { reports("post").contains("kept after") }
        let threw = await read(kept, "endsThrew")
        kept.load(URL(string: "https://example.com/?gone")!)
        await settle(.seconds(10)) { reports("left").contains("kept") }
        try? await Task.sleep(for: .seconds(1))
        let keptEnds = [reports("post").contains("kept after") ? "posted" : "lost", "\(count("left", "kept"))"]
        _ = try? await kept.webView.evaluateJavaScript("document.dispatchEvent(new Event('artemis-ends-register')); 0")
        await settle(.seconds(25)) { !reports("registered").isEmpty && marked() }
        kept.load(URL(string: "https://example.com/?again")!)
        await settle(.seconds(25)) { reports("connect").contains("again") }
        let again = reports("connect").contains("again")
        tabs.close(kept)
        record(
            "user-script ports: with no script left registered, a running page's port still posts and ends for its extension",
            keptEnds == ["posted", "1"] && again,
            "\(keptEnds)\(threw.isEmpty ? "" : ", \(threw)"), registered again \(again ? "connects" : "silent")")

        // into the back-forward cache and back
        let cache = tabs.newTab(url: URL(string: "https://example.com/?cache"), select: true)
        await settle(.seconds(25)) { reports("connect").contains("cache") }
        cache.load(URL(string: "https://example.com/?away")!)
        await settle(.seconds(25)) { reports("connect").contains("away") && reports("left").contains("cache") }
        cache.goBack()
        await settle(.seconds(10)) { await read(cache, "endsCached") == "1" }
        try? await Task.sleep(for: .seconds(1))
        await say(cache, "again")
        await settle(.seconds(25)) { reports("connect").contains("cache-again") }
        let cached = [
            await read(cache, "endsCached"), await read(cache, "endsGone"),
            reports("connect").contains("cache-again") ? "connected" : "silent", "\(count("left", "cache"))",
        ]
        tabs.close(cache)
        record(
            "user-script ports: a page back from the back-forward cache finds its ports ended, once, and a new one reaches its extension",
            cached == ["1", "1", "connected", "1"], "cached, ended in page, new port, ends heard: \(cached)")

        // its web content process killed, then the page reloaded
        let crash = tabs.newTab(url: URL(string: "https://example.com/?crash"), select: false)
        await settle(.seconds(25)) { reports("connect").contains("crash") }
        try? await Task.sleep(for: .milliseconds(500))
        let pid = crash.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0
        let heldAlive = UserScriptWorld.holdsPorts(of: crash.webView)
        if pid > 0, pid != getpid() { kill(pid, SIGKILL) }
        await settle(.seconds(10)) { reports("left").contains("crash") }
        try? await Task.sleep(for: .seconds(1))
        let dead = ["\(count("left", "crash"))", UserScriptWorld.holdsPorts(of: crash.webView) ? "held" : "dropped"]
        crash.reload()
        await settle(.seconds(25)) { count("connect", "crash") == 2 }
        try? await Task.sleep(for: .seconds(1))
        let reloaded = ["\(count("connect", "crash"))", "\(count("left", "crash"))"]
        tabs.close(crash)
        record(
            "user-script ports: a page whose web content process dies ends its ports for its extension once, and none holds the page",
            pid > 0 && heldAlive && dead == ["1", "dropped"] && reloaded == ["2", "1"],
            "pid \(pid), held \(heldAlive), killed \(dead), reloaded connects/ends \(reloaded)")

        // a page script stops the old document's pagehide: the next main document's start ends its port
        let lost = tabs.newTab(url: URL(string: "https://example.com/?lost"), select: false)
        await settle(.seconds(25)) { reports("connect").contains("lost") }
        _ = try? await lost.webView.evaluateJavaScript("addEventListener('pagehide', (e) => e.stopImmediatePropagation(), true); 0")
        lost.load(URL(string: "https://example.com/?next")!)
        await settle(.seconds(25)) { reports("connect").contains("next") && reports("left").contains("lost") }
        try? await Task.sleep(for: .seconds(1))
        let lostEnds = [reports("connect").contains("next") ? "next open" : "next silent", "\(count("left", "lost"))"]
        tabs.close(lost)
        record(
            "user-script ports: a port whose page never sent its end ends for its extension once, when the next document starts",
            lostEnds == ["next open", "1"], "\(lostEnds)")

        manager.remove(ext)
    }

    /// a user script's ports and messages end both ways once its pages lose messaging: incognito access revoked,
    /// or messaging turned off
    private static func recordUserScriptPortCuts(tabs: TabManager) async {
        let manager = ExtensionManager.shared
        guard let parent = tabs.core.profile(Profile.defaultID) else { return record("user-script cuts: the default profile", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-portcuts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis User Script Cut Probe", "version": "1.0",
                 "permissions": ["userScripts", "nativeMessaging"], "host_permissions": ["https://example.com/*"],
                 "background": {"service_worker": "background.js"},
                 "content_scripts": [{"matches": ["https://example.com/*"], "js": ["own.js"], "run_at": "document_end"}]}
                """,
            "own.js": """
                document.addEventListener("artemis-cut-relay", () => chrome.runtime.sendMessage(document.documentElement.dataset.cutRelay));
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                const report = (kind, text) => api.runtime.sendNativeMessage("app.artemis.compat",
                  { artemisCompat: "probe.report", cutProbe: kind, text: String(text) });
                const ports = [];
                const code = `/* artemis-cut-probe */ (() => {
                  const real = globalThis.chrome, root = document.documentElement, tag = location.search.slice(1);
                  const open = (name) => {
                    const port = real.runtime.connect({ name });
                    port.onMessage.addListener((message) => { root.dataset.cutHeard = (root.dataset.cutHeard || "") + name + ":" + message + ","; });
                    port.onDisconnect.addListener(() => { root.dataset.cutGone = (root.dataset.cutGone || "") + name + ","; });
                  };
                  open(tag);
                  real.runtime.onMessage.addListener((message, sender, respond) => respond("heard " + message));
                  document.addEventListener("artemis-cut", () => {
                    try { open(tag + "-" + root.dataset.cutSay); } catch (e) { root.dataset.cutThrew = String(e); }
                  });
                })();`;
                api.runtime.onUserScriptConnect.addListener((port) => {
                  report("connect", port.name);
                  ports.push(port);
                  port.onDisconnect.addListener(() => report("left", port.name));
                });
                api.runtime.onMessage.addListener((message) => {
                  if (message.startsWith("poke")) {
                    let sent = 0;
                    for (const port of ports) try { port.postMessage(message); sent++; } catch (e) {}
                    report("poked", message + " " + sent);
                  }
                  if (message === "off") api.userScripts.configureWorld({ messaging: false }).then(() => report("messaging", "off"));
                });
                (async () => {
                  await api.userScripts.configureWorld({ messaging: true });
                  await api.userScripts.unregister();
                  await api.userScripts.register([{ id: "cut", matches: ["https://example.com/*"], runAt: "document_end",
                    js: [{ code }] }]);
                  report("ready", "1");
                })();
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("user-script cuts: the cut probe installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        manager.setAllowsIncognito(ext, true)
        let reports = { (kind: String) in
            ExtensionProxyBridge.shared.probeReports.filter { $0["cutProbe"] as? String == kind }.compactMap { $0["text"] as? String }
        }
        let count = { (kind: String, text: String) in reports(kind).filter { $0 == text }.count }
        let read = { (tab: BrowserTab, name: String) async -> String in
            (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''") as? String) ?? ""
        }
        let relay = { (tab: BrowserTab, text: String) async in
            _ = try? await tab.webView.evaluateJavaScript(
                "document.documentElement.dataset.cutRelay = '\(text)'; document.dispatchEvent(new Event('artemis-cut-relay')); 0")
        }
        let marked = { (isPrivate: Bool) in
            SharedWebContent.userContentController(for: Profile.defaultID, isPrivate: isPrivate).userScripts
                .contains { $0.source.contains("artemis-cut-probe") }
        }
        let keyOf = { (tab: BrowserTab) async in
            (try? await tab.webView.evaluateJavaScript(UserScriptWorld.frameKey, contentWorld: .defaultClient)) as? String
        }
        let tell = { (key: String?) async -> String in
            guard let key, let context = ext.contexts[Profile.defaultID] else { return "no key" }
            let told = await UserScriptWorld.handle(
                "userScripts.tabMessage", ["keys": [key], "message": #""ping""#], for: context, in: Profile.defaultID)
            return "\(told["heard"] as? Bool ?? false) \(told["reply"] as? String ?? "nil")"
        }
        await settle(.seconds(25)) { !reports("ready").isEmpty && marked(false) && marked(true) }
        try? await Task.sleep(for: .milliseconds(500))

        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let incognito = TabManager(core: tabs.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: parent)
        let hub = tabs.newTab(url: URL(string: "https://example.com/?hub"), select: false)
        let secret = incognito.newTab(url: URL(string: "https://example.com/?secret"), select: false)
        await settle(.seconds(25)) { reports("connect").contains("hub") && reports("connect").contains("secret") }
        try? await Task.sleep(for: .milliseconds(500))
        let secretKey = await keyOf(secret)
        await relay(hub, "poke1")
        await settle(.seconds(10)) { await read(secret, "cutHeard").contains("poke1") }
        let open = [await read(secret, "cutHeard"), await tell(secretKey)]

        // incognito access revoked, then granted again
        manager.setAllowsIncognito(ext, false)
        await settle(.seconds(10)) { reports("left").contains("secret") }
        await settle(.seconds(5)) { await !read(secret, "cutGone").isEmpty }
        try? await Task.sleep(for: .seconds(1))
        await relay(hub, "poke2")
        await settle(.seconds(10)) { await read(hub, "cutHeard").contains("poke2") }
        try? await Task.sleep(for: .seconds(1))
        let revoked = [
            await read(secret, "cutHeard"), await read(secret, "cutGone"), "\(count("left", "secret"))", await tell(secretKey),
            UserScriptWorld.holdsPorts(of: secret.webView) ? "held" : "dropped", await read(hub, "cutGone"),
        ]
        record(
            "user-script ports: revoking incognito access ends a private page's ports both ways, once, and the extension reaches its script no more",
            open == ["secret:poke1,", #"true "heard ping""#] && revoked == ["secret:poke1,", "secret,", "1", "false nil", "dropped", ""],
            "open \(open), revoked: heard, ended in page, ends heard, tabs.sendMessage, ports, other page's ends \(revoked)")
        manager.setAllowsIncognito(ext, true)
        await settle(.seconds(10)) { marked(true) }
        _ = try? await secret.webView.evaluateJavaScript(
            "document.documentElement.dataset.cutSay = 'again'; document.dispatchEvent(new Event('artemis-cut')); 0")
        await settle(.seconds(25)) { reports("connect").contains("secret-again") }
        await relay(hub, "poke3")
        await settle(.seconds(10)) { await read(secret, "cutHeard").contains("poke3") }
        try? await Task.sleep(for: .seconds(1))
        let regranted = [
            await read(secret, "cutHeard"), "\(count("connect", "secret"))", "\(count("left", "secret"))", await read(secret, "cutGone"),
            await tell(secretKey),
        ]
        record(
            "user-script ports: granting incognito access again opens fresh ports only",
            regranted == ["secret:poke1,secret-again:poke3,", "1", "1", "secret,", #"true "heard ping""#],
            "heard, opened, ends heard, ended in page, tabs.sendMessage: \(regranted)")
        incognito.close(secret)
        incognito.windowWillClose()
        manager.windowDidClose(incognito)
        defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)

        // messaging turned off
        let plain = tabs.newTab(url: URL(string: "https://example.com/?plain"), select: false)
        await settle(.seconds(25)) { reports("connect").contains("plain") }
        try? await Task.sleep(for: .milliseconds(500))
        let plainKey = await keyOf(plain)
        let plainOpen = await tell(plainKey)
        await relay(hub, "off")
        await settle(.seconds(10)) { reports("messaging").contains("off") }
        await settle(.seconds(10)) { reports("left").contains("plain") && reports("left").contains("hub") }
        try? await Task.sleep(for: .seconds(1))
        await relay(hub, "poke4")
        await settle(.seconds(10)) { reports("poked").contains { $0.hasPrefix("poke4") } }
        try? await Task.sleep(for: .seconds(1))
        let off = [
            await read(plain, "cutHeard"), await read(plain, "cutGone"), await read(hub, "cutGone"),
            "\(count("left", "plain")) \(count("left", "hub"))", await tell(plainKey),
            [plain, hub].contains { UserScriptWorld.holdsPorts(of: $0.webView) } ? "held" : "dropped",
        ]
        tabs.close(plain)
        tabs.close(hub)
        manager.remove(ext)
        record(
            "user-script ports: turning messaging off ends every page's ports both ways, once, and the extension reaches its scripts no more",
            plainOpen.hasPrefix("true") && off == ["", "plain,", "hub,", "1 1", "false nil", "dropped"],
            "open \(plainOpen); off: heard, ended in pages, ends heard, tabs.sendMessage, ports \(off), \(reports("poked").last ?? "-")")
    }
}
#endif
