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
            "permissions": ["offscreen", "storage", "clipboardWrite", "identity", "sidePanel", "favicon"],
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
            let opened = await ExtensionAPIBridge.shared.handle(["artemisCompat": "sidePanel.open"], for: ext.context)
            let browser = BrowserWindows.shared.browserScope.flatMap(BrowserWindows.shared.window(of:))
            let isPanel = { (window: NSWindow) in window is NSPanel && window.title == ext.name }
            let attached = browser?.childWindows?.contains(where: isPanel) == true
                && stray.childWindows?.contains(where: isPanel) != true
            _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "sidePanel.close"], for: ext.context)
            stray.close()
            record("bridge: a side panel attaches to the browser window, not the key one",
                opened?["ok"] as? Bool == true && attached, opened.map { "\($0)" } ?? "nil")
        } catch {
            record("bridge: probe extension installs", false, error.localizedDescription)
        }
    }
}
#endif
