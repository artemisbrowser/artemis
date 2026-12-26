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
        // the address says when a page isn't secure, except one on this Mac or its own network
        let away = URL(string: "http://pill.selftest.example/")!, home = URL(string: "http://pill.localhost/")!
        func says(_ text: String, at url: URL) async -> Bool {
            await navigate(shown, to: url)
            await settle { labels(in: content).contains(text) }
            return labels(in: content).contains(text)
        }
        let warned = await says("Not Secure, \(away.absoluteString)", at: away)
        let quiet = await says(home.absoluteString, at: home) && !labels(in: content).contains("Not Secure, \(home.absoluteString)")
        record("trust: the address says Not Secure on a plain http page, and not on one at home", warned && quiet, "\(warned) \(quiet)")
        await navigate(shown, to: away)
        _ = try? await shown.webView.evaluateJavaScript(
            "location.href = URL.createObjectURL(new Blob(['<p>made here</p>'], {type: 'text/html'})); 0")
        await settle { shown.url?.scheme == "blob" && !shown.isLoading }
        let made = await originLabel("Not Secure, blob:")
        record(
            "trust: a page an http site made itself is marked Not Secure too", made != nil,
            "\(shown.url?.absoluteString ?? "nil") \(made ?? "unmarked")")

        // a page's ⌘-click reaches no file: or data: address that WebKit wouldn't let the page reach itself
        let routed = shown.onOpenLink
        var opened: [URL] = []
        shown.onOpenLink = { url, _ in opened.append(url) }
        for (n, target) in ["https://links.selftest.example/next", "file:///private/etc/hosts", "data:text/html,hi"].enumerated() {
            let page = URL(string: "https://links.selftest.example/\(n)")!
            shown.webView.loadHTMLString("<a href='\(target)' style='position:fixed;inset:0'>link</a>", baseURL: page)
            await settle { shown.url == page && !shown.isLoading }
            await pressNatively(on: shown.webView, .command)
            try? await Task.sleep(for: .milliseconds(400))
        }
        shown.onOpenLink = routed
        record("links: a page's ⌘-click opens no file: or data: address", opened.map(\.scheme) == ["https"], "\(opened)")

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
        func closes(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            let own = (ax(e, "accessibilityLabel") as? String).map { label in
                label.hasPrefix("Close") ? ["\(label) | \(ax(e, "accessibilityHelp") as? String ?? "")"] : []
            } ?? []
            return own + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap {
                ($0 as? NSObject).map { closes(in: $0, depth: depth + 1) } ?? []
            }
        }
        let close = closes(in: content)
        record(
            "tooltip: a Peek's close button shows its Esc shortcut as a keycap, not in its words",
            close.contains("Close | esc") && !close.contains { $0.hasPrefix("Close (") }, "\(close)")
        manager.closePeek()

        // a page that takes the whole screen is named over it by the app, each time it enters
        func noticed(_ text: String = "fullscreen.selftest.example is full screen. Press Esc to exit.") -> Bool {
            NSApp.windows.contains {
                $0.isVisible && $0.ignoresMouseEvents && !$0.canBecomeKey && labels(in: $0).contains(text)
                    && $0.frame.height < 120 && $0.frame.maxY > ($0.parent?.frame.maxY ?? .infinity) - 60
            }
        }
        func placed() -> String {
            NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && !$0.canBecomeKey }.map {
                "\($0.frame) in \($0.parent.map { "\(type(of: $0)) \($0.frame)" } ?? "none") on \($0.screen?.frame ?? .zero)"
            }.joined(separator: "; ")
        }
        func filling() -> Bool { shown.webView.fullscreenState == .inFullscreen }
        func enter(_ mode: String, named: String = "fullscreen.selftest.example is full screen. Press Esc to exit.") async -> Bool {
            _ = try? await shown.webView.evaluateJavaScript("window.mode = '\(mode)'; 0")
            await pressNatively(on: shown.webView)
            await settle(.seconds(5)) { filling() }
            await settle { noticed(named) }
            return filling()
        }
        func leave() async {
            _ = try? await shown.webView.evaluateJavaScript("document.exitFullscreen?.().catch(() => {}); 0")
            await settle(.seconds(5)) { shown.webView.fullscreenState == .notInFullscreen }
        }
        let theatre = URL(string: "https://fullscreen.selftest.example/")!
        shown.webView.loadHTMLString("""
            <body style='margin:0'><video id=v muted playsinline style='width:8px;height:8px'></video>
            <div style='position:fixed;inset:0' onclick="mode == 'video' ? v.webkitEnterFullscreen() : document.documentElement.requestFullscreen()"></div>
            <script>
            addEventListener('keydown', e => { e.preventDefault(); e.stopImmediatePropagation() }, true)
            const c = document.createElement('canvas'); c.getContext('2d').fillRect(0, 0, 8, 8)
            v.srcObject = c.captureStream(); v.play()
            </script>
            """, baseURL: theatre)
        await settle { shown.url == theatre && !shown.isLoading }
        if await enter("page") {
            let first = noticed()
            await leave()
            let gone = !noticed()
            let again = await enter("page") && noticed()
            let againAt = placed()
            let height = NSApp.windows.first { $0.isVisible && $0.ignoresMouseEvents && labels(in: $0).contains { $0.contains("is full screen") } }?.frame.height ?? 0
            record("trust: a full-screen notice that fits on one line stays on it", (20..<45).contains(height), "\(height) pt high")
            record(
                "trust: a page taking the whole screen is named over it, out of its reach, each time it enters",
                first && gone && again, "first \(first), gone after \(gone), again \(again) at \(againAt)")
            let named = NSApp.windows.first { $0.isVisible && $0.ignoresMouseEvents && labels(in: $0).contains { $0.contains("is full screen") } }
            await LinkCopy.copyHighlighted(or: shown)
            let copied = CopyNotice.shown?.panel
            record(
                "trust: ⇧⌘C over a page that is full screen puts its notice under the site's name, and the name stays",
                noticed() && copied != nil && named.map { $0.isVisible && copied?.frame.intersects($0.frame) == false } == true,
                "\(placed())")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let esc = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: shown.webView.window?.windowNumber ?? 0, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
                else { continue }
                shown.webView.window?.makeFirstResponder(shown.webView)
                shown.webView.window?.sendEvent(esc)
            }
            await settle(.seconds(5)) { shown.webView.fullscreenState == .notInFullscreen }
            record("trust: Esc leaves full screen even when the page swallows it", !filling(), "\(shown.webView.fullscreenState.rawValue)")
            await leave()
            let video = await enter("video")
            let playing = (try? await shown.webView.evaluateJavaScript("v.webkitDisplayingFullscreen")) as? Bool == true
            if video || playing {
                record("trust: a video taken full screen is named too", noticed(), "state \(shown.webView.fullscreenState.rawValue) at \(placed())")
            } else {
                note("trust: the video never went full screen")
            }
            _ = try? await shown.webView.evaluateJavaScript("v.webkitExitFullscreen?.(); 0")
            await leave()
            let local = FileManager.default.temporaryDirectory.appending(path: "artemis-selftest-fullscreen.html")
            try? Data("""
                <body style='margin:0'><div style='position:fixed;inset:0' onclick="document.title = 'pressed'; \
                document.documentElement.requestFullscreen().catch(e => document.title = e.name)"></div>
                """.utf8).write(to: local)
            let plain = manager.newTab(url: URL(string: "about:blank"), select: true)
            try? await Task.sleep(for: .milliseconds(300))
            plain.webView.loadFileURL(local, allowingReadAccessTo: local)
            await settle { plain.url == local && !plain.isLoading }
            try? await Task.sleep(for: .milliseconds(500))
            await pressNatively(on: plain.webView)
            await settle(.seconds(5)) { plain.webView.fullscreenState == .inFullscreen }
            await settle { noticed("This page is full screen. Press Esc to exit.") }
            record(
                "trust: a page with no host is named as this page",
                noticed("This page is full screen. Press Esc to exit."),
                "state \(plain.webView.fullscreenState.rawValue), title \(plain.webView.title ?? "-")")
            _ = try? await plain.webView.evaluateJavaScript("document.exitFullscreen?.().catch(() => {}); 0")
            await settle(.seconds(5)) { plain.webView.fullscreenState == .notInFullscreen }
            manager.close(plain)
            try? FileManager.default.removeItem(at: local)
        } else {
            note("trust: the page never went full screen (lab window not frontmost?)")
        }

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
