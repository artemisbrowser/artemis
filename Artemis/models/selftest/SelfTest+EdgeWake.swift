// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// global monitors a watch holds, found by the class AppKit gives them
    private static func globalMonitors(in watch: EdgeOverhang.Watch) -> Int {
        func count(_ value: Any, depth: Int) -> Int {
            if String(describing: type(of: value)) == "_NSGlobalEventObserver" { return 1 }
            guard depth < 3 else { return 0 }
            return Mirror(reflecting: value).children.reduce(0) { $0 + count($1.value, depth: depth + 1) }
        }
        return Mirror(reflecting: watch).children.reduce(0) { $0 + count($1.value, depth: 0) }
    }

    /// a collapsed sidebar's edge watch listens to other apps' pointer moves only while Artemis is active
    static func testEdgeWake() async {
        await yieldScreen(emit)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        // 800 by 400, the pointer 10 pt inside its sidebar edge
        func place() {
            let p = NSEvent.mouseLocation
            let x = WindowChrome.isSidebarOnRight ? p.x + 10 - 800 : p.x - 10
            window.setFrame(NSRect(x: x, y: p.y - 200, width: 800, height: 400), display: true)
        }
        place()
        let watch = EdgeOverhang.Watch()
        watch.approach = EdgeApproach(strip: 40)
        var reveals = 0
        watch.onHover = { hovering, _ in if hovering { reveals += 1 } }
        window.contentView?.addSubview(watch)
        defer {
            watch.removeFromSuperview()
            window.orderOut(nil)
            NSApp.unhide(nil)
        }
        // activation is cooperative: a refused activate falls back to LaunchServices
        func activate() async {
            NSApp.unhide(nil)
            NSApp.activate()
            await settle(.seconds(2)) { NSApp.isActive }
            if !NSApp.isActive, let id = Bundle.main.bundleIdentifier {
                _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-b", id])
                await settle(.seconds(5)) { NSApp.isActive }
            }
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(300))
        }
        await activate()
        guard NSApp.isActive else { return note("edge wake: the lab app never came to the front, so nothing was checked") }
        let active = globalMonitors(in: watch)
        NSApp.hide(nil)
        await settle(.seconds(5)) { !NSApp.isActive }
        try? await Task.sleep(for: .milliseconds(300))
        guard !NSApp.isActive else { return note("edge wake: hiding left the lab app active, so nothing was checked") }
        let hidden = globalMonitors(in: watch)
        record(
            "edge wake: in the background, a sidebar edge watch holds no global pointer monitor",
            active == 1 && hidden == 0, "global monitors: active \(active), hidden \(hidden)")
        await activate()
        guard NSApp.isActive else { return note("edge wake: the lab app didn't come back to the front, so the return wasn't checked") }
        let back = globalMonitors(in: watch)
        place()
        guard NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            return note("edge wake: the pointer sits over something above the test window, so the reveal wasn't checked")
        }
        reveals = 0
        if let move = NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        {
            NSApp.postEvent(move, atStart: false)
        }
        await settle(.seconds(2)) { reveals > 0 }
        record(
            "edge wake: back in front, it holds one again and the first move reveals",
            back == 1 && reveals > 0, "global monitors \(back), reveals \(reveals)")
    }
}
#endif
