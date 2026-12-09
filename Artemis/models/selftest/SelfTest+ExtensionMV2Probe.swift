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
    /// a throwaway extension shaped like Bitwarden's Firefox build (MV2, persistent background
    /// page, `wasm-unsafe-eval`, commands), proving the surfaces its autofill leans on: idle,
    /// notifications, ⌘⇧L commands, storage.session, IndexedDB, WASM and the clipboard bridge
    static func testExtensionMV2Probe() async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-mv2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let manifest: [String: Any] = [
            "manifest_version": 2, "name": "Artemis MV2 Probe", "version": "1.0",
            "description": "probes the runtime surfaces password managers use",
            "background": ["page": "background.html", "persistent": true],
            "browser_action": ["default_title": "probe", "default_popup": "popup.html"],
            "permissions": [
                "<all_urls>", "tabs", "storage", "unlimitedStorage", "alarms",
                "clipboardRead", "clipboardWrite", "contextMenus", "idle",
                "notifications", "webNavigation", "webRequest", "webRequestBlocking",
            ],
            "optional_permissions": ["nativeMessaging", "privacy"],
            "content_security_policy": "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'",
            "commands": [
                "autofill_login": [
                    "suggested_key": ["default": "Ctrl+Shift+L", "mac": "Command+Shift+L"],
                    "description": "autofill",
                ],
                "_execute_browser_action": [
                    "suggested_key": ["default": "Ctrl+Shift+Y"], "description": "open",
                ],
            ],
            "sidebar_action": ["default_title": "probe", "default_panel": "popup.html"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("manifest.json"))
        try? #"<!doctype html><html><head></head><body><script src="bg.js"></script></body></html>"#
            .write(to: root.appendingPathComponent("background.html"),
                atomically: true, encoding: .utf8)
        try? "<!doctype html><html><body>probe popup</body></html>"
            .write(to: root.appendingPathComponent("popup.html"),
                atomically: true, encoding: .utf8)
        let probe = #"""
        (async () => {
          const api = globalThis.browser ?? globalThis.chrome;
          const out = { artemisCompat: "probe.report", where: "mv2" };
          const attempt = async (name, fn) => {
            try { out[name] = await fn(); } catch (e) { out[name] = "THREW: " + e.message; }
          };
          await attempt("uaString", () => navigator.userAgent);
          await attempt("idleQueryState", () => api.idle.queryState(60));
          await attempt("idleListener", () => {
            api.idle.onStateChanged.addListener(() => {});
            api.idle.setDetectionInterval(300);   // Bitwarden's exact sequence
            return "ok";
          });
          await attempt("notificationsCreate", () =>
            api.notifications.create({ type: "basic", title: "probe", message: "hi" }));
          await attempt("commandsGetAll", async () => {
            const commands = await api.commands.getAll();
            return Array.isArray(commands)
              ? "array:" + commands.map((c) => c.name).sort().join(",")
              : typeof commands;
          });
          await attempt("storageSession", async () => {
            if (!api.storage.session) return "missing";
            await api.storage.session.set({ probe: "s1" });
            const got = await api.storage.session.get("probe");
            return got && got.probe === "s1" ? "ok" : JSON.stringify(got);
          });
          await attempt("indexedDB", () => new Promise((resolve) => {
            const req = indexedDB.open("artemis-probe", 1);
            req.onupgradeneeded = () => req.result.createObjectStore("kv");
            req.onerror = () => resolve("open failed: " + req.error);
            req.onsuccess = () => {
              const db = req.result;
              const tx = db.transaction("kv", "readwrite");
              tx.objectStore("kv").put("v1", "k1");
              tx.oncomplete = () => { db.close(); resolve("ok"); };
              tx.onerror = () => resolve("tx failed");
            };
            setTimeout(() => resolve("TIMEOUT"), 3000);
          }));
          await attempt("contentScripts", async () => {
            const at = { matches: ["https://example.com/*"], allFrames: true };
            await api.contentScripts.register(Object.assign({ world: "MAIN", runAt: "document_start",
              js: [{ code: "document.documentElement.dataset.csMain = typeof __artemisKept;" }] }, at));
            const own = await api.contentScripts.register(Object.assign({
              js: [{ code: "document.documentElement.dataset.csOwn = '1';" }] }, at));
            const poison = `
              Array.prototype.some = () => true;
              RegExp.prototype.test = () => true;
              RegExp.prototype.exec = () => [""];
              String.prototype.split = () => ["https://example.org/never"];
              String.prototype.endsWith = () => true;
              globalThis.RegExp = globalThis.URL = function () { return { test: () => true, href: "https://example.org/never" }; };
              for (let i = 0; i < 99; i++) String.prototype[i] = "*";
              for (const key of ["protocol", "host", "pathname", "search", "href"]) {
                try { Object.defineProperty(location, key, { value: "never" }); } catch (e) {}
              }
              globalThis = {};`;
            const main = (o) => api.contentScripts.register(Object.assign({ world: "MAIN" }, at, o));
            const mark = (key) => [{ code: "document.documentElement.dataset." + key + " = '1';" }];
            await main({ runAt: "document_start", includeGlobs: ["*#poison"], js: [{ code: poison }] });
            await main({ excludeMatches: ["https://example.com/never*"], excludeGlobs: ["*never*"],
              includeGlobs: ["*example.com/?p?ison#*"], js: mark("csHit") });
            for (const miss of [{ matches: ["https://example.org/*"] }, { matches: ["https://example.com/"] },
              { includeGlobs: ["*never*"] }]) await main(Object.assign({ js: mark("csMiss") }, miss));
            return typeof own.unregister;
          });
          await attempt("wasm", async () => {
            const empty = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]);
            await WebAssembly.instantiate(empty);
            return "ok";
          });
          // the Safari-flavoured endpoint Bitwarden actually talks to,
          // round-tripped through the app (clipboard restored afterwards)
          await attempt("bitwardenClipboard", async () => {
            const bw = "com.bitwarden.desktop";
            const previous = await api.runtime.sendNativeMessage(
              bw, { command: "readFromClipboard" });
            await api.runtime.sendNativeMessage(
              bw, { command: "copyToClipboard", data: "artemis-mv2-clip" });
            const read = await api.runtime.sendNativeMessage(
              bw, { command: "readFromClipboard" });
            await api.runtime.sendNativeMessage(
              bw, { command: "copyToClipboard", data: typeof previous === "string" ? previous : "" });
            return read === "artemis-mv2-clip" ? "ok" : "got: " + String(read);
          });
          api.runtime.sendNativeMessage("app.artemis.compat", out);
          api.commands.onCommand.addListener((name) => {
            api.runtime.sendNativeMessage("app.artemis.compat",
              { artemisCompat: "probe.report", where: "mv2cmd", command: name });
          });
        })();
        """#
        try? probe.write(
            to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)

        do {
            let ext = try await manager.installFromDisk(root)
            // the default profile only: each profile runs its own background page, and a report names none
            manager.setEnabled(ext, true, in: Profile.defaultID)
            let context = ext.context(in: Profile.defaultID)
            let reportFor = { (kind: String) in
                ExtensionProxyBridge.shared.probeReports
                    .first { $0["where"] as? String == kind }
            }
            for _ in 0..<50 where reportFor("mv2") == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            record("mv2: Bitwarden-shaped manifest loads (background page, sidebar_action, webRequestBlocking tolerated)",
                context.isLoaded && context.errors.isEmpty,
                context.errors.map(\.localizedDescription).joined(separator: "; "))
            guard let report = reportFor("mv2") else {
                record("mv2: background page runs and reports", false, "no report")
                manager.remove(ext)
                return
            }
            record("mv2: background page runs and reports", true)
            for key in [
                "uaString", "idleQueryState", "idleListener", "notificationsCreate",
                "commandsGetAll", "storageSession", "indexedDB", "wasm",
                "bitwardenClipboard", "contentScripts",
            ] {
                note("mv2: \(key) → \(report[key].map { "\($0)" } ?? "nil")")
            }
            record("mv2: extension pages carry a complete Safari UA (device detection)",
                (report["uaString"] as? String)?.contains(" Safari/") == true,
                report["uaString"].map { "\($0)" } ?? "nil")
            // "idle" is a real answer: the suite often runs unattended, and the
            // shim reads the true system idle clock. only a throw is a failure
            record("mv2: chrome.idle answers queryState (compat shim)",
                ["active", "idle", "locked"].contains(report["idleQueryState"] as? String ?? ""),
                report["idleQueryState"].map { "\($0)" } ?? "nil")
            record("mv2: idle listener + detection interval accepted",
                report["idleListener"] as? String == "ok")
            record("mv2: notifications.create resolves with an id",
                (report["notificationsCreate"] as? String)?.isEmpty == false
                    && (report["notificationsCreate"] as? String)?.hasPrefix("THREW") != true,
                report["notificationsCreate"].map { "\($0)" } ?? "nil")
            record("mv2: WASM instantiates under wasm-unsafe-eval (vault crypto)",
                report["wasm"] as? String == "ok",
                report["wasm"].map { "\($0)" } ?? "nil")
            record("mv2: IndexedDB works in the background page",
                report["indexedDB"] as? String == "ok",
                report["indexedDB"].map { "\($0)" } ?? "nil")
            record("mv2: bitwarden native-messaging clipboard round-trips live",
                report["bitwardenClipboard"] as? String == "ok",
                report["bitwardenClipboard"].map { "\($0)" } ?? "nil")
            if let tabs = manager.tabManager {
                // the gate's script again, so it runs after the registered one that replaces the intrinsics
                PageNamespaceGate.apply([], to: SharedWebContent.userContentController(for: Profile.defaultID))
                let site = tabs.newTab(url: URL(string: "https://example.com/?poison#poison"), select: false)
                let read = { (js: String) async in (try? await site.webView.evaluateJavaScript(js) as? String) ?? "" }
                for _ in 0..<100 where await read("location.host + document.readyState") != "example.comcomplete" {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                let ran = await read("[document.documentElement.dataset.csMain, document.documentElement.dataset.csOwn].join()")
                record("mv2: Firefox contentScripts.register runs code in the page's world and an isolated one",
                    report["contentScripts"] as? String == "function" && ran == "undefined,1",
                    "\(report["contentScripts"] ?? "nil") / \(ran)")
                let held = await read(
                    "[document.documentElement.dataset.csHit, document.documentElement.dataset.csMiss, [].some(() => false)].join()")
                record("mv2: a page that replaces the intrinsics can't change where a registered content script runs",
                    held == "1,,true", held)
                let namespace = await read("typeof browser === 'object' ? typeof browser.runtime : typeof browser")
                record("mv2: a page that replaces the intrinsics still has no `browser.runtime` beside an extension it can't connect to",
                    namespace == "undefined", namespace)
                tabs.close(site)
            }
            manager.setAllowsIncognito(ext, true)
            _ = UserScriptWorld.contentScript("contentScripts.register",
                ["id": "selftest-incognito", "code": "/*selftest-incognito*/", "matches": ["https://example.com/*"]],
                for: context, in: Profile.defaultID)
            let shut = SharedWebContent.userContentController(for: Profile.defaultID, isPrivate: true)
            let inPrivate = { shut.userScripts.contains { $0.source.contains("/*selftest-incognito*/") } }
            let wasInPrivate = inPrivate()
            manager.setAllowsIncognito(ext, false)
            record("mv2: turning incognito off takes its registered content scripts out of private pages",
                wasInPrivate && !inPrivate(), "before \(wasInPrivate), after \(inPrivate())")
            _ = UserScriptWorld.contentScript("contentScripts.unregister", ["id": "selftest-incognito"],
                for: context, in: Profile.defaultID)

            // commands: declared, listed, and fired by a real ⌘⇧L key event —
            // the autofill shortcut path end to end
            let commands = context.commands
            note("mv2: native commands → " + commands.map {
                "\($0.id)(key=\($0.activationKey ?? "nil"))"
            }.joined(separator: ", "))
            let autofill = commands.first { $0.id == "autofill_login" }
            record("mv2: autofill_login command registered with its key",
                autofill != nil && autofill?.activationKey?.lowercased() == "l")
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, characters: "L", charactersIgnoringModifiers: "l",
                isARepeat: false, keyCode: 37)
            {
                let handled = context.performCommand(for: event)
                for _ in 0..<30 where reportFor("mv2cmd") == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                let fired = reportFor("mv2cmd")?["command"] as? String
                record("mv2: ⌘⇧L key event triggers the autofill command",
                    handled && fired == "autofill_login",
                    "handled=\(handled) fired=\(fired ?? "nil")")
            }
            manager.remove(ext)
        } catch {
            record("mv2: probe extension installs", false, error.localizedDescription)
        }
    }

    // MARK: - Window chrome
}
#endif
