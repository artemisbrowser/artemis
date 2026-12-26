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
    static func testExtensionPopup() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("extension popup: a browser window", false) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-popup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "manifest.json": """
                {"manifest_version": 3, "name": "Artemis Popup Probe", "version": "1.0",
                 "permissions": ["scripting", "activeTab", "declarativeNetRequest", "offscreen"], "host_permissions": ["<all_urls>"],
                 "action": {"default_popup": "popup.html"},
                 "web_accessible_resources": [{"resources": ["frame.html", "offscreen.html"], "matches": ["<all_urls>"]}]}
                """,
            "frame.html": #"<!doctype html><script src="frame.js"></script>"#,
            // uBlock Origin Lite's i18n.js: `browser` when it is an object, else `chrome`
            "frame.js": """
                const api = self.browser instanceof Object ? self.browser : self.chrome;
                parent.postMessage("framed " + typeof (api.i18n && api.i18n.getMessage), "*");
                """,
            "offscreen.html": #"<!doctype html><script src="offscreen.js"></script>"#,
            "offscreen.js": """
                (async () => {
                  const found = [typeof chrome.offscreen, typeof globalThis.browser?.offscreen].join("/");
                  const made = chrome.offscreen ? await Promise.race([
                    chrome.offscreen.createDocument({ url: "popup.html", reasons: ["DOM_PARSER"], justification: "self-test" })
                      .then(() => " made one", (e) => " refused: " + e.message),
                    new Promise((resolve) => setTimeout(() => resolve(" no answer"), 3000))]) : "";
                  parent.postMessage(found + made, "*");
                })();
                """,
            "popup.html": #"<!doctype html><body style="margin:0"><div id="box" style="width:180px;height:120px"></div><script src="popup.js"></script>"#,
            // uBlock Origin Lite's zapper: inject into the active tab, then close at once
            "popup.js": """
                const api = globalThis.browser ?? globalThis.chrome;
                window.grow = () => { box.style.cssText = "width:420px;height:300px"; };
                // Secure Shell's connect dialog: an empty window the opener then points somewhere
                window.steer = (url) => { const w = window.open(undefined, ""); w.opener = null; w.location = url; };
                window.zap = async () => {
                  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
                  api.scripting.executeScript({ target: { tabId: tab.id }, func: () => { document.documentElement.dataset.zapped = "1"; } });
                  self.close();
                };
                """,
        ]
        for (name, body) in files {
            try? body.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        guard let ext = try? await manager.installFromDisk(folder) else {
            return record("extension popup: the probe installs", false)
        }
        defer { manager.remove(ext) }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let site = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
        defer { tabs.close(site) }
        for _ in 0..<80 where site.webView.isLoading || site.webView.url?.host() != "example.com" {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let framed = { (file: String) in
            try? await site.webView.callAsyncJavaScript(
                """
                const heard = new Promise((resolve) => addEventListener("message", (e) => resolve(e.data), { once: true }));
                const frame = document.createElement("iframe");
                frame.src = url;
                document.body.append(frame);
                return await Promise.race([heard, new Promise((resolve) => setTimeout(() => resolve("silent"), 5000))]);
                """, arguments: ["url": ext.context.baseURL.appendingPathComponent(file).absoluteString],
                contentWorld: .page) as? String
        }
        let api = await framed("frame.html")
        record(
            "extension popup: its own page framed in a site (uBOL's zapper) has the extension's API, and the site lives",
            api == "framed function", api ?? "nil")
        let offscreen = await framed("offscreen.html")
        record(
            "extension popup: and no chrome.offscreen there, where WebKit kills the site for calling it",
            offscreen == "undefined/undefined", offscreen ?? "nil")
        guard let action = manager.action(for: ext), action.presentsPopup else {
            return record("extension popup: the probe has a popup", false)
        }
        var closed = false
        let hosting = NSHostingView(rootView: ExtensionPopupContainer(action: action, window: tabs) { closed = true })
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        defer {
            action.closePopup()
            window.orderOut(nil)
        }
        let fits = { (size: CGSize) in
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize == size
        }
        for _ in 0..<60 where !fits(CGSize(width: 180, height: 120)) { try? await Task.sleep(for: .milliseconds(100)) }
        record(
            "extension popup: the popover takes the popup page's own size", fits(CGSize(width: 180, height: 120)),
            "\(hosting.fittingSize)")
        let popup = action.loadedPopupWebView
        _ = try? await popup?.evaluateJavaScript("grow()")
        for _ in 0..<40 where !fits(CGSize(width: 420, height: 300)) { try? await Task.sleep(for: .milliseconds(100)) }
        record(
            "extension popup: and follows it when the page grows after it opened", fits(CGSize(width: 420, height: 300)),
            "\(hosting.fittingSize)")

        ext.context.userGesturePerformed(in: site)
        _ = try? await popup?.evaluateJavaScript("history.pushState({}, '', '#routed'); zap(); 0")
        var zapped: String?
        for _ in 0..<50 where zapped != "1" || !closed {
            try? await Task.sleep(for: .milliseconds(100))
            zapped = try? await site.webView.evaluateJavaScript("document.documentElement.dataset.zapped ?? ''") as? String
        }
        record("extension popup: a script it sends the page as it closes still runs there", zapped == "1", zapped ?? "nil")
        record("extension popup: its own window.close() closes the popover, after a pushState too", closed)

        action.closePopup()
        let again = NSHostingView(rootView: ExtensionPopupContainer(action: action, window: tabs) {})
        window.contentView = again
        for _ in 0..<60 where action.loadedPopupWebView?.window == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let target = ext.context.baseURL.appendingPathComponent("frame.html").absoluteString + "#steered"
        _ = try? await action.loadedPopupWebView?.evaluateJavaScript("steer(\"\(target)\"); 0")
        var steered: BrowserTab?
        for _ in 0..<50 where steered == nil {
            try? await Task.sleep(for: .milliseconds(100))
            steered = tabs.allTabs.first { $0.webView.url?.absoluteString == target }
        }
        steered.map { tabs.close($0) }
        record("extension popup: a window it opens empty then points somewhere gets there", steered != nil,
               tabs.allTabs.compactMap { $0.webView.url?.absoluteString }.suffix(3).joined(separator: " "))
    }
}
#endif
