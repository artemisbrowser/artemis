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
    /// Installs a throwaway MV3 extension whose background makes an offscreen
    /// document, round-trips a message with it, lists it through getContexts
    /// and closes it — the pattern 19 of 37 surveyed extensions depend on
    static func testExtensionAPIBridgeProbe() async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-bridge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Bridge Probe", "version": "1.0",
            "background": ["service_worker": "bg.js"],
            "permissions": ["offscreen", "storage", "clipboardWrite", "identity", "sidePanel", "favicon", "system.memory"],
            "side_panel": ["default_path": "off.html"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("manifest.json"))
        let background = #"""
        (async () => {
          const api = globalThis.browser ?? globalThis.chrome;
          const report = { artemisCompat: "probe.report", where: "bridge" };
          const attempt = async (name, fn) => {
            try { report[name] = await fn(); } catch (e) { report[name] = "THREW: " + e.message; }
          };
          await attempt("create", async () => {
            await api.offscreen.createDocument({ url: "off.html", reasons: ["DOM_PARSER"],
              justification: "self-test" });
            return "ok";
          });
          await attempt("message", async () => {
            const reply = await api.runtime.sendMessage({ target: "offscreen", text: "<b>hi</b>" });
            return reply && reply.parsed;
          });
          await attempt("contexts", async () => {
            const found = await api.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"],
              documentUrls: [api.runtime.getURL("off.html")] });
            return String(found.length);
          });
          await attempt("second", () => api.offscreen.createDocument({ url: "off.html",
            reasons: ["DOM_PARSER"], justification: "self-test" }).then(() => "created", (e) => "refused"));
          await attempt("close", async () => { await api.offscreen.closeDocument(); return "ok"; });
          await attempt("hasAfterClose", async () => String(await api.offscreen.hasDocument()));
          await attempt("redirect", () => api.identity.getRedirectURL());
          await attempt("panel", async () => (await api.sidePanel.getOptions({})).path);
          await attempt("favicon", async () => String((await fetch(api.runtime.getURL("_favicon/?pageUrl="
            + encodeURIComponent("https://never.example/") + "&size=32"))).status));
          api.runtime.sendNativeMessage("app.artemis.compat", report);
        })();
        """#
        let offscreen = #"""
        (globalThis.browser ?? globalThis.chrome).runtime.onMessage.addListener((msg, sender, respond) => {
          if (!msg || msg.target !== "offscreen") return;
          const doc = new DOMParser().parseFromString(msg.text, "text/html");
          respond({ parsed: doc.body.textContent });
        });
        """#
        try? background.write(
            to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? offscreen.write(
            to: root.appendingPathComponent("off.js"), atomically: true, encoding: .utf8)
        try? "<html><head><script src=\"off.js\"></script></head><body></body></html>".write(
            to: root.appendingPathComponent("off.html"), atomically: true, encoding: .utf8)

        do {
            let ext = try await manager.installFromDisk(root)
            defer { manager.remove(ext) }
            manager.setEnabled(ext, true)
            let report = { ExtensionProxyBridge.shared.probeReports
                .first { $0["where"] as? String == "bridge" } }
            for _ in 0..<100 where report() == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let report = report() else {
                return record("bridge: probe extension reports back", false, "no report")
            }
            let value = { (key: String) in report[key].map { "\($0)" } ?? "nil" }
            record("bridge: offscreen document is created", value("create") == "ok", value("create"))
            record("bridge: background and offscreen document exchange messages",
                value("message") == "hi", value("message"))
            record("bridge: getContexts finds the offscreen document by URL",
                value("contexts") == "1", value("contexts"))
            record("bridge: a second offscreen document is refused, as in Chrome",
                value("second") == "refused", value("second"))
            record("bridge: closeDocument closes it",
                value("close") == "ok" && value("hasAfterClose") == "false",
                value("close") + "/" + value("hasAfterClose"))
            record("bridge: a disk install's redirect URL is a chromiumapp.org URL",
                value("redirect").hasSuffix(".chromiumapp.org/"), value("redirect"))
            record("bridge: side_panel.default_path is the panel's path",
                value("panel") == "off.html", value("panel"))
            record("bridge: _favicon/ is answered, 404 for a site with no icon in history",
                value("favicon") == "404", value("favicon"))

            // a popup's button opens it while the popover is key: the panel still rides the browser window
            let stray = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 360, height: 460), styleMask: [.titled],
                backing: .buffered, defer: false)
            stray.isReleasedWhenClosed = false
            stray.makeKeyAndOrderFront(nil)
            ExtensionAPIBridge.shared.gestured(ext.context)
            let opened = await ExtensionAPIBridge.shared.handle(["artemisCompat": "sidePanel.open"], for: ext.context)
            let browser = BrowserWindows.shared.browserScope.flatMap(BrowserWindows.shared.window(of:))
            let isPanel = { (window: NSWindow) in window is NSPanel && window.title == ext.name }
            let attached = browser?.childWindows?.contains(where: isPanel) == true
                && stray.childWindows?.contains(where: isPanel) != true
            _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "sidePanel.close"], for: ext.context)
            stray.close()
            record("bridge: a side panel attaches to the browser window, not the key one",
                opened?["ok"] as? Bool == true && attached, opened.map { "\($0)" } ?? "nil")
            let hostRefs = { () -> mach_port_urefs_t in
                let host = mach_host_self()
                defer { mach_port_deallocate(mach_task_self_, host) }
                var refs: mach_port_urefs_t = 0
                mach_port_get_refs(mach_task_self_, host, MACH_PORT_RIGHT_SEND, &refs)
                return refs
            }
            let refsBefore = hostRefs()
            var info: [String: Any]?
            for _ in 0..<20 { info = await ExtensionAPIBridge.shared.handle(["artemisCompat": "system.info"], for: ext.context) }
            let refsAfter = hostRefs()
            let (available, memory) = (info?["available"] as? Double ?? 0, info?["memory"] as? Double ?? 0)
            record("bridge: system.info reads free memory and gives back each host port reference it takes",
                available > 0 && available < memory && refsAfter == refsBefore,
                "\(refsBefore) → \(refsAfter) send refs, \(Int(available / 1e6)) of \(Int(memory / 1e6)) MB free")
        } catch {
            record("bridge: probe extension installs", false, error.localizedDescription)
        }
        await recordOffscreenEverywhere()
        await recordNativeNamespaces()
        await recordBrowserNotifications()
    }

    /// `chrome.offscreen` and `browser.offscreen` in a worker, a popup and a page all act on the document Artemis
    /// holds, and a worker that restarts while it is open finds it
    private static func recordOffscreenEverywhere() async {
        BrowserTab.setFeature("ArtemisNoSuchFeature", false, on: WKPreferences())
        record("offscreen: switching off a feature this WebKit lacks does nothing", true)
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-offscreen-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let shared = #"""
            const native = (message) => chrome.runtime.sendNativeMessage("app.artemis.compat", message);
            const tried = (promise) => promise.then(() => "ok", () => "refused");
            const parameters = { url: "off.html", reasons: ["DOM_PARSER"], justification: "self-test" };
            const state = async (api) => [
              (await api.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] })).length,
              await api.offscreen.hasDocument(), !!(await native({ artemisCompat: "contexts.list" })).offscreen].join("/");
            const walk = async (api) => {
              try {
                const open = () => tried(api.offscreen.createDocument(parameters));
                const close = () => tried(api.offscreen.closeDocument());
                return [await open(), await open(), await state(api), await close(), await state(api), await close()].join(" ");
              } catch (e) { return "threw " + e.message; }
            };
            const guard = async (api) => {
              try {
                const found = await api.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"],
                  documentUrls: [api.runtime.getURL("off.html")] });
                if (!found.length) await api.offscreen.createDocument(parameters);
                return (found.length ? "kept " : "created ") + await api.runtime.sendMessage({ to: "offscreen" });
              } catch (e) { return "threw " + e.message; }
            };
            const report = (where, fields) => native({ artemisCompat: "probe.report", where: "offscreen " + where, ...fields });
            const walked = async (where) =>
              report(where, { chrome: await walk(chrome), browser: await walk(globalThis.browser) });

            """#
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Offscreen Probe", "version": "1.0",
                 "permissions": ["offscreen", "storage"], "background": {"service_worker": "bg.js"},
                 "action": {"default_popup": "popup.html"}}
                """,
            "bg.js": shared + #"""
                self.addEventListener("install", () => self.skipWaiting());
                chrome.storage.local.get("guarded").then(async ({ guarded }) => guarded
                  ? report("restart", { chrome: await guard(chrome) }) : walked("worker"));
                """#,
            "popup.js": shared + #"walked("popup");"#,
            "page.js": shared + #"""
                walked("page").then(async () => {
                  const first = await guard(chrome);
                  await chrome.storage.local.set({ guarded: true });
                  report("guard", { chrome: first });
                });
                """#,
            "off.js": #"""
                chrome.runtime.onMessage.addListener((message, sender, respond) => {
                  if (message && message.to === "offscreen") respond("hi");
                });
                """#,
            "popup.html": #"<!doctype html><script src="popup.js"></script>"#,
            "page.html": #"<!doctype html><script src="page.js"></script>"#,
            "off.html": #"<!doctype html><script src="off.js"></script>"#,
        ]
        for (name, body) in files {
            try? body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let tabs = manager.tabManager, let ext = try? await manager.installFromDisk(root) else {
            return record("offscreen: the probe installs", false)
        }
        defer { manager.remove(ext) }
        let heard = { (where: String, api: String) in
            ExtensionProxyBridge.shared.probeReports.first { $0["where"] as? String == "offscreen " + `where` }?[api] as? String
        }
        let check = { (place: String) in
            await settle(.seconds(15)) { heard(place, "browser") != nil }
            for api in ["chrome", "browser"] {
                let steps = heard(place, api) ?? "no report"
                record("offscreen: create, second create, getContexts, hasDocument and close agree (\(api), \(place))",
                    steps == "ok refused 1/true/true ok 0/false/false refused", steps)
            }
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        await check("worker")
        let context = ext.context(in: Profile.defaultID)
        let action = manager.action(for: ext)
        _ = action?.loadedPopupWebView
        await check("popup")
        action?.closePopup()
        let url = context.baseURL.appendingPathComponent("page.html")
        let page = tabs.newTab(url: url, configuration: context.webViewConfiguration, select: true)
        page.load(url)
        await check("page")
        await settle(.seconds(15)) { heard("guard", "chrome") != nil }
        tabs.close(page)
        await settle(.seconds(60)) { context.spiValue(forKey: "_backgroundWebView") == nil }
        let unloaded = context.spiValue(forKey: "_backgroundWebView") == nil
        _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "background.wake"], for: context)
        await settle(.seconds(15)) { heard("restart", "chrome") != nil }
        let (first, again) = (heard("guard", "chrome") ?? "no report", heard("restart", "chrome") ?? "no report")
        record("offscreen: a worker restarted while the document is open finds it, so \"getContexts, else create\" runs clean",
            unloaded && first == "created hi" && again == "kept hi", "\(first), unloaded \(unloaded), \(again)")
    }
}
#endif
