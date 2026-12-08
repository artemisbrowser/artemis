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
    /// a worker background and its offscreen page reach each other the way ScriptCat's GM_xmlhttpRequest
    /// does: the page through `navigator.serviceWorker`, the worker through `clients.matchAll`
    static func testWorkerClientsProbe() async {
        let manager = ExtensionManager.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-workerclients-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Worker Clients Probe", "version": "1.0",
            "background": ["service_worker": "bg.js"], "permissions": ["offscreen", "alarms"],
        ]).write(to: root.appendingPathComponent("manifest.json"))
        let background = #"""
        const api = globalThis.browser ?? globalThis.chrome;
        const report = { artemisCompat: "probe.report", where: "workerclients", heard: "none", found: "none", direct: "none", alarm: "none", port: "none" };
        let sent = false;
        const send = () => { if (!sent) { sent = true; api.runtime.sendNativeMessage("app.artemis.compat", report); } };
        const done = () => { if (report.direct === "yes" && report.port === "echoed") send(); };
        self.addEventListener("message", async (e) => {
          if (e.data === "port") e.ports[0].postMessage({ viaPort: 1 });
          if (e.data.portEcho) { report.port = "echoed"; done(); }
          if (e.data.hello) { report.heard = e.data.hello; e.source.postMessage({ pong: 1 }); }
          if (e.data.ponged) {
            const found = await self.clients.matchAll({ includeUncontrolled: true, type: "window" });
            report.found = found.map((c) => new URL(c.url).pathname).join(",");
            const page = found.find((c) => c.url === api.runtime.getURL("off.html"));
            if (page) page.postMessage({ direct: 1 }); else send();
          }
          if (e.data.directed) { report.direct = "yes"; done(); }
        });
        api.offscreen.createDocument({ url: "off.html", reasons: ["DOM_PARSER"], justification: "self-test" });
        try {
          api.alarms.create("probe", { delayInMinutes: 1 }, () => api.alarms.get("probe").then((a) => { report.alarm = a ? "created" : "missing"; }));
          report.promised = typeof (api.alarms.create("promised", { delayInMinutes: 1 }) || {}).then;
          report.spread = typeof ({ ...chrome.alarms }.onAlarm || {}).addListener;
          chrome.runtime.connectNative("com.example.missing").onDisconnect.addListener(() => {
            report.native = String(chrome.runtime.lastError && chrome.runtime.lastError.message);
          });
        } catch (e) { report.alarm = "threw"; }
        setTimeout(send, 5000);
        """#
        let offscreen = #"""
        const sw = navigator.serviceWorker;
        sw.addEventListener("message", (e) => {
          if (e.data.pong) e.source.postMessage({ ponged: 1 });
          if (e.data.direct) sw.controller.postMessage({ directed: 1 });
        });
        const channel = new MessageChannel();
        channel.port1.onmessage = (e) => { if (e.data.viaPort) sw.controller.postMessage({ portEcho: 1 }); };
        sw.ready.then((r) => r.active.postMessage("port", [channel.port2]));
        (sw.controller ? Promise.resolve(sw.controller) : sw.ready.then((r) => r.active))
          .then((worker) => worker.postMessage({ hello: location.pathname }));
        """#
        try? background.write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? offscreen.write(to: root.appendingPathComponent("off.js"), atomically: true, encoding: .utf8)
        try? "<html><head><script src=\"off.js\"></script></head><body></body></html>".write(
            to: root.appendingPathComponent("off.html"), atomically: true, encoding: .utf8)
        do {
            let ext = try await manager.installFromDisk(root)
            defer { manager.remove(ext) }
            manager.setEnabled(ext, true)
            let report = { ExtensionProxyBridge.shared.probeReports.first { $0["where"] as? String == "workerclients" } }
            for _ in 0..<100 where report() == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let value = { (key: String) in report()?[key].map { "\($0)" } ?? "nil" }
            record("bridge: a worker background and its offscreen page exchange postMessage both ways",
                value("heard") == "/off.html" && value("found") == "/off.html" && value("direct") == "yes",
                "heard \(value("heard")), found \(value("found")), direct \(value("direct"))")
            record("bridge: a MessagePort posted to the worker carries messages both ways, as Zotero's offscreen page needs",
                value("port") == "echoed", value("port"))
            record("bridge: alarms.create calls back after the alarm info, as in Chrome",
                value("alarm") == "created", value("alarm"))
            record("bridge: alarms.create without a callback returns a promise, as in Chrome",
                value("promised") == "function", value("promised"))
            record("bridge: a namespace's members spread into a plain object, as Chrome's do",
                value("spread") == "function", value("spread"))
            record("bridge: a port to a missing native host disconnects with Chrome's runtime.lastError",
                value("native") == "Specified native messaging host not found.", value("native"))
        } catch {
            record("bridge: worker clients probe installs", false, error.localizedDescription)
        }
    }
}
#endif
