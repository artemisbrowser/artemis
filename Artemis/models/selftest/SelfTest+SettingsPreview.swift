// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// Settings' animated sidebar preview ticks only while its window is key, and what a tick costs the main thread
    static func testSettingsPreview(manager: TabManager) async {
        guard let browser = BrowserWindows.shared.window(of: manager) else {
            return record("settings preview: the browser window is up", false)
        }
        let stage = SplitStage(
            focus: .hold, stacked: false, gap: 8, innerCorners: true, hold: 0.5, autoResize: true, dims: false, linked: false,
            guides: true)
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 640, height: 420), styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SidebarLivePreview(layout: TabLayout(onTop: false, onRight: false), split: stage))
        defer { window.close() }
        await yieldScreen(emit)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(5)) { window.isKeyWindow }

        /// ticks and main-thread busy time over `seconds`
        func watch(_ seconds: Double = 2) async -> (ticks: Int, busy: Double) {
            let meter = Bench.BusyMeter()
            let before = SidebarLivePreview.ticks
            meter.start()
            try? await Task.sleep(for: .seconds(seconds))
            meter.stop()
            return (SidebarLivePreview.ticks - before, meter.busy)
        }
        let key = await watch()
        browser.makeKeyAndOrderFront(nil)
        await settle(.seconds(3)) { browser.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(200))
        let behind = await watch()
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(3)) { window.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(200))
        let back = await watch(1)
        window.miniaturize(nil)
        await settle(.seconds(3)) { window.isMiniaturized }
        try? await Task.sleep(for: .milliseconds(500))
        let minimised = await watch(1)
        window.deminiaturize(nil)

        record(
            "settings preview: the animated preview ticks while its window is key, and stops behind or minimised",
            key.ticks > 60 && behind.ticks <= 1 && back.ticks > 30 && minimised.ticks <= 1,
            "ticks key \(key.ticks), behind \(behind.ticks), key again \(back.ticks), minimised \(minimised.ticks)")
        let perTick = key.ticks > 0 ? (key.busy - behind.busy) / Double(key.ticks) * 1000 : 0
        emit(
            String(
                format: "note settings preview cost: main busy %.0f ms/s key vs %.0f ms/s behind, %.2f ms a tick over %d ticks",
                key.busy / 2 * 1000, behind.busy / 2 * 1000, perTick, key.ticks))
    }
}
#endif
