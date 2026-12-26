// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    private static let framedJS = #"""
        const namespaces = ["action", "alarms", "browserAction", "commands", "contextMenus", "cookies",
          "declarativeNetRequest", "menus", "pageAction", "scripting", "tabs", "webNavigation", "windows"];
        const answered = ["constructor", "getBadgeBackgroundColor", "setBadgeBackgroundColor", "isRegexSupported"];
        const methods = (object) => {
          const names = new Set();
          for (let o = object; o && o !== Object.prototype; o = Object.getPrototypeOf(o)) {
            for (const name of Object.getOwnPropertyNames(o)) if (typeof object[name] === "function") names.add(name);
          }
          return [...names].filter((name) => !answered.includes(name));
        };
        const outcome = async (call) => {
          try { return "answered " + await call(); } catch (e) { return e.message; }
        };
        const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms, "no answer"));
        const allWell = "changed yes, told yes, port pong closed, stored 1, asked pong, badge 4, regex true, url true";
        const others = async (root) => {
          const step = (name, promise) => Promise.race([promise, pause(15000)]).then((value) => `${name} ${value}`, (e) => `${name} ${e.message}`);
          const button = root.action ?? root.browserAction;
          const steps = [
            step("changed", new Promise((resolve) => root.storage.onChanged.addListener(() => resolve("yes")))),
            step("told", new Promise((resolve) => root.runtime.onMessage.addListener((message) => { if (message === "told") resolve("yes"); }))),
            step("port", new Promise((resolve) => {
              const port = root.runtime.connect();
              let heard = "";
              port.onMessage.addListener((message) => { heard = message; port.postMessage("bye"); });
              port.onDisconnect.addListener(() => resolve(heard + " closed"));
              port.postMessage("hello");
            })),
            step("stored", root.storage.local.set({ k: 1, now: Math.random() }).then(() => root.storage.local.get("k")).then((found) => found.k)),
            step("asked", root.runtime.sendMessage("tell")),
            step("badge", button.getBadgeBackgroundColor({}).then((colour) => colour.length)),
            step("regex", root.declarativeNetRequest.isRegexSupported({ regex: "a" }).then((found) => found.isSupported)),
            step("url", (async () => root.runtime.getURL("frame.html") === new URL("frame.html", location.href).href && !root.runtime.lastError)()),
          ];
          return (await Promise.all(steps)).join(", ");
        };
        const refusals = async () => {
          const wrong = [];
          let calls = 0;
          for (const [which, root] of Object.entries({ chrome, browser: globalThis.browser })) {
            for (const namespace of namespaces.filter((name) => root[name])) {
              for (const name of methods(root[namespace])) {
                const call = (...args) => root[namespace][name](...args);
                const refusal = `${namespace}.${name} is not available to an extension page framed in a website`;
                const returnsID = name === "create" && /menus$/i.test(namespace);
                const plain = await outcome(() => returnsID ? call({ id: "x", title: "t" }) : call());
                const heard = name === "connect" ? refusal : await new Promise((resolve) => {
                  setTimeout(() => resolve("callback never called"), 1000);
                  try { call({}, (...values) => resolve(values.length ? "a value" : refusal)); } catch (e) { resolve("threw " + e.message); }
                });
                calls += 1;
                if (plain !== (returnsID ? "answered x" : refusal)) wrong.push(`${which}.${namespace}.${name}: ${plain}`);
                if (heard !== refusal) wrong.push(`${which}.${namespace}.${name} callback: ${heard}`);
              }
            }
          }
          for (const adopting of [false, true]) {
            if (adopting) browser = chrome;
            for (const [which, root] of Object.entries({ chrome, browser: globalThis.browser })) {
              const rest = await others(root);
              if (rest !== allWell) wrong.push(`${which}, adopting ${adopting}: ${rest}`);
            }
          }
          return { calls, wrong: wrong.slice(0, 6), count: wrong.length };
        };
        const works = async () => {
          const url = "https://framed.example/", v3 = browser.runtime.getManifest().manifest_version === 3;
          const button = v3 ? browser.action : browser.browserAction;
          const calls = {
            tabs: () => browser.tabs.query({}), windows: () => browser.windows.getAll(), alarms: () => browser.alarms.getAll(),
            cookies: () => browser.cookies.getAll({ url }), commands: () => browser.commands.getAll(), title: () => button.getTitle({}),
            rules: () => browser.declarativeNetRequest.getDynamicRules(), current: () => browser.tabs.getCurrent(),
            frames: async () => browser.webNavigation.getAllFrames({ tabId: (await browser.tabs.getCurrent()).id }),
            menus: () => new Promise((resolve) => browser.contextMenus.removeAll(() => resolve(true))),
            ...(v3 && { scripts: () => browser.scripting.getRegisteredContentScripts() }),
          };
          const failed = [];
          for (const [name, call] of Object.entries(calls)) {
            await Promise.resolve().then(call).then((value) => { if (value === undefined) failed.push(name + ": undefined"); }, (e) => failed.push(name + ": " + e.message));
          }
          return failed.join(", ") || "all work";
        };
        const frame = (hash) => {
          const inner = document.createElement("iframe");
          inner.src = "frame.html#" + hash;
          document.body.append(inner);
        };
        if (location.hash === "#nest") frame("refusals");
        if (location.hash === "#works") works().then((found) => parent.postMessage(found, "*"));
        if (location.hash === "#refusals") {
          const report = () => refusals().then((found) => top.postMessage(found, "*"));
          addEventListener("message", (e) => { if (e.data === "again") report(); });
          report();
        }
        """#

    /// an extension page framed in a site can't make WebKit kill the site: the calls that would fail instead,
    /// while the extension's own pages, and frames inside them, keep them
    static func testFramedCalls(manager: TabManager) async {
        let extensions = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-framedcalls-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let permissions = [
            "alarms", "contextMenus", "menus", "cookies", "declarativeNetRequest", "scripting", "storage", "tabs", "webNavigation",
        ]
        let files = [
            "frame.html": #"<!doctype html><body></body><script src="frame.js"></script>"#, "frame.js": framedJS,
            "bg.js": #"""
                chrome.runtime.onMessage.addListener((message, sender, respond) => {
                  setTimeout(() => chrome.runtime.sendMessage("told"), 50);
                  respond("pong");
                });
                chrome.runtime.onConnect.addListener((port) => port.onMessage.addListener(
                  (message) => message === "bye" ? port.disconnect() : port.postMessage("pong")));
                """#,
        ]
        for version in [2, 3] {
            var manifest: [String: Any] = [
                "manifest_version": version, "name": "Artemis Framed Calls v\(version)", "version": "1.0",
                "commands": ["go": ["description": "go"]],
                version == 2 ? "browser_action" : "action": [String: Any](),
                "background": version == 2 ? ["scripts": ["bg.js"]] as Any : ["service_worker": "bg.js"],
                "permissions": permissions + (version == 2 ? ["<all_urls>"] : []),
                "web_accessible_resources": version == 2
                    ? ["frame.html"] as Any : [["resources": ["frame.html"], "matches": ["<all_urls>"]]],
            ]
            if version == 3 { manifest["host_permissions"] = ["<all_urls>"] }
            let folder = root.appendingPathComponent("v\(version)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
            for (name, body) in files {
                try? body.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            guard let ext = try? await extensions.installFromDisk(folder) else {
                record("framed calls: the v\(version) probe installs", false)
                continue
            }
            defer { extensions.remove(ext) }
            extensions.setEnabled(ext, true, in: Profile.defaultID)
            extensions.setAllowsIncognito(ext, true)
            await settle(.seconds(10)) { ext.contexts[Profile.defaultID]?.isLoaded == true }
            let context = ext.context(in: Profile.defaultID)
            let url = context.baseURL.appendingPathComponent("frame.html")

            let incognito = makeIncognito(from: manager)
            let regular = manager.newTab(url: nil, select: true)
            for (place, tab, hash) in [
                ("a site", regular, "#refusals"), ("a site, inside another of its frames", regular, "#nest"),
                ("an incognito site", incognito.currentSpace.tabs.first, "#refusals"),
            ] {
                guard let tab else { record("framed calls: an incognito tab", false); continue }
                await load(tab, html: "<!doctype html><body>site</body>", at: "https://framed\(version).example/")
                let process = tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0
                let heard = { (script: String) in
                    try? await tab.webView.callAsyncJavaScript(
                        """
                        const heard = new Promise((resolve) => addEventListener("message", (e) => resolve(e.data), { once: true }));
                        \(script)
                        return await Promise.race([heard, new Promise((resolve) => setTimeout(() => resolve(null), 90000))]);
                        """, arguments: ["url": url.absoluteString + hash], contentWorld: .page) as? [String: Any]
                }
                let first = await heard("const frame = document.createElement('iframe'); frame.src = url; document.body.append(frame);")
                let collect = Selector(("_garbageCollectJavaScriptObjectsForTesting"))
                if BrowserTab.processPool.responds(to: collect) { BrowserTab.processPool.perform(collect) }
                try? await Task.sleep(for: .milliseconds(500))
                let again = await heard("const frame = frames[0]; (frame.length ? frame[0] : frame).postMessage('again', '*');")
                let lives = (try? await tab.webView.evaluateJavaScript("document.body.firstChild.data")) as? String == "site"
                    && tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 == process
                let clean = { (found: [String: Any]?) in (found?["calls"] as? Int ?? 0) > 100 && found?["count"] as? Int == 0 }
                record("framed calls: every call that would kill \(place) fails instead, and the rest works (v\(version))",
                    lives && clean(first) && clean(again),
                    "lives \(lives), \(first ?? [:]), after collection \(again ?? [:])")
            }
            manager.close(regular)
            incognito.windowWillClose()

            let own = manager.newTab(url: url, configuration: context.webViewConfiguration, select: true)
            own.load(url)
            await settle(.seconds(10)) { !own.webView.isLoading && own.webView.url == url }
            let found = try? await own.webView.callAsyncJavaScript(
                """
                const inner = new Promise((resolve) => addEventListener("message", (e) => resolve(e.data), { once: true }));
                frame("works");
                const rest = await others(chrome);
                return [await works(), await inner, rest === allWell ? "all work" : rest];
                """, contentWorld: .page) as? [String]
            record("framed calls: the extension's own page and a frame in it keep them all (v\(version))",
                found == ["all work", "all work", "all work"], "\(found ?? [])")
            manager.close(own)
        }
    }
}
#endif
