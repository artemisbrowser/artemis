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
    /// artemisbrowser.app's marker reaches only frames of that exact origin and says only the version;
    /// the Home icon unlocks only from a verified main-frame commit there, never from page JS or a lookalike
    static func testHomeEgg(manager: TabManager) async {
        let wasUnlocked = HomeEgg.isUnlocked
        UserDefaults.standard.set(false, forKey: HomeEgg.unlockedKey)
        defer { UserDefaults.standard.set(wasUnlocked, forKey: HomeEgg.unlockedKey) }

        let ours = ["https://artemisbrowser.app/", "https://www.artemisbrowser.app/download?x=1#y", "https://artemisbrowser.app:443/"]
        let lookalikes = [
            "http://artemisbrowser.app/", "https://artemisbrowser.app.evil.example/", "https://evil.example/artemisbrowser.app",
            "https://artemisbrowser.app@evil.example/", "https://user@artemisbrowser.app/", "https://artemisbrowser.app./",
            "https://xn--rtemisbrowser-z7b.app/", "https://sub.artemisbrowser.app/", "https://artemisbrowser.app:8443/",
            "https://wwww.artemisbrowser.app/", "data:text/html,artemisbrowser.app", "blob:https://artemisbrowser.app/0f0e",
            "file:///artemisbrowser.app/index.html", "about:blank",
        ]
        let missed = ours.filter { !HomeEgg.unlocks(URL(string: $0), isSecure: true, isPrivate: false) }
        record("home egg: a secure non-incognito commit at either host unlocks", missed.isEmpty, "missed \(missed)")
        let leaked = lookalikes.filter { HomeEgg.unlocks(URL(string: $0), isSecure: true, isPrivate: false) }
        record("home egg: no lookalike, other scheme, port, userinfo or trailing-dot host unlocks", leaked.isEmpty, "unlocked \(leaked)")
        let home = URL(string: "https://artemisbrowser.app/")!
        record(
            "home egg: incognito, or a connection a certificate exception opened, doesn't unlock",
            !HomeEgg.unlocks(home, isSecure: true, isPrivate: true) && !HomeEgg.unlocks(home, isSecure: false, isPrivate: false))
        record(
            "home egg: the marker carries the short version and nothing else about the build",
            !HomeEgg.version.isEmpty && HomeEgg.version.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") },
            HomeEgg.version)

        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        func load(_ base: String, _ body: String = "") async -> [String: Any] {
            let url = URL(string: base)!
            let html = """
                <html><head><script>window.__seen = JSON.stringify(Object.assign({}, document.documentElement.dataset));
                window.__frames = []; addEventListener("message", e => __frames.push(e.data));</script></head><body>\(body)</body></html>
                """
            tab.webView.loadHTMLString(html, baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            try? await Task.sleep(for: .milliseconds(300))
            let probe = """
                JSON.stringify({ seen: window.__seen, now: JSON.stringify(Object.assign({}, document.documentElement.dataset)),
                  globals: Object.getOwnPropertyNames(window).filter(k => /artemis/i.test(k)), frames: window.__frames })
                """
            let json = (try? await tab.webView.evaluateJavaScript(probe)) as? String ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        }
        let reporter = "<script>parent.postMessage(JSON.stringify(Object.assign({}, document.documentElement.dataset)), '*')</script>"
        let frames = """
            <iframe sandbox="allow-scripts" srcdoc="\(reporter.replacingOccurrences(of: "'", with: "&#39;"))"></iframe>
            """
        let marker = "{\"artemis\":\"\(HomeEgg.version)\"}"
        let page = await load("https://artemisbrowser.app/", frames)
        await settle { await (try? tab.webView.evaluateJavaScript("window.__frames.length")) as? Int == 1 }
        let framed = (try? await tab.webView.evaluateJavaScript("window.__frames")) as? [String] ?? []
        record(
            "home egg: our page's root carries the version before its own first script runs",
            page["seen"] as? String == marker && page["now"] as? String == marker, "\(page)")
        record(
            "home egg: a frame of another origin on our page gets nothing",
            framed == ["{}"], "\(framed)")
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "home egg: a commit at our URL with no TLS behind it (loadHTMLString) doesn't unlock",
            !HomeEgg.isUnlocked)

        var marked: [String] = [], baseline: [String]?
        for base in ["https://artemisbrowser.app.evil.example/", "http://artemisbrowser.app/", "https://artemisbrowser.app:8443/",
                     "https://xn--rtemisbrowser-z7b.app/", "https://sub.artemisbrowser.app/"]
        {
            let other = await load(base)
            baseline = baseline ?? other["globals"] as? [String]
            if other["seen"] as? String != "{}" || other["now"] as? String != "{}" { marked.append("\(base) \(other)") }
        }
        record("home egg: no other origin, lookalike or port gets the marker", marked.isEmpty, marked.joined(separator: "; "))
        let ownGlobals = (page["globals"] as? [String])?.sorted()
        record(
            "home egg: our page world gets no global beyond what every page has, only the attribute",
            ownGlobals != nil && ownGlobals == baseline?.sorted(), "\(ownGlobals ?? []) vs \(baseline ?? [])")

        let iconScripts = { SharedWebContent.all.map { $0.userScripts.filter { $0.source.contains("artemisIcon") }.count } }
        let before = iconScripts()
        HomeEgg.unlock()
        HomeEgg.unlock()
        let added = zip(iconScripts(), before).map { $0 - $1 }
        record(
            "home egg: unlocking twice sets the flag and adds the icon attribute once to each controller",
            HomeEgg.isUnlocked && !AppIconChoice.home.isLocked && !added.isEmpty && added.allSatisfy { $0 == 1 },
            "\(added)")
        let after = await load("https://www.artemisbrowser.app/")
        let other = await load("https://artemisbrowser.app.evil.example/")
        record(
            "home egg: once unlocked, our pages say so and others still see nothing",
            after["seen"] as? String == "{\"artemis\":\"\(HomeEgg.version)\",\"artemisIcon\":\"unlocked\"}" && other["seen"] as? String == "{}",
            "\(after["seen"] ?? "nil") / \(other["seen"] ?? "nil")")
    }
}
#endif
