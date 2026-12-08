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
    /// a frame's document reaches webRequest as a sub_frame: a blocker that swaps the tab for its
    /// "page blocked" page on a main_frame must not do it for a frame
    static func testExtensionFrameRequests() async {
        let manager = ExtensionManager.shared
        guard let tabs = manager.tabManager else { return record("frame requests: a browser window", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-frame-requests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 2, "name": "Artemis Frame Request Probe", "version": "1.0",
                 "permissions": ["<all_urls>", "webRequest", "webRequestBlocking"],
                 "background": {"scripts": ["background.js"], "persistent": true}}
                """,
            "background.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                api.webRequest.onBeforeRequest.addListener((details) => {
                  if (!/[?]frameprobe/.test(details.url)) return;
                  api.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "frames",
                    url: details.url, type: details.type, frameId: details.frameId, parentFrameId: details.parentFrameId });
                }, { urls: ["<all_urls>"], types: ["main_frame", "sub_frame"] });
                """,
        ]
        for (name, text) in files {
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("frame requests: the probe extension installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(2))
        let top = "https://example.com/?frameprobe", inner = "https://example.org/?frameprobe"
        let tab = tabs.newTab(url: URL(string: top), select: true)
        for _ in 0..<100 where tab.webView.url?.absoluteString != top || tab.webView.isLoading {
            try? await Task.sleep(for: .milliseconds(100))
        }
        _ = try? await tab.webView.evaluateJavaScript(
            "const frame = document.createElement('iframe'); frame.src = '\(inner)'; document.body.append(frame); 0")
        let report = { (url: String) in
            ExtensionProxyBridge.shared.probeReports.last { $0["where"] as? String == "frames" && $0["url"] as? String == url }
        }
        for _ in 0..<100 where report(inner) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let describe = { (url: String) in
            report(url).map { "\($0["type"] ?? "nil") frame \($0["frameId"] ?? "nil") parent \($0["parentFrameId"] ?? "nil")" } ?? "none"
        }
        record("frame requests: a tab's own document is a main_frame in frame 0",
            report(top)?["type"] as? String == "main_frame" && report(top)?["frameId"] as? Int == 0, describe(top))
        record("frame requests: a frame's document is a sub_frame",
            report(inner)?["type"] as? String == "sub_frame" && report(inner)?["frameId"] as? Int != 0, describe(inner))
        tabs.close(tab)
        manager.remove(ext)
    }
}
#endif
