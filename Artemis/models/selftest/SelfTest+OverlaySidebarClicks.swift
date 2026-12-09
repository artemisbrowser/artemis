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
    /// a press on the collapsed sidebar's overlay, wherever it lands on the panel,
    /// never reaches the page under it
    static func testOverlaySidebarClicks(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let host = sidebarHost(in: root), let screen = window.screen ?? NSScreen.main
        else { return record("overlay clicks: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        let frame = window.frame
        let saved = ["sidebarWidth", WindowChrome.edgeInsetKey].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
            window.setFrame(frame, display: true)
        }
        UserDefaults.standard.set(0.0, forKey: WindowChrome.edgeInsetKey)
        let tab = manager.newTab(url: nil, select: true)
        defer { manager.close(tab) }
        manager.isCommandBarVisible = false
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle { window.isKeyWindow }
        tab.webView.loadHTMLString(
            "<html><body style='margin:0;height:100vh' onmousedown='window.hits=(window.hits||0)+1'></body></html>",
            baseURL: URL(string: "https://overlay.test/"))
        await settle { !tab.isLoading }
        let visible = screen.visibleFrame
        // Fin's widest sidebar over a window tiled to either half
        for width in [250.0, 450.0] {
            UserDefaults.standard.set(width, forKey: "sidebarWidth")
            for (name, x) in [("left half", visible.minX), ("right half", visible.midX)] {
                window.setFrame(CGRect(x: x, y: visible.minY, width: visible.width / 2, height: visible.height), display: true)
                manager.isSidebarCollapsed = false
                try? await Task.sleep(for: .milliseconds(400))
                manager.isSidebarCollapsed = true
                try? await Task.sleep(for: .milliseconds(700))
                // out and held, as a hover at the edge leaves it
                manager.sidebarPeekRequest += 1
                await settle { host.frame.minX > -host.frame.width / 2 }
                try? await Task.sleep(for: .milliseconds(400))
                _ = try? await tab.webView.evaluateJavaScript("window.hits=0")
                var through: [String] = [], pressed = 0
                // the empty list below a new window's few tabs, halfway and three quarters down
                for fraction in [0.25, 0.6, 0.9] { for down in [0.5, 0.75] {
                    guard window.isKeyWindow, host.frame.minX > -host.frame.width / 2 else { continue }
                    let y = root.bounds.height * (host.isFlipped ? down : 1 - down)
                    let spot = host.convert(NSPoint(x: 12 + width * fraction, y: y), to: nil)
                    let hit = root.hitTest(root.convert(spot, from: nil))
                    guard hit?.isDescendant(of: host) == true else {
                        through.append("\(Int(width * fraction)),\(Int(y)) hits \(hit.map { "\(type(of: $0))" } ?? "nil")")
                        pressed += 1
                        continue
                    }
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let press = NSEvent.mouseEvent(
                            with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                            pressure: type == .leftMouseDown ? 1 : 0)
                        {
                            NSApp.postEvent(press, atStart: false)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    pressed += 1
                    if (try? await tab.webView.evaluateJavaScript("window.hits||0")) as? Int != 0 {
                        through.append("\(Int(width * fraction)),\(Int(y)) reached the page")
                        _ = try? await tab.webView.evaluateJavaScript("window.hits=0")
                    }
                } }
                guard pressed > 0 else {
                    note("overlay clicks: skipped \(name), \(Int(width)) wide — the window wasn't key or the overlay left")
                    continue
                }
                record(
                    "overlay clicks: a press on the overlay sidebar never reaches the page (\(name), \(Int(width)) wide)",
                    through.isEmpty, "\(pressed) pressed, through at \(through)")
            }
        }
        // the held overlay lands back in place before the next test reads the rig
        manager.isSidebarCollapsed = wasCollapsed
        try? await Task.sleep(for: .milliseconds(700))
    }

    /// the sidebar on the right: its host, the traffic lights inside it and the card all mirror,
    /// and hiding it slides it off the right edge
    /// what `-[NSWindow _findDragTargetFrom:]` reads of a drag: where it is and what it carries
    final class DragProbe: NSObject {
        private let point: NSPoint
        init(at point: NSPoint) { self.point = point }
        @objc func draggingLocation() -> NSPoint { point }
        @objc func draggingPasteboard() -> NSPasteboard {
            let board = NSPasteboard(name: .init("artemis-selftest-drag"))
            board.declareTypes([.URL, .fileURL], owner: nil)
            return board
        }
    }
}
#endif
