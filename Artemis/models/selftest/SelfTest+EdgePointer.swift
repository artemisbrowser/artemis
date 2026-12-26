// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the pointer on screen over a browser window's sidebar edge, beside a page that asks for a pointer of its own
    static func testEdgePointer(manager: TabManager) async {
        guard let window = mainWindow() else { return record("browser edge: the window is there", false) }
        let defaults = UserDefaults.standard
        let kept = ["sidebarWidth", WindowChrome.edgeInsetKey].map { ($0, defaults.object(forKey: $0)) }
        let tab = manager.newTab(url: nil, select: true, opensBar: false)
        defer {
            manager.close(tab)
            for (key, value) in kept { defaults.set(value, forKey: key) }
        }
        becomeKey(window)
        tab.webView.loadHTMLString("<body style='cursor:text;margin:0;height:100vh'></body>", baseURL: URL(string: "https://edge.test/"))
        await settle(.seconds(5)) { tab.url?.host() == "edge.test" && !tab.isLoading }
        // the strip fills a rim wide enough for it, and else lies across the seam
        for (rim, grip) in [(10.0, 5.0), (0, 0)] {
            defaults.set(rim, forKey: WindowChrome.edgeInsetKey)
            defaults.set(250.0, forKey: "sidebarWidth")
            await walkEdge(of: window, "browser, rim \(Int(rim))", key: "sidebarWidth", lowest: 160, grip: grip, beside: "text")
        }
    }

    /// the resize pointer from the moment the edge is under it, through a drag past both limits, and `other` again after.
    /// the strip's middle is `grip` points past the width stored under `key`
    static func walkEdge(
        of window: NSWindow, _ name: String, key: String, lowest: Double, grip: Double, beside other: String
    ) async {
        let hadPointer = NSEvent.mouseLocation, top = NSScreen.screens[0].frame.maxY
        defer { CGWarpMouseCursorPosition(CGPoint(x: hadPointer.x, y: top - hadPointer.y)) }
        func width() -> Double { UserDefaults.standard.double(forKey: key) }
        let edge = width() + grip
        try? await Task.sleep(for: .seconds(1))
        var at = CGPoint(x: 500, y: 300)
        // posted, not sent: the drag's own watch on events sees only what comes off the queue
        func mouse(_ type: NSEvent.EventType) {
            let point = window.convertPoint(toScreen: at)
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: top - point.y))
            NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1,
                pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        func pointer(at end: CGFloat, _ type: NSEvent.EventType = .mouseMoved, inOneStep: Bool = false) async -> String {
            let start = at.x
            // slowing down as a hand does, so more than one event falls on a strip 10 pt wide
            for step in (inOneStep ? 20 : 1)...20 {
                at.x = end - (end - start) * pow(1 - Double(step) / 20, 2)
                mouse(type)
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(300))
            let shown = NSCursor.currentSystem?.image.tiffRepresentation
            return [("arrow", NSCursor.arrow), ("text", .iBeam), ("resize", .resizeLeftRight)]
                .first { $0.1.image.tiffRepresentation == shown }?.0 ?? "another"
        }
        var seen: [String] = []
        for x in [edge - 3, edge, edge + 3] {
            seen.append(await pointer(at: 500))
            seen.append(await pointer(at: x))
        }
        record("\(name) edge: the resize pointer shows over the edge, not beside it", seen == [other, "resize", other, "resize", other, "resize"], "\(seen)")
        var stopped: [String] = []
        for x in [edge - 3, edge, edge + 3] {
            _ = await pointer(at: 500)
            stopped.append(await pointer(at: x, inOneStep: true))
        }
        record("\(name) edge: a pointer that stops on its first event there gets it too", stopped == ["resize", "resize", "resize"], "\(stopped)")
        _ = await pointer(at: edge)
        mouse(.leftMouseDown)
        var held: [String] = []
        for x in [edge + 40, 700, 60] { held.append(await pointer(at: x, .leftMouseDragged)) }
        record("\(name) edge: a drag keeps it, past either limit too", held == ["resize", "resize", "resize"], "\(held)")
        mouse(.leftMouseUp)
        let after = await pointer(at: 500)
        record("\(name) edge: letting go gives back the pointer beside it, with the sidebar narrower", after == other && width() == lowest, "\(after), \(width())")
        // level with the traffic lights, where a titlebar would move the window instead
        let frame = window.frame
        at.y = frame.height - 26
        let shown = await pointer(at: lowest + grip)
        let hit = window.contentView?.superview?.hitTest(at)
        let moves = window.isMovable && hit?.mouseDownCanMoveWindow == true
        mouse(.leftMouseDown)
        _ = await pointer(at: lowest + grip + 40, .leftMouseDragged)
        mouse(.leftMouseUp)
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "\(name) edge: beside the traffic lights it resizes as well, and the window stays put",
            shown == "resize" && !moves && width() == lowest + 40 && window.frame == frame,
            "\(shown), \(hit.map { "\(type(of: $0))" } ?? "nil") moves the window \(moves), width \(width()), \(frame) → \(window.frame)")
    }
}
#endif
