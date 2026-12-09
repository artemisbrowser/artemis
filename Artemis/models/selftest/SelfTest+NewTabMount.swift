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
    /// a page shown at once mounts before WebKit loads it; every other open loads at once
    static func testNewTabMount(manager: TabManager) async {
        guard let served = serveLoopback("<html><body style='background:#234'>mounted</body></html>") else {
            return record("new tab mount: serves a page", false)
        }
        defer { close(served.socket) }
        let url = URL(string: "http://127.0.0.1:\(served.port)/mount")!
        let previous = manager.selectedTabID
        SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
        await settle { manager.showsPagesNow }

        let shown = manager.newTab(url: url, select: true)
        let deferred = !shown.webView.isLoading && shown.webView.window == nil && shown.lastAttemptedURL == url
        var inWindowAtLoad: Bool?
        let watch = shown.webView.observe(\.isLoading) { webView, _ in
            if webView.isLoading, inWindowAtLoad == nil { inWindowAtLoad = webView.window != nil }
        }
        await settle { shown.url == url && !shown.isLoading }
        watch.invalidate()
        record(
            "new tab mount: a page shown at once loads after it is mounted",
            deferred && inWindowAtLoad == true && shown.url == url,
            "deferred \(deferred) inWindowAtLoad \(String(describing: inWindowAtLoad)) url \(shown.url?.absoluteString ?? "nil")")
        await settle { shown.webHost?.layer?.animation(forKey: "hold") == nil }
        record(
            "new tab mount: the page is revealed once it commits",
            shown.webHost?.isHidden == false && shown.webHost?.layer?.animation(forKey: "hold") == nil)

        let background = manager.newTab(url: url, select: false)
        record("new tab mount: a background tab loads at once", background.webView.isLoading)
        let popup = manager.newTab(url: url, configuration: BrowserTab.defaultConfiguration(), select: true)
        record("new tab mount: a popup's page loads at once", popup.webView.isLoading)
        let other = Space(name: "Mount probe", icon: "circle.fill")
        manager.spaces.append(other)
        let elsewhere = manager.newTab(url: url, select: true, in: other)
        record("new tab mount: a tab in a space not shown loads at once", elsewhere.webView.isLoading)
        let windowless = TabManager(kind: .main, startingOn: manager.selectedSpaceID)
        let offscreen = windowless.newTab(url: url, select: true)
        record("new tab mount: a window not on screen loads at once", offscreen.webView.isLoading)

        let stopped = manager.newTab(url: url, select: true)
        stopped.stopLoading()
        let closed = manager.newTab(url: url, select: true)
        manager.close(closed)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "new tab mount: a load stopped or closed before it starts never starts",
            stopped.url == nil && !stopped.webView.isLoading && closed.url == nil && !closed.webView.isLoading,
            "stopped \(stopped.url?.absoluteString ?? "nil") closed \(closed.url?.absoluteString ?? "nil")")

        if let window = BrowserWindows.shared.window(of: manager) {
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(300))
            manager.openNewTabBar()
            await settle(.seconds(6)) { barHasKeyboard(window) }
            try? await Task.sleep(for: .milliseconds(150))
            if let field = window.firstResponder as? NSTextView, barHasKeyboard(window) {
                let typed = url.absoluteString + "?focus"
                field.insertText(typed, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
                try? await Task.sleep(for: .milliseconds(300))
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36)
                event.map(window.sendEvent)
                await settle { manager.selectedTab?.url?.absoluteString == typed && manager.selectedTab?.isLoading == false }
                let submitted = manager.selectedTab
                await settle { submitted.map { window.firstResponder === $0.webView } ?? false }
                // WebKit hands the page its focus in an activity-state update after the responder change
                let responded = ContinuousClock.now
                var focused: Bool?
                await settle(.seconds(1)) {
                    focused = try? await submitted?.webView.evaluateJavaScript("document.hasFocus()") as? Bool
                    return focused == true
                }
                let wait = (ContinuousClock.now - responded).components
                let pid = submitted?.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0
                let sharers = manager.allTabs.filter {
                    $0 !== submitted && $0.madeWebView?.spiValue(forKey: "_webProcessIdentifier") as? Int32 == pid
                }.count
                record(
                    "new tab mount: a page opened from the command bar takes the keyboard once loaded",
                    submitted?.url?.absoluteString == typed && window.firstResponder === submitted?.webView && focused == true,
                    "url \(submitted?.url?.absoluteString ?? "nil") responder \(String(describing: window.firstResponder)) "
                        + "hasFocus \(String(describing: focused)) after \(wait.seconds * 1000 + wait.attoseconds / 1_000_000_000_000_000) ms, "
                        + "pid \(pid) shared with \(sharers) tabs")
                if let submitted, submitted !== shown { manager.close(submitted) }
            } else {
                manager.isCommandBarVisible = false
                note("new tab mount: skipped the command bar focus check, the bar never took the keyboard (key \(window.isKeyWindow))")
            }
        }

        for tab in [shown, background, popup, stopped] { manager.close(tab) }
        windowless.close(offscreen)
        manager.close(elsewhere)
        manager.deleteSpace(other)
        manager.selectedTabID = previous
    }
}
#endif
