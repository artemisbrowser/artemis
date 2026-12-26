// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import os

extension SelfTest {
    /// the reload button spins from the click until the pointer leaves it, is a still cross once the pointer
    /// comes back, and a click on that stops the load
    static func testReloadCross(manager: TabManager) async {
        let requests = OSAllocatedUnfairLock(initialState: 0)
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let top = NSScreen.screens.first?.frame.maxY,
            // the first answer is quick, the reload's takes 12 s
            let server = LiveLoopback(reply: { path, _ in
                if path == "/", requests.withLock({ $0 += 1; return $0 }) > 1 { Thread.sleep(forTimeInterval: 12) }
                let text = "<title>Slow page</title><h1>Slow page</h1>"
                return Data(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
                        .utf8)
            })
        else { return record("reload cross: the window and a slow server are up", false) }
        let selected = manager.selectedTabID, wasCollapsed = manager.isSidebarCollapsed
        let wasAt = NSEvent.mouseLocation
        manager.isSidebarCollapsed = false
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(server.port)/")!, select: true)
        manager.isCommandBarVisible = false
        defer {
            server.close()
            manager.selectedTabID = selected
            manager.close(tab)
            manager.isSidebarCollapsed = wasCollapsed
            CGWarpMouseCursorPosition(CGPoint(x: wasAt.x, y: top - wasAt.y))
        }
        becomeKey(window)
        await settle(.seconds(10)) { tab.title == "Slow page" && !tab.isLoading }

        func ax(_ node: NSObject, _ key: String) -> Any? { node.responds(to: Selector(key)) ? node.value(forKey: key) : nil }
        func frame(of label: String, in node: NSObject, depth: Int = 0) -> CGRect? {
            if ax(node, "accessibilityLabel") as? String == label,
                let frame = (ax(node, "accessibilityFrame") as? NSValue)?.rectValue, window.frame.contains(frame)
            {
                return frame
            }
            guard depth < 60 else { return nil }
            return (ax(node, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { frame(of: label, in: $0, depth: depth + 1) } }.first
        }
        var button: CGRect?
        await settle {
            let now = frame(of: "Reload", in: root)
            defer { button = now }
            return now != nil && now == button
        }
        guard let button else { return record("reload cross: the reload button is in the window", false) }
        let on = CGPoint(x: button.midX, y: button.midY), off = CGPoint(x: button.midX, y: button.midY - 160)

        func pointer(_ spot: CGPoint) async {
            CGWarpMouseCursorPosition(CGPoint(x: spot.x, y: top - spot.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: window.convertPoint(fromScreen: spot), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
            try? await Task.sleep(for: .milliseconds(1100))
        }
        func click() async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: on), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ).map(NSApp.sendEvent)
            }
            try? await Task.sleep(for: .milliseconds(1100))
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the most any two of six pictures of the button differ, in mean bytes; nil without a picture
        func motion() async -> Double? {
            let glyph = CGRect(x: on.x - 10, y: top - on.y - 10, width: 20, height: 20)
            var shots: [[UInt8]] = []
            for _ in 0..<6 {
                guard let image = createImage?(glyph, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue(),
                    let data = image.dataProvider?.data as Data?
                else { return nil }
                shots.append([UInt8](data))
                try? await Task.sleep(for: .milliseconds(37))
            }
            return shots.dropFirst().map { shot in
                zip(shots[0], shot).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(max(shot.count, 1))
            }.max()
        }

        await pointer(off)
        await pointer(on)
        let arrow = await motion()
        await click()
        let clicked = await motion()
        await pointer(off)
        let left = await motion()
        await pointer(on)
        let back = await motion()
        let wasLoading = tab.isLoading
        await click()
        guard let arrow, let clicked, let left, let back else { return record("reload cross: the button can be imaged", false) }
        let seen = String(format: "motion: arrow %.2f, after the click %.2f, pointer gone %.2f, pointer back %.2f", arrow, clicked, left, back)
        if Motion.reduceMotion {
            record("reload cross: nothing turns under Reduce Motion", max(arrow, clicked, left, back) < 1, seen)
        } else {
            record(
                "reload cross: the wheel turns from the click until the pointer has left and come back",
                wasLoading && arrow < 1 && clicked > 3 && left > 3 && back < 1, seen)
        }
        record("reload cross: a click on the cross stops the load", wasLoading && !tab.isLoading)
    }
}
#endif
