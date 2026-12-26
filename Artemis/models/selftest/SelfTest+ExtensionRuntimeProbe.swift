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
    /// installs a throwaway extension and asks the runtime what it does for the calls
    /// real extensions crash on: `tabs.query` shapes, `i18n.detectLanguage`, `contextMenus`
    static func testExtensionRuntimeProbe() async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-probe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Runtime Probe", "version": "1.0",
            "background": ["scripts": ["probe.js"]],
            "action": ["default_title": "probe"],
            "permissions": ["tabs", "contextMenus", "nativeMessaging", "storage", "scripting"],
            "host_permissions": ["<all_urls>"],
            "content_scripts": [[
                "matches": ["https://selftest.example/*", "http://*/*", "https://*/*"],
                "js": ["content.js"], "run_at": "document_start", "all_frames": false,
            ]],
        ]
        try? JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("manifest.json"))
        let probe = #"""
        (async () => {
          const api = globalThis.browser ?? globalThis.chrome;
          const report = { artemisCompat: "probe.report", where: "background" };
          const attempt = async (name, fn) => {
            try { report[name] = await fn(); } catch (e) { report[name] = "THREW: " + e.message; }
          };
          await attempt("queryAll", async () => {
            const t = await api.tabs.query({});
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          // the exact call Surfshark's TabLanguageStore makes
          await attempt("queryFiltered", async () => {
            const t = await api.tabs.query({ status: "complete", url: ["http://*/*", "https://*/*"] });
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          await attempt("queryActive", async () => {
            const t = await api.tabs.query({ active: true, currentWindow: true });
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          await attempt("queryCallbackForm", () => new Promise((resolve) => {
            api.tabs.query({}, (t) => resolve(Array.isArray(t) ? `array:${t.length}` : typeof t));
          }));
          // promisify wrappers (webextension-polyfill) capture the method detached from its
          // namespace object: `const q = browser.tabs.query; q({})`
          await attempt("queryDetached", async () => {
            const q = api.tabs.query;
            const t = await q({});
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          await attempt("getAllDetached", async () => {
            const g = api.windows.getAll;
            const w = await g({});
            return Array.isArray(w) ? `array:${w.length}` : typeof w;
          });
          await attempt("storageDetached", async () => {
            const s = api.storage.local.set;
            await s({ probe: 1 });
            return "ok";
          });
          // shape diagnostics: why didn't rebinding take?
          await attempt("shapeOwnProps", () =>
            JSON.stringify(Object.getOwnPropertyNames(api.tabs).slice(0, 6)));
          await attempt("shapeProtoProps", () => {
            const proto = Object.getPrototypeOf(api.tabs);
            return proto ? JSON.stringify(Object.getOwnPropertyNames(proto).slice(0, 6)) : "null";
          });
          await attempt("shapeStableIdentity", () =>
            String(api.tabs === api.tabs) + "/" + String(api.tabs.query === api.tabs.query));
          await attempt("shapeDescriptor", () => {
            const d = Object.getOwnPropertyDescriptor(api.tabs, "query");
            return d ? `writable=${d.writable} get=${typeof d.get} configurable=${d.configurable}` : "none";
          });
          await attempt("shapeAssignSticks", () => {
            const marker = () => "marker";
            try { api.tabs.__probe = marker; } catch (e) { return "THREW: " + e.message; }
            return String(api.tabs.__probe === marker);
          });
          // does the runtime think our tabs/windows are private? an extension that believes
          // it is in a private window refuses to log you in
          await attempt("incognitoFlags", async () => {
            const tabs = await api.tabs.query({});
            const wins = await api.windows.getAll({});
            return "tab.incognito=" + String(tabs[0] && tabs[0].incognito)
              + " window.incognito=" + String(wins[0] && wins[0].incognito)
              + " extension.inIncognitoContext=" + String(api.extension?.inIncognitoContext);
          });
          await attempt("actionMethods", () => {
            const names = ["setBadgeText", "setBadgeBackgroundColor", "setBadgeTextColor",
                           "setTitle", "setIcon", "getBadgeText", "openPopup", "setPopup"];
            const missing = names.filter((n) => typeof api.action?.[n] !== "function");
            return missing.length ? "MISSING: " + missing.join(",") : "all present";
          });
          await attempt("i18nMethods", () => {
            const names = ["getMessage", "getUILanguage", "getAcceptLanguages", "detectLanguage"];
            const missing = names.filter((n) => typeof api.i18n?.[n] !== "function");
            return missing.length ? "MISSING: " + missing.join(",") : "all present";
          });
          await attempt("shapeCallWithThis", async () => {
            const q = api.tabs.query;
            const t = await q.call(api.tabs, {});
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          // regression instrumentation: did the shim's rebinding land on THIS
          // script's view of the namespace, and does rebinding here work?
          await attempt("shapeQueryIsOwn", () =>
            String(Object.getOwnPropertyNames(api.tabs).includes("query"))
              + "/" + String(Object.getOwnPropertyNames(api.windows).includes("getAll"))
              + "/compatReady=" + String(globalThis.__artemisCompatReady)
              + "/sameApi=" + String((globalThis.browser ?? globalThis.chrome) === api));
          await attempt("rebindNow", async () => {
            api.tabs.query = api.tabs.query.bind(api.tabs);
            const q = api.tabs.query;
            const t = await q({});
            return Array.isArray(t) ? `array:${t.length}` : typeof t;
          });
          await attempt("detectLanguage", async () => {
            if (!api.i18n || !api.i18n.detectLanguage) return "missing";
            const r = await api.i18n.detectLanguage("hello world this is english text");
            return typeof r + ":" + JSON.stringify(r);
          });
          await attempt("contextMenusCreate", () => new Promise((resolve) => {
            try {
              const id = api.contextMenus.create({ id: "probe", title: "probe", contexts: ["page"] },
                () => resolve(api.runtime.lastError ? "lastError: " + api.runtime.lastError.message : "ok"));
              if (id === undefined) resolve("undefined-id");
            } catch (e) { resolve("THREW: " + e.message); }
          }));
          await attempt("menusMissing", async () => {
            const updated = await api.contextMenus.update("no-such-item", { title: "x" }).then(() => "resolved", (e) => e.message);
            const removed = await new Promise((resolve) => api.contextMenus.remove("no-such-item",
              () => resolve(chrome.runtime.lastError ? chrome.runtime.lastError.message : "ok")));
            return updated + " | " + removed;
          });
          report.windowsGetAll = await api.windows.getAll({}).then(
            (w) => `array:${w.length}`, (e) => "THREW: " + e.message);
          await attempt("setBadgeText", () => api.action.setBadgeText({ text: "7" }).then(() => "ok"));
          // a closed loopback port: only the network may refuse it, never the shim's fetch wrapper
          await attempt("fetchRequestBody", () => fetch(new Request("http://127.0.0.1:9/", { method: "POST", body: "x" }))
            .then((r) => "status " + r.status, (e) => "refused: " + e.message));
          api.runtime.sendNativeMessage("app.artemis.compat", report);

          // slow follow-up, its own report: does a background fetch to a host-permitted URL
          // carry that site's cookies? Chrome special-cases this
          const cookies = { artemisCompat: "probe.report", where: "cookies" };
          try {
            const jar = "https://httpbin.org";
            const tab = await api.tabs.create({ url: jar + "/cookies/set?artemis=probe", active: false });
            await new Promise((r) => setTimeout(r, 3500));
            // a SameSite=Lax cookie, the class WebKit withholds from extension fetches and the
            // compat bridge must carry. planted natively: document.cookie via executeScript is unreliable
            try {
              await api.runtime.sendNativeMessage("app.artemis.compat",
                { artemisCompat: "probe.setLaxCookie", url: jar + "/cookies" });
            } catch (e) { cookies.laxSetup = "THREW: " + e.message; }
            await new Promise((r) => setTimeout(r, 400));
            try {
              const nb = await api.runtime.sendNativeMessage("app.artemis.compat",
                { artemisCompat: "fetch.needsBridge", url: jar + "/cookies" });
              cookies.needsBridge = String(nb && nb.bridge);
            } catch (e) { cookies.needsBridge = "THREW: " + e.message; }
            const out = [];
            for (const mode of ["default", "include"]) {
              try {
                const opts = mode === "include" ? { credentials: "include" } : {};
                opts.signal = AbortSignal.timeout(8000);
                const reply = await fetch(jar + "/cookies", opts);
                const body = await reply.json();
                const got = (body && body.cookies) || {};
                out.push(mode + "=" + (got.artemis === "probe" ? "COOKIES" : "none")
                  + (got.artemislax === "1" ? "+LAX" : ""));
              } catch (e) { out.push(mode + "=THREW:" + e.message); }
            }
            try { await api.tabs.remove(tab.id); } catch (e) {}
            cookies.bgFetchCookies = out.join(" ");
          } catch (e) { cookies.bgFetchCookies = "setup THREW: " + e.message; }
          api.runtime.sendNativeMessage("app.artemis.compat", cookies);
        })();
        // forward the content-script world's report (and answer its ping)
        (globalThis.browser ?? globalThis.chrome).runtime.onMessage.addListener(
          (msg, sender, respond) => {
            if (msg && msg.artemisContentReport) {
              const api = globalThis.browser ?? globalThis.chrome;
              api.runtime.sendNativeMessage("app.artemis.compat",
                Object.assign({ artemisCompat: "probe.report" }, msg.artemisContentReport));
            }
            // sync response: listener responds before returning
            if (msg && msg.ping) { respond({ pong: 1 }); }
            // async response, the Chrome protocol: return true, respond later
            if (msg && msg.pingAsync) {
              setTimeout(() => { try { respond({ pong: 2 }); } catch (e) {} }, 50);
              return true;
            }
          });
        """#
        try? probe.write(
            to: root.appendingPathComponent("probe.js"), atomically: true, encoding: .utf8)

        // the content-script world has its own API surface, so it gets its own probe,
        // reported via runtime messaging to the background, which forwards it to native
        let contentProbe = #"""
        (async () => {
          const api = globalThis.browser ?? globalThis.chrome;
          const out = { where: "content" };
          const attempt = async (name, fn) => {
            try { out[name] = await fn(); } catch (e) { out[name] = "THREW: " + e.message; }
          };
          out.shimRan = String(globalThis.__artemisCompatReady === true);
          await attempt("runtimeId", () => typeof api.runtime.id + ":" + String(!!api.runtime.id));
          await attempt("hasStorageLocal", () => typeof api.storage?.local);
          // the exact expression Surfshark's login content script evaluates
          await attempt("storageOnChanged", () => {
            const t = api.storage.local.onChanged || api.storage.onChanged;
            return t ? typeof t.addListener : "BOTH UNDEFINED";
          });
          await attempt("storageSetDetached", async () => {
            const set = api.storage.local.set;
            await new Promise((res, rej) => set({ probe: 1 }, () =>
              api.runtime.lastError ? rej(new Error(api.runtime.lastError.message)) : res()));
            return "ok";
          });
          // is the namespace object stable? if `api.runtime` hands back a fresh wrapper on
          // every access, binding onto it is a no-op by the next read
          await attempt("namespaceStability", () => {
            const marker = () => {};
            let assignSticks = "n/a";
            try { api.runtime.__probe = marker; assignSticks = String(api.runtime.__probe === marker); }
            catch (e) { assignSticks = "THREW"; }
            return "runtimeStable=" + String(api.runtime === api.runtime)
              + " tabsStable=" + String(api.tabs === api.tabs)
              + " runtimeAssignSticks=" + assignSticks;
          });
          await attempt("sendMessageBound", () => {
            const fn = api.runtime.sendMessage;
            return "name=" + fn.name + " own=" +
              String(Object.getOwnPropertyNames(api.runtime).includes("sendMessage"));
          });
          await attempt("sendMessageCallWithThis", async () => {
            const fn = api.runtime.sendMessage;
            const reply = await fn.call(api.runtime, { ping: 1 });
            return "reply=" + String(reply && reply.pong);
          });
          await attempt("sendMessageTwoArg", async () => {
            // callback form, detached — what the polyfill actually does
            const fn = api.runtime.sendMessage;
            return await new Promise((resolve) => {
              try { fn({ ping: 1 }, (r) => resolve("reply=" + String(r && r.pong))); }
              catch (e) { resolve("THREW: " + e.message); }
              setTimeout(() => resolve("TIMEOUT"), 1500);
            });
          });
          // does WebKit honour the async-response protocol (listener returns true, responds
          // later)? every RPC-shaped extension depends on it
          await attempt("sendMessageAsyncReply", async () => {
            const reply = await Promise.race([
              api.runtime.sendMessage({ pingAsync: 1 }),
              new Promise((r) => setTimeout(() => r("TIMEOUT"), 2000)),
            ]);
            return "reply=" + (reply && reply.pong !== undefined ? String(reply.pong) : String(reply));
          });
          await attempt("sendMessageAttached", async () => {
            const reply = await api.runtime.sendMessage({ ping: 1 });
            return "reply=" + String(reply && reply.pong);
          });
          await attempt("sendMessageDetached", async () => {
            const send = api.runtime.sendMessage;
            const reply = await send({ ping: 1 });
            return "reply=" + String(reply && reply.pong);
          });
          // prove the content-script → background → native error relay works;
          // without it, breakage inside a page's content script is invisible
          console.error("artemis-relay-probe");
          try { api.runtime.sendMessage({ artemisContentReport: out }); } catch (e) {}
        })();
        """#
        try? contentProbe.write(
            to: root.appendingPathComponent("content.js"), atomically: true, encoding: .utf8)

        // uninstalling deletes WebKit's data in a profile the extension never ran in
        let defaultStorage = WebExtensionRuntime.controller(for: Profile.defaultID).configuration
            .spiValue(forKey: "_storageDirectoryPath") as? String
        if let defaultStorage, let idle = try? await manager.installFromDisk(root) {
            let data = URL(fileURLWithPath: defaultStorage).appendingPathComponent(idle.id, isDirectory: true)
            try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let planted = FileManager.default.fileExists(atPath: data.path)
            manager.remove(idle)
            record("runtime: uninstalling deletes its data in a profile it never ran in",
                planted && idle.contexts.isEmpty && !FileManager.default.fileExists(atPath: data.path), data.path)
        } else {
            record("runtime: uninstalling deletes its data in a profile it never ran in", false,
                "storage \(defaultStorage ?? "nil")")
        }

        do {
            let ext = try await manager.installFromDisk(root)
            // the default profile only: each profile runs its own background page, and a report names none
            manager.setEnabled(ext, true, in: Profile.defaultID)
            // give the background a beat to run and report
            for _ in 0..<40 where !ExtensionProxyBridge.shared.probeReports.contains(where: { $0["where"] as? String == "background" }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // drive a page load so the content script injects and reports; registration lands a
            // beat after the context loads, so reload once rather than racing it
            let probeTab = BrowserTab()
            probeTab.maker = manager.tabManager
            try? await Task.sleep(for: .milliseconds(600))
            let hasContentReport = {
                ExtensionProxyBridge.shared.probeReports
                    .contains { $0["where"] as? String == "content" }
            }
            for attempt in 0..<3 where !hasContentReport() {
                await load(
                    probeTab,
                    html: "<html><body>probe \(attempt)</body></html>")
                for _ in 0..<25 where !hasContentReport() {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            if let content = ExtensionProxyBridge.shared.probeReports
                .first(where: { $0["where"] as? String == "content" })
            {
                record("runtime: content script reports back", true)
                for key in [
                    "shimRan", "runtimeId", "hasStorageLocal", "storageOnChanged",
                    "storageSetDetached", "namespaceStability", "sendMessageAsyncReply",
                    "sendMessageBound", "sendMessageCallWithThis",
                    "sendMessageTwoArg", "sendMessageAttached", "sendMessageDetached",
                ] {
                    note("content: \(key) → \(content[key].map { "\($0)" } ?? "nil")")
                }
                record(
                    "content: the compat shim runs in content scripts",
                    (content["shimRan"] as? String) == "true")
                record(
                    "content: storage onChanged resolves (Surfshark's login check)",
                    (content["storageOnChanged"] as? String) == "function",
                    content["storageOnChanged"].map { "\($0)" } ?? "nil")
                // what matters is that detached behaves like attached — if
                // neither round-trips, that's this probe's messaging protocol,
                // not the compat layer
                let attached = content["sendMessageAttached"] as? String ?? "nil"
                let detached = content["sendMessageDetached"] as? String ?? "nil"
                // the relay is our only window into content-script failures
                var relayed = false
                for _ in 0..<20 where !relayed {
                    relayed = ExtensionProxyBridge.shared.consoleLog
                        .contains { $0.contains("artemis-relay-probe") }
                    if !relayed { try? await Task.sleep(for: .milliseconds(100)) }
                }
                record("content: console errors relay to the app", relayed)
                record(
                    "content: detached runtime.sendMessage matches attached",
                    attached == detached, "attached=\(attached) detached=\(detached)")
            } else {
                record("runtime: content script reports back", false, "no content report")
            }

            guard let report = ExtensionProxyBridge.shared.probeReports
                .first(where: { $0["where"] as? String == "background" })
            else {
                record("runtime: probe extension reports back", false, "no report received")
                manager.remove(ext)
                return
            }
            record("runtime: probe extension reports back", true)
            for _ in 0..<20 where ext.actionRevision == 0 { try? await Task.sleep(for: .milliseconds(50)) }
            let badge = ext.contexts[Profile.defaultID]?.action(for: nil)?.badgeText
            record("runtime: a badge the extension sets redraws its button",
                ext.actionRevision > 0 && badge == "7",
                "revision \(ext.actionRevision), badge \(badge ?? "nil"), set \(report["setBadgeText"] ?? "nil")")
            // every profile's context shares the extension's id; only the one the window shows may open its popup
            if let shown = ext.contexts[manager.currentProfile], let action = shown.action(for: nil) {
                let elsewhere = WKWebExtensionContext(for: ext.webExtension)
                elsewhere.uniqueIdentifier = ext.id
                let opens = { (context: WKWebExtensionContext) async in
                    (try? await manager.webExtensionController(
                        manager.controller, presentActionPopup: action, for: context)) != nil
                }
                let shownOpens = await opens(shown)
                let elsewhereOpens = await opens(elsewhere)
                record("runtime: a popup request from the extension's context in another profile is refused",
                    shownOpens && !elsewhereOpens, "shown \(shownOpens), elsewhere \(elsewhereOpens)")
            } else {
                record("runtime: a popup request from the extension's context in another profile is refused", false,
                    "no loaded context or action in the current profile")
            }
            for key in [
                "queryAll", "queryFiltered", "queryActive", "queryCallbackForm",
                "queryDetached", "getAllDetached", "storageDetached",
                "shapeOwnProps", "shapeProtoProps", "shapeStableIdentity",
                "shapeDescriptor", "shapeAssignSticks", "shapeCallWithThis",
                "shapeQueryIsOwn", "rebindNow",
                "actionMethods", "i18nMethods", "incognitoFlags", "bgFetchCookies",
                "detectLanguage", "contextMenusCreate", "windowsGetAll",
                "menusMissing",
            ] {
                note("runtime: \(key) → \(report[key].map { "\($0)" } ?? "nil")")
            }
            record("runtime: a missing menu item fails in Chrome's words",
                report["menusMissing"] as? String == "Cannot find menu item with id no-such-item | Cannot find menu item with id no-such-item",
                report["menusMissing"].map { "\($0)" } ?? "nil")
            // an extension that gets a non-array from tabs.query dies on `.filter`
            record(
                "runtime: tabs.query returns an array (promise form)",
                (report["queryAll"] as? String)?.hasPrefix("array:") == true)
            record(
                "runtime: tabs.query honours a url+status filter",
                (report["queryFiltered"] as? String)?.hasPrefix("array:") == true)
            record(
                "runtime: tabs.query callback form returns an array",
                (report["queryCallbackForm"] as? String)?.hasPrefix("array:") == true)
            // the compat shim is injected into every extension, this probe included, so a
            // detached call must behave like an attached one
            record(
                "runtime: detached tabs.query works (compat shim)",
                (report["queryDetached"] as? String)?.hasPrefix("array:") == true,
                report["queryDetached"].map { "\($0)" } ?? "nil")
            record(
                "runtime: detached windows.getAll works (compat shim)",
                (report["getAllDetached"] as? String)?.hasPrefix("array:") == true,
                report["getAllDetached"].map { "\($0)" } ?? "nil")
            record(
                "runtime: a fetch of a Request with a body reaches the network (compat shim)",
                (report["fetchRequestBody"] as? String).map { !$0.contains("disturbed") && !$0.hasPrefix("THREW") } == true,
                report["fetchRequestBody"].map { "\($0)" } ?? "nil")
            record(
                "runtime: i18n.detectLanguage answers (compat shim)",
                (report["detectLanguage"] as? String)?.contains("isReliable") == true,
                report["detectLanguage"].map { "\($0)" } ?? "nil")
            // the cookie probe opens a tab and does two remote fetches — give
            // it room; the result is informational either way
            for _ in 0..<150
            where ExtensionProxyBridge.shared.probeReports
                .contains(where: { $0["where"] as? String == "cookies" }) == false {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let cookieReport = ExtensionProxyBridge.shared.probeReports
                .first { $0["where"] as? String == "cookies" }
            let cookieResult = (cookieReport?["bgFetchCookies"] as? String) ?? "no report"
            note("runtime: background fetch cookies → \(cookieResult)")
            // this one proof depends on a remote echo service; when the network
            // (not the bridge) is what failed, say so rather than crying wolf
            let cookieProbeRan = cookieReport != nil && !cookieResult.hasPrefix("setup THREW")
            if let laxSetup = cookieReport?["laxSetup"] as? String {
                note("runtime: lax cookie setup → \(laxSetup)")
            }
            note("runtime: needsBridge → \((cookieReport?["needsBridge"] as? String) ?? "nil")")
            if cookieProbeRan {
                record(
                    "runtime: SameSite-Lax cookies bridge into background fetches",
                    cookieResult.contains("+LAX"), cookieResult)
            } else {
                note("runtime: SameSite-Lax proof skipped — echo service unreachable")
            }
            manager.remove(ext)
        } catch {
            record("runtime: probe extension installs", false, error.localizedDescription)
        }
        await recordStoppedWorkerRelaunch()
        await recordUpdateDuringRelaunch()
        await recordNotificationWake()
    }
}
#endif
