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
    /// what Chrome and Firefox tell an extension's views and the pages it names: `tabs.getCurrent`
    /// has a tab only in a page shown in one, and a web page has `browser.runtime` only where an
    /// extension is externally connectable
    static func testExtensionViews() async {
        let gate = { (pattern: String, url: String) -> Bool in
            guard let parts = URLComponents(string: url) else { return false }
            let js = JSContext()!
            js.evaluateScript(
                "location = { protocol: '\(parts.scheme ?? ""):', host: '\(parts.host ?? "")', pathname: '\(parts.path)', search: '' };")
            return js.evaluateScript(PageNamespaceGate.anyMatch([pattern])).toBool()
        }
        record(
            "extension views: externally connectable patterns match as Chrome's do",
            gate("https://*.proton.me/*", "https://account.proton.me/pass") && gate("*://proton.me/*", "http://proton.me/")
                && !gate("https://*.proton.me/*", "https://notproton.me/") && !gate("https://a.com/b*", "https://a.com/c")
                && gate("<all_urls>", "https://a.com/") && !gate("*.proton.me", "https://proton.me/")
                && !gate("https://*.a.com/b", "https://c.com/.a.com/b"))

        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("extension views: a browser window", false) }
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-safari-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let appex = app.appendingPathComponent("Contents/PlugIns/Probe.appex/Contents", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: appex.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        (["NSExtension": ["NSExtensionPointIdentifier": "com.apple.Safari.web-extension"]] as NSDictionary)
            .write(to: appex.appendingPathComponent("Info.plist"), atomically: true)
        try? #"{"manifest_version": 3, "name": "Artemis Safari Probe", "version": "1.0"}"#.write(
            to: appex.appendingPathComponent("Resources/manifest.json"), atomically: true, encoding: .utf8)
        let fromSafari = try? await manager.installFromDisk(app)
        record(
            "extension views: a Safari extension's app installs the web extension inside it",
            fromSafari?.name == "Artemis Safari Probe", fromSafari?.name ?? "install failed")
        if let fromSafari { manager.remove(fromSafari) }
        let plain = app.deletingLastPathComponent().appendingPathComponent("selftest-plain-\(UUID().uuidString).app")
        try? FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        let refused = try? await manager.installFromDisk(plain)
        record("extension views: an app with no Safari web extension is refused", refused == nil)
        if let refused { manager.remove(refused) }

        // what `script` evaluates to in a web page whose body is `body`
        let inPage = { (body: String, script: String) async -> String in
            let tab = tabs.newTab(url: nil, select: true)
            let mark = UUID().uuidString
            tab.webView.loadHTMLString(
                "<html><head><title>\(mark)</title></head><body>\(body)</body></html>",
                baseURL: URL(string: "https://views.selftest.example/"))
            let ready = "document.title === '\(mark)' && document.readyState === 'complete'"
            for _ in 0..<80 where (try? await tab.webView.evaluateJavaScript(ready) as? Bool) != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let value = try? await tab.webView.evaluateJavaScript(script) as? String
            tabs.close(tab)
            return value ?? "nil"
        }
        if manager.installed.contains(where: { $0.contexts[Profile.defaultID]?.isLoaded == true }) {
            note("extension views: skipped the no-extension page — the profile already runs one")
        } else {
            let bare = await inPage("", "String(globalThis.browser) + ' ' + typeof (globalThis.browser && browser.runtime)")
            record(
                "extension views: with no extension running, a page has WebKit's own `browser`, as in Safari",
                bare == "[object WebPageNamespace] object", bare)
        }
        let hider = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-hider-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: hider) }
        try? FileManager.default.createDirectory(at: hider, withIntermediateDirectories: true)
        // Proton Pass for Firefox: not externally connectable, with a main-world script on every page
        try? #"""
        {"manifest_version": 3, "name": "Artemis Hider Probe", "version": "1.0", "host_permissions": ["<all_urls>"],
         "content_scripts": [{"matches": ["<all_urls>"], "js": ["main.js"], "world": "MAIN", "run_at": "document_start"}]}
        """#.write(to: hider.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "window.__hiderRan = 1;".write(
            to: hider.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        if let ext = try? await manager.installFromDisk(hider) {
            manager.setEnabled(ext, true, in: Profile.defaultID)
            for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let plain = await inPage(
                "", "window.__hiderRan !== 1 ? 'no main-world script' : typeof (globalThis.browser && browser.runtime)")
            record(
                "extension views: a page has no `browser.runtime` beside an extension it can't connect to", plain == "undefined",
                plain)
            let own = [
                "var": "var browser = 'page';", "let": "let browser = 'page';", "const": "const browser = 'page';",
                "function": "function browser() { return 'page'; }", "window.browser": "window.browser = 'page';",
            ]
            for (form, declaration) in own.sorted(by: { $0.key < $1.key }) {
                let value = await inPage(
                    "<script>onerror = (m) => { window.err = m; };</script><script>\(declaration) window.ok = 1;</script>",
                    "window.ok !== 1 ? 'script died: ' + window.err : typeof browser === 'function' ? browser() : String(browser)")
                record("extension views: a page's own `\(form)` browser is the one it reads", value == "page", value)
            }
            manager.remove(ext)
        } else {
            record("extension views: the hider probe installs", false)
        }

        let runtime = "typeof (globalThis.browser && browser.runtime)"
        let report = { (view: String) in
            """
            const api = globalThis.browser ?? globalThis.chrome;
            api.tabs.getCurrent().then((tab) => api.storage.local.set({ \(view): tab ? "tab" : "none" }));
            """
        }
        let manifests = [
            "manifest 2": #""manifest_version": 2, "background": {"scripts": ["background.js"]}, "browser_action": {"default_popup": "popup.html"}"#,
            "manifest 3": #""manifest_version": 3, "background": {"service_worker": "background.js"}, "action": {"default_popup": "popup.html"}"#,
        ]
        for (kind, keys) in manifests.sorted(by: { $0.key < $1.key }) {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("selftest-views-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? """
            {"name": "Artemis Views Probe", "version": "1.0", "permissions": ["tabs", "storage"],
             "externally_connectable": {"matches": ["https://example.com/*"]}, \(keys)}
            """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
            for view in ["background", "popup", "page"] {
                try? report(view).write(
                    to: folder.appendingPathComponent("\(view).js"), atomically: true, encoding: .utf8)
                try? "<html><body><script src=\"\(view).js\"></script></body></html>".write(
                    to: folder.appendingPathComponent("\(view).html"), atomically: true, encoding: .utf8)
            }
            let name = "extension views: tabs.getCurrent has a tab only in a page shown in one (\(kind))"
            guard let ext = try? await manager.installFromDisk(folder) else {
                record(name, false, "install failed")
                continue
            }
            let unloaded = manager.action(for: ext)
            record(
                "extension views: an extension that isn't loaded has an action popup and no popup web view (\(kind))",
                unloaded?.presentsPopup == true && unloaded?.webExtensionContext?.isLoaded == false
                    && unloaded?.loadedPopupWebView == nil,
                "presents \(unloaded?.presentsPopup ?? false), loaded \(unloaded?.webExtensionContext?.isLoaded ?? true)")
            manager.setEnabled(ext, true, in: Profile.defaultID)
            for _ in 0..<50 where ext.contexts[Profile.defaultID]?.isLoaded != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let context = ext.contexts[Profile.defaultID] else {
                record(name, false, "no context")
                manager.remove(ext)
                continue
            }
            let site = tabs.newTab(url: URL(string: "https://example.com/"), select: true)
            site.load(URL(string: "https://example.com/")!)
            for _ in 0..<80 where site.webView.isLoading || site.webView.url?.host() != "example.com" {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let named = try? await site.webView.evaluateJavaScript(runtime) as? String
            site.load(URL(string: "https://example.org/")!)
            for _ in 0..<80 where site.webView.isLoading || site.webView.url?.host() != "example.org" {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let unnamed = try? await site.webView.evaluateJavaScript(runtime) as? String
            record(
                "extension views: a web page has `browser.runtime` only where an extension is externally connectable (\(kind))",
                named == "object" && unnamed == "undefined", "named \(named ?? "nil"), unnamed \(unnamed ?? "nil")")

            let popup = manager.action(for: ext)?.loadedPopupWebView
            let page = tabs.newTab(
                url: context.baseURL.appendingPathComponent("page.html"),
                configuration: context.webViewConfiguration, select: true)
            page.load(context.baseURL.appendingPathComponent("page.html"))
            var seen: [String: String] = [:]
            for _ in 0..<80 where seen.count < 3 {
                try? await Task.sleep(for: .milliseconds(100))
                let stored = try? await popup?.callAsyncJavaScript(
                    "return await (globalThis.browser ?? globalThis.chrome).storage.local.get(null)",
                    contentWorld: .page)
                seen = stored as? [String: String] ?? seen
            }
            record(
                name, seen == ["background": "none", "popup": "none", "page": "tab"],
                "\(seen.sorted { $0.key < $1.key })")
            tabs.close(page)
            tabs.close(site)
            manager.remove(ext)
        }
    }
}
#endif
