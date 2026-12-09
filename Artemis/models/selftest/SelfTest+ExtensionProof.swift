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
    /// the public compatibility proof: uBlock Origin Lite stops a listed request a local page makes, and
    /// Dark Reader repaints a light local page. both install from the Chrome Web Store
    static func testExtensionProof() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("proof: a browser window", false) }
        guard let server = LiveLoopback(reply: { path, _ in
            let script = path.contains(".js")
            let run = path.split(separator: "=").last.map(String.init) ?? ""
            let body = Data((script ? "" : """
                <!doctype html><meta charset="utf-8"><title>Proof</title><style>body { background: #fff; color: #111 }</style>
                <p>A light page.</p>
                <script src="/plain.js?run=\(run)"></script><script src="/pogoadkit.js?run=\(run)"></script>
                """).utf8)
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/\(script ? "javascript" : "html")\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }) else { return record("proof: a local page server", false) }
        defer { server.close() }
        let kept = Set(tabs.allTabs.map(\.id))
        let tab = tabs.newTab(url: URL(string: "about:blank"), select: true)
        defer { tabs.close(tab) }
        // an extension's welcome tab must not outlive the test
        let strays = { for other in tabs.allTabs where other.id != tab.id && !kept.contains(other.id) { tabs.close(other) } }
        // loads the page as run `n`: whether its plain script and its listed one reached the server
        let visit = { (n: Int) async -> (plain: Bool, listed: Bool) in
            tab.load(URL(string: "http://127.0.0.1:\(server.port)/?run=\(n)")!)
            let asked = { (name: String) in server.heads.contains { $0.hasPrefix("GET /\(name).js?run=\(n) ") } }
            await settle(.seconds(10)) { asked("plain") && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(500))
            return (asked("plain"), asked("pogoadkit"))
        }

        // the built-in blocker's lists hold the same script: off, so only the extension can block it
        let native = ContentBlocker.shared
        let wasEnabled = native.isEnabled, wereOn = ContentBlocker.catalog.filter(native.isOn)
        native.isEnabled = false
        for list in wereOn { native.setList(list, enabled: false) }
        try? await Task.sleep(for: .milliseconds(100))
        await native.waitForIdle()
        defer {
            native.isEnabled = wasEnabled
            for list in wereOn { native.setList(list, enabled: true) }
        }
        guard !native.isActive, native.ruleCount == 0 else {
            return record("proof: the built-in blocker is off for the proof pages", false, native.statusLine)
        }
        record("proof: the built-in blocker is off for the proof pages", true)

        let key = "blockerProfilesV1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let open = await visit(0)
        record("proof: with no blocker, a local page's listed script loads", open.plain && open.listed,
            "plain \(open.plain), listed \(open.listed)")
        await manager.preinstallBlocker()
        if let blocker = manager.installed.first(where: { $0.id == ExtensionManager.blockerID }) {
            var seen = open
            for n in 1...120 {
                seen = await visit(n)
                if seen.plain && !seen.listed { break }
                try? await Task.sleep(for: .seconds(1))
            }
            record("proof: uBlock Origin Lite blocks a listed script on a local page, and the plain one beside it loads",
                seen.plain && !seen.listed && !native.isActive, "\(blocker.version ?? "no version"): plain \(seen.plain), listed \(seen.listed)")
            manager.remove(blocker)
        } else { record("proof: uBlock Origin Lite installs from the store", false) }

        // [red + green + blue of the body's background, Dark Reader's style elements, its scheme mark]
        let paint = { () async -> [Any] in
            let text = (try? await tab.webView.evaluateJavaScript("""
                JSON.stringify([getComputedStyle(document.body).backgroundColor.match(/[\\d.]+/g).slice(0, 3).reduce((a, b) => a + +b, 0),
                    document.querySelectorAll("style.darkreader").length, document.documentElement.dataset.darkreaderScheme || ""])
                """) as? String) ?? "[]"
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any]) ?? []
        }
        let dark = { (state: [Any]) in (state.first as? Double ?? 765) < 150 && (state.dropFirst().first as? Int ?? 0) > 0 }
        _ = await visit(200)
        let light = await paint()
        do {
            let reader = try await manager.installFromStore(
                pageURL: URL(string: "https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh")!)
            manager.setEnabled(reader, true, in: Profile.defaultID)
            var state = light
            for n in 201...260 {
                _ = await visit(n)
                await settle(.seconds(2)) {
                    state = await paint()
                    return dark(state)
                }
                if dark(state) { break }
            }
            record("proof: Dark Reader darkens a light local page and leaves its style element in it",
                light.first as? Double == 765 && !dark(light) && dark(state), "\(reader.version ?? "no version"): \(light) then \(state)")
            manager.remove(reader)
        } catch { record("proof: Dark Reader installs from the store", false, error.localizedDescription) }
        strays()
    }
}
#endif
