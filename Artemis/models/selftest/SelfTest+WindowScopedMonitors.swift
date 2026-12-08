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
    /// The Peek's Esc and a split's click-to-focus are local monitors, which see every
    /// window's events: each acts only on its own window's, and on what that window shows.
    static func testWindowScopedMonitors(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("monitors: the browser window is up", false)
        }
        becomeKey(window)
        // swallows whatever reaches it, so a key or click nothing else takes never beeps
        final class Sink: NSView {
            override var acceptsFirstResponder: Bool { true }
            override func keyDown(with event: NSEvent) {}
            override func mouseDown(with event: NSEvent) {}
        }
        // the browser window's size, so a click converts to the same spot in either
        let elsewhere = NSWindow(contentRect: content.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        elsewhere.isReleasedWhenClosed = false
        elsewhere.contentView = Sink()
        elsewhere.makeFirstResponder(elsewhere.contentView)
        let sink = Sink()
        content.addSubview(sink)
        let previous = manager.selectedTabID
        var made: [BrowserTab] = []
        defer {
            manager.closePeek()
            for tab in made { manager.close(tab) }
            manager.selectedTabID = previous
            sink.removeFromSuperview()
            elsewhere.close()
        }
        func escape(in target: NSWindow) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53)
            else { return }
            NSApp.sendEvent(event)
        }
        func click(_ point: NSPoint, in target: NSWindow) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
                else { continue }
                NSApp.sendEvent(event)
            }
        }

        let base = URL(string: "https://monitors.selftest.example/")!
        manager.peek(base)
        await settle { manager.peekTab?.webView.window === window }
        escape(in: elsewhere)
        record("monitors: an Esc in another window leaves the Peek open", manager.peekTab != nil)
        if let peek = manager.peekTab {
            peek.webView.loadHTMLString("<script>alert('peek')</script>", baseURL: base)
            await settle { peek.pendingDialog != nil }
            window.makeFirstResponder(sink)
            escape(in: window)
            record(
                "monitors: an Esc while the Peek's page asks something leaves the Peek open",
                peek.pendingDialog != nil && manager.peekTab === peek)
            peek.answerDialog(true)
            window.makeFirstResponder(sink)
            escape(in: window)
            record("monitors: an Esc in the Peek's own window closes it", manager.peekTab == nil)
        }

        made = (0..<4).map { _ in manager.newTab(url: nil, select: false) }
        for tab in made { await load(tab, html: "<html><body>pane</body></html>") }
        guard manager.createSplit(Array(made[0..<2])) != nil, manager.createSplit(Array(made[2..<4])) != nil else {
            return record("monitors: two splits made", false)
        }
        func centre(of tab: BrowserTab) -> NSPoint? {
            tab.webHost.map { host in
                let rect = host.convert(host.bounds, to: nil)
                return NSPoint(x: rect.midX, y: rect.midY)
            }
        }
        manager.selectedTabID = made[0].id
        await settle { made[1].webView.window === window }
        try? await Task.sleep(for: .milliseconds(300))
        if let point = centre(of: made[1]) { click(point, in: elsewhere) }
        record(
            "monitors: a click in another window leaves the split's focus",
            manager.selectedTabID == made[0].id)
        // the same layout, so each pane of this split sits where one of the other's did
        manager.selectedTabID = made[2].id
        await settle { made[3].webView.window === window }
        try? await Task.sleep(for: .milliseconds(300))
        if let point = centre(of: made[3]) { click(point, in: window) }
        record(
            "monitors: a click focuses the shown split's pane, never the last split's",
            manager.selectedTabID == made[3].id,
            made.firstIndex { $0.id == manager.selectedTabID }.map { "pane \($0)" } ?? "none")
    }
}
#endif
