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
    /// uBlock's "page blocked" screen: `tabs.update` sends a tab showing a site to the
    /// extension's own page, under each origin an install can give it
    static func testExtensionPageInTab() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("extension page: a browser window", false) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-page-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("ext", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // uBlock's manifest: the blocked page is not among its web-accessible resources
        try? #"""
        {"manifest_version": 2, "name": "Artemis Page Probe", "version": "1.0",
         "background": {"scripts": ["bg.js"]}, "permissions": ["tabs", "https://example.com/*"],
         "web_accessible_resources": ["/web_accessible_resources/*"]}
        """#.write(
            to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? #"""
        const api = globalThis.browser ?? globalThis.chrome;
        api.tabs.onUpdated.addListener((id, change, tab) => {
          if (!(tab.url || "").startsWith("https://example.com/")) return;
          const details = encodeURIComponent(JSON.stringify({ url: tab.url, to: "" }));
          api.tabs.update(id, { url: api.runtime.getURL("page.html?details=" + details) });
        });
        """#.write(to: folder.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try? "<html><body>blocked</body></html>".write(
            to: folder.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        let xpi = root.appendingPathComponent("probe.xpi")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-q", xpi.path, "manifest.json", "bg.js", "page.html"]
        try? zip.run()
        zip.waitUntilExit()

        for (kind, source) in [("folder", folder), ("xpi", xpi)] {
            let name = "extension page: tabs.update takes a tab showing a site to the page of an extension from a \(kind)"
            guard let ext = try? await manager.installFromDisk(source) else {
                record(name, false, "install failed")
                continue
            }
            manager.setEnabled(ext, true, in: Profile.defaultID)
            for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let context = ext.contexts[Profile.defaultID] else {
                record(name, false, "no context")
                manager.remove(ext)
                continue
            }
            let tab = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
            tab.load(URL(string: "https://example.com/")!)
            let onPage = {
                tab.webView.url?.scheme == context.baseURL.scheme && tab.webView.url?.path() == "/page.html"
                    && !tab.webView.isLoading
            }
            for _ in 0..<80 where !onPage() && tab.loadError == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            record(
                name, onPage() && tab.loadError == nil,
                "url \(tab.webView.url?.absoluteString ?? "nil"), error \(tab.loadError ?? "nil")")

            // uBlock's Proceed: the extension's page itself navigates to a site
            let leaving = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
            leaving.load(URL(string: "https://example.com/")!)
            for _ in 0..<80 where leaving.webView.url?.path() != "/page.html" || leaving.webView.isLoading {
                try? await Task.sleep(for: .milliseconds(100))
            }
            _ = try? await leaving.webView.evaluateJavaScript("location.href = 'https://example.org/'")
            let left = { leaving.webView.url?.host() == "example.org" && !leaving.webView.isLoading }
            for _ in 0..<80 where !left() && leaving.loadError == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let leftInBrowserView =
                leaving.webView.configuration.userContentController
                === SharedWebContent.userContentController(for: Profile.defaultID)
            record(
                "extension page: a site the \(kind) extension's page goes to loads in a browser web view",
                left() && leaving.loadError == nil && leftInBrowserView,
                "url \(leaving.webView.url?.absoluteString ?? "nil"), browser view \(leftInBrowserView)")
            tabs.close(leaving)
            tabs.focus(tab)

            manager.setEnabled(ext, false, in: Profile.defaultID)
            let fresh = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
            fresh.load(URL(string: "https://example.com/")!)
            for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(100)) }
            for _ in 0..<60 where fresh.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            record(
                "extension page: a \(kind) extension turned off sends no tab to its page",
                fresh.webView.url?.host() == "example.com" && fresh.loadError == nil,
                "url \(fresh.webView.url?.absoluteString ?? "nil"), error \(fresh.loadError ?? "nil")")
            tabs.close(fresh)
            tabs.focus(tab)
            tab.reload()
            let onSite = { tab.webView.url?.host() == "example.com" && !tab.webView.isLoading }
            for _ in 0..<80 where !onSite() && tab.loadError == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // long enough for a still-running background page to send the tab back
            try? await Task.sleep(for: .seconds(1))
            let browserView =
                tab.webView.configuration.userContentController
                === SharedWebContent.userContentController(for: Profile.defaultID)
            record(
                "extension page: with the \(kind) extension off, reloading its page returns the tab to the site",
                onSite() && tab.loadError == nil && browserView,
                "url \(tab.webView.url?.absoluteString ?? "nil"), error \(tab.loadError ?? "nil"), browser view \(browserView)")
            tabs.close(tab)
            manager.remove(ext)
        }

        // Zotero's translate host: an offscreen page frames its sandbox page, which evals translators
        let sandboxed = root.appendingPathComponent("sandboxed", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: sandboxed.appendingPathComponent("sb"), withIntermediateDirectories: true)
        for (file, text) in [
            ("manifest.json", #"""
                {"manifest_version": 3, "name": "Artemis Sandbox Probe", "version": "1.0",
                 "background": {"service_worker": "bg.js"}, "sandbox": {"pages": ["sb/eval.html"]},
                 "content_security_policy": {"extension_pages": "script-src 'self'; object-src 'self'"}}
                """#),
            ("bg.js", #"""
                chrome.runtime.onMessage.addListener((m, s, reply) => {
                  try { eval("1"); reply("evaluated"); } catch (e) { reply("refused"); }
                });
                """#),
            ("page.html", #"""
                <html><head><meta http-equiv="Content-Security-Policy" content="default-src 'self'">
                <script src="page.js"></script></head></html>
                """#),
            ("page.js", #"""
                let own; try { own = eval("'evaluated'"); } catch (e) { own = "refused"; }
                chrome.runtime.sendMessage("eval?").then((worker) => {
                  addEventListener("message", (e) => { document.title = [own, worker, e.data].join(" "); });
                  const frame = document.createElement("iframe");
                  frame.setAttribute("sandbox", "allow-scripts");
                  frame.setAttribute("src", chrome.runtime.getURL("sb/eval.html?role=detect#nonce"));
                  document.documentElement.append(frame);
                });
                """#),
            ("sb/eval.html", #"<html><head><script src="eval.js"></script></head></html>"#),
            ("sb/eval.js", #"parent.postMessage([eval("'evaluated'"), location.search + location.hash, typeof chrome].join(" "), "*");"#),
        ] {
            try? text.write(to: sandboxed.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let sandboxName = "extension page: only a manifest sandbox page may eval, framed with its search and hash and no extension API"
        guard let ext = try? await manager.installFromDisk(sandboxed) else { return record(sandboxName, false, "install failed") }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let context = ext.contexts[Profile.defaultID] else {
            manager.remove(ext)
            return record(sandboxName, false, "no context")
        }
        // a popup or background page is made from the context's plain configuration, not pageConfiguration
        for (configuration, kind) in [(context.pageConfiguration, "tab"), (context.webViewConfiguration, "popup")] {
            let tab = tabs.newTab(url: context.baseURL.appendingPathComponent("page.html"), configuration: configuration)
            for _ in 0..<80 where tab.webView.title?.contains(" ") != true { try? await Task.sleep(for: .milliseconds(100)) }
            let title = tab.webView.title ?? "nil"
            record(sandboxName + " (\(kind))", title == "refused refused evaluated ?role=detect#nonce undefined", title)
            tabs.close(tab)
        }
        manager.remove(ext)
    }
}
#endif
