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
    /// a firm press on a link opens Peek before the press lifts, and the release reaches the page under it
    static func testPeekPress(manager: TabManager) async {
        final class Hit: NSObject {
            @objc let absoluteLinkURL: URL
            init(_ url: URL) { absoluteLinkURL = url }
        }
        let base = URL(string: "https://selftest-peekpress.example/")!
        let target = base.appendingPathComponent("linked")
        let tab = manager.newTab(select: true, opensBar: false)
        manager.isCommandBarVisible = false
        defer {
            manager.closePeek()
            manager.close(tab)
        }
        tab.webView.loadHTMLString(
            "<html><body style='margin:0'><a href='\(target)' style='display:block;height:100vh'>peek</a>"
                + "<script>window.__heard = []; for (const kind of ['mousedown', 'mouseup', 'click'])"
                + " addEventListener(kind, () => window.__heard.push(kind))</script></body></html>",
            baseURL: base)
        await settle { tab.url == base && !tab.isLoading }
        guard let view = tab.webView as? ArtemisWebView, let window = view.window else {
            return record("peek press: the page is up in a window", false)
        }
        let spot = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func post(_ type: NSEvent.EventType) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { return }
            NSApp.postEvent(event, atStart: false)
        }
        func heard() async -> [String] { (try? await view.evaluateJavaScript("window.__heard")) as? [String] ?? [] }
        post(.leftMouseDown)
        await settle(.seconds(2)) { await heard() == ["mousedown"] }
        _ = view.immediateActionController(Hit(target), type: 0, userData: nil)
        view.completeForceClick(held: true)
        // WebKit skips the link's click only once its own recognizer has reported the firm press complete
        let completed = Selector(("immediateActionRecognizerDidCompleteAnimation:"))
        let firm = view.gestureRecognizers.first { ($0.delegate as? NSObject)?.responds(to: completed) == true }
        _ = (firm?.delegate as? NSObject)?.perform(completed, with: firm)
        await settle(.seconds(2)) { manager.peekTab != nil }
        record(
            "peek press: a firm press on a link opens Peek before the press lifts",
            manager.peekTab?.lastAttemptedURL == target, "\(String(describing: manager.peekTab?.lastAttemptedURL))")
        post(.leftMouseUp)
        await settle(.seconds(2)) { await heard().contains("mouseup") }
        try? await Task.sleep(for: .milliseconds(500))
        let events = await heard()
        record(
            "peek press: one release reaches the page under the Peek, which stays open, and the link is not followed there",
            firm != nil && events == ["mousedown", "mouseup"] && tab.url == base && manager.peekTab?.lastAttemptedURL == target,
            "heard \(events), tab at \(tab.url?.path() ?? "nil"), peek \(manager.peekTab != nil), recognizer \(firm != nil)")
    }

    /// every pager slide running under `view`, by layer and key, with its additive start offset
    static func slides(_ view: NSView) -> [(id: String, from: CGFloat)] {
        let own = view.layer.map { layer in
            (layer.animationKeys() ?? []).filter { $0.hasPrefix("slide") }.map { key in
                ("\(ObjectIdentifier(layer).hashValue) \(key)", (layer.animation(forKey: key) as? CABasicAnimation)?.fromValue as? CGFloat ?? 0)
            }
        } ?? []
        return own + view.subviews.flatMap(slides)
    }

    static func isSlidingInLayer(_ view: NSView) -> Bool { !slides(view).isEmpty }
}
#endif
