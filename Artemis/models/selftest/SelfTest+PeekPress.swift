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
        let tab = manager.newTab(select: true)
        defer {
            manager.closePeek()
            manager.close(tab)
        }
        tab.webView.loadHTMLString(
            "<html><body style='margin:0'><a href='\(target)' style='display:block;height:100vh'>peek</a>"
                + "<script>window.__ups = 0; addEventListener('mouseup', () => window.__ups++)</script></body></html>",
            baseURL: base)
        await settle { tab.url == base && !tab.isLoading }
        guard let view = tab.webView as? ArtemisWebView, let window = view.window else {
            return record("peek press: the page is up in a window", false)
        }
        _ = view.immediateActionController(Hit(target), type: 0, userData: nil)
        view.completeForceClick(held: true)
        await settle(.seconds(2)) { manager.peekTab != nil }
        record(
            "peek press: a firm press on a link opens Peek before the press lifts",
            manager.peekTab?.lastAttemptedURL == target, "\(String(describing: manager.peekTab?.lastAttemptedURL))")
        let spot = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        {
            NSApp.postEvent(up, atStart: false)
        }
        var ups = 0
        await settle(.seconds(2)) {
            ups = (try? await view.evaluateJavaScript("window.__ups")) as? Int ?? 0
            return ups > 0
        }
        record(
            "peek press: the release reaches the page under the Peek, which stays open",
            ups == 1 && manager.peekTab != nil, "\(ups) mouseups, peek \(manager.peekTab != nil)")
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
