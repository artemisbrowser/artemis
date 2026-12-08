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
    /// who a page belongs to stays readable: the pill keeps the registrable domain, a Peek names
    /// its own site, and a prompt sits only over the page that asked
    static func testUITrust(manager: TabManager) async {
        let previous = manager.selectedTabID
        // a blank selected tab would open the address bar over the window
        let shown = manager.newTab(url: URL(string: "about:blank"), select: true)
        let hidden = manager.newTab(url: URL(string: "about:blank"), select: false)
        defer {
            manager.closePeek()
            manager.close(hidden)
            manager.close(shown)
            manager.selectedTabID = previous
        }

        let lure = URL(string: "https://fin:hunter2@accounts.google.com.session-check.evil.com/login")!
        await navigate(hidden, to: lure)
        let full = UrlField.displayText(for: hidden, full: true)
        record(
            "trust: the full url drops its password and keeps the registrable domain",
            !full.contains("hunter2") && !full.contains("fin@") && full.hasSuffix("….evil.com/login"), full)
        let hovered = LinkHoverCapsule.trimmed(lure)
        record("trust: the link preview drops a link's user and password", !hovered.contains("@") && !hovered.contains("hunter2")
            && hovered.hasPrefix("accounts.google.com.session-check.evil.com"), hovered)

        // a Peek names its own page, and says when it isn't secure
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("trust: the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labels(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            let children = (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap {
                ($0 as? NSObject).map { labels(in: $0, depth: depth + 1) } ?? []
            }
            return [ax(e, "accessibilityLabel") as? String, ax(e, "accessibilityValue") as? String].compactMap { $0 } + children
        }
        func originLabel(_ host: String) async -> String? {
            var found: String?
            await settle { found = labels(in: content).first { $0.contains(host) }; return found != nil }
            return found
        }
        let insecure = URL(string: "http://peek-origin.selftest.example/")!
        manager.peek(insecure)
        guard let peek = manager.peekTab else { return record("trust: a Peek opens", false) }
        await navigate(peek, to: insecure)
        let plain = await originLabel("peek-origin.selftest.example")
        record("trust: a Peek names its site and that it isn't secure", plain?.contains("Not Secure") == true, plain ?? "no label")
        await navigate(peek, to: URL(string: "https://peek-next.selftest.example/")!)
        let secure = await originLabel("peek-next.selftest.example")
        record(
            "trust: and follows the Peek's own navigation",
            secure != nil && secure?.contains("Not Secure") == false, secure ?? "no label")
        manager.closePeek()

        // a prompt waits for its tab to be shown, and a new page drops it
        let origin = "https://accounts.google.com.session-check.evil.com"
        hidden.sitePermissions?.forget(origin)
        var decided: PermissionDecision?
        manager.requestPermission([.camera], origin: origin, tab: hidden) { decided = $0 }
        record(
            "trust: a background tab's prompt stays off the page shown",
            manager.currentPermissionRequest?.tabID != hidden.id && manager.permissionQueue.contains { $0.tabID == hidden.id })
        manager.selectedTabID = hidden.id
        record("trust: and appears over its own tab", manager.currentPermissionRequest?.tabID == hidden.id)
        await navigate(hidden, to: URL(string: "https://elsewhere.selftest.example/")!)
        record(
            "trust: a new page refuses what the last one asked",
            decided == .deny && !manager.permissionQueue.contains { $0.tabID == hidden.id },
            "\(decided.map { "\($0)" } ?? "unanswered")")
        hidden.sitePermissions?.forget(origin)

        await navigate(hidden, to: URL(string: "https://blob.selftest.example/")!)
        _ = try? await hidden.webView.evaluateJavaScript(
            "location = URL.createObjectURL(new Blob(['<p>made here</p>'], {type: 'text/html'})); 0")
        await settle { hidden.url?.scheme == "blob" }
        record(
            "trust: a page a site made itself still names the site",
            hidden.url?.scheme == "blob" && UrlField.displayText(for: hidden) == "blob.selftest.example",
            "\(hidden.url?.absoluteString ?? "no url") shows \(UrlField.displayText(for: hidden))")
    }
}
#endif
