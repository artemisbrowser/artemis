// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit

extension SelfTest {
    /// timed, in front: opening the space editor, switching it to guided, and a 3 s lead-knob drag at one event per 120 Hz frame
    static func testGuidedDragPerf(manager: TabManager) async {
        let home = manager.currentSpace, defaults = UserDefaults.standard, key = "guidedSpaceColours"
        let hadGuided = defaults.object(forKey: key), wasCollapsed = manager.isSidebarCollapsed
        var start = SpaceAppearance()
        start.fill = .gradient
        start.meshPoints = [
            MeshPoint(x: 0.2, y: 0.3, color: RGBA(0.80, 0.20, 0.25)),
            MeshPoint(x: 0.75, y: 0.25, color: RGBA(0.20, 0.60, 0.30)),
            MeshPoint(x: 0.5, y: 0.75, color: RGBA(0.25, 0.30, 0.85)),
        ]
        let space = manager.createSpace(
            name: "SelfTest Drag", icon: "paintpalette", appearance: start, profileID: manager.currentProfile.id)
        manager.isSidebarCollapsed = false
        defaults.set(false, forKey: key)
        defer {
            if let hadGuided { defaults.set(hadGuided, forKey: key) } else { defaults.removeObject(forKey: key) }
            manager.isSidebarCollapsed = wasCollapsed
        }

        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label { return element }
            guard depth < 60 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func editor() -> NSView? { NSApp.windows.lazy.compactMap(\.contentView).first { control("Discard changes", in: $0) != nil } }
        func shown(_ label: String) -> NSObject? { editor().flatMap { control(label, in: $0) } }
        /// the editor's popover window, found without walking accessibility, which costs more than the open
        func editorWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") } }
        func close() async {
            editorWindow()?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            await settle { editorWindow() == nil }
        }
        guard let browser = BrowserWindows.shared.window(of: manager), let frameView = browser.contentView?.superview else {
            return record("guided drag perf: the browser window is up", false)
        }
        NSApp.activate(ignoringOtherApps: true)
        browser.orderFrontRegardless()
        becomeKey(browser)
        await settle(.seconds(60)) { browser.isOnActiveSpace && NSApp.isActive && browser.isKeyWindow }
        guard browser.isOnActiveSpace, NSApp.isActive else { return note("guided drag perf: skipped, the window was never in front") }
        try? await Task.sleep(for: .seconds(1))

        let counter = Bench.FrameCounter()
        @discardableResult func span(_ label: String, _ seconds: Double, _ body: () async -> Void) async -> Int {
            counter.reset()
            counter.start(in: frameView)
            // a stall before the first callback would otherwise fall outside every interval
            await settle(.seconds(1)) { counter.frames > 0 }
            let began = CACurrentMediaTime()
            await body()
            try? await Task.sleep(for: .seconds(max(0, seconds - (CACurrentMediaTime() - began))))
            let wall = CACurrentMediaTime() - began
            counter.stop()
            let sorted = counter.intervals.sorted(), missed = Int((wall * 120).rounded()) - counter.frames
            func ms(_ q: Double) -> String { sorted.isEmpty ? "-" : String(format: "%.1f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000) }
            note(
                "guided drag perf: \(label): \(counter.frames) frames in \(String(format: "%.2f", wall))s, missed \(missed), frame ms p50 \(ms(0.5)) p90 \(ms(0.9)) max \(ms(1))")
            return missed
        }

        func open() async {
            manager.editSpacePending = space.id
            await settle { editorWindow() != nil }
        }
        let opening = await Bench.bodies { await span("open editor", 1.5) { await open() } }
        // one open's longest frame is noisy: eight warm ones give a median
        var longest: [Double] = []
        for _ in 0..<8 {
            await close()
            try? await Task.sleep(for: .milliseconds(500))
            counter.reset()
            counter.start(in: frameView)
            await settle(.seconds(1)) { counter.frames > 0 }
            await open()
            try? await Task.sleep(for: .milliseconds(500))
            counter.stop()
            longest.append((counter.intervals.max() ?? 0) * 1000)
        }
        longest.sort()
        note(
            "guided drag perf: reopen ×8: longest frame ms median \(String(format: "%.1f", (longest[3] + longest[4]) / 2)), each \(longest.map { String(format: "%.0f", $0) }.joined(separator: " "))")
        note("guided drag perf: bodies on open: \(opening.sorted { $0.value > $1.value }.prefix(14).map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        await span("switch to guided", 1.5) {
            defaults.set(true, forKey: key)
            await settle { shown("Lead colour") != nil }
        }
        guard let popover = editor()?.window,
            let pad = (shown("Lead colour")?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
        else { return record("guided drag perf: the guided pad is up", false) }
        popover.makeKey()
        try? await Task.sleep(for: .seconds(1))

        // window coords of the pad's centre; the lead knob is grabbed wherever it sits
        let centre = NSPoint(x: pad.midX - popover.frame.minX, y: pad.midY - popover.frame.minY)
        func lead() -> NSPoint {
            let lead = space.appearance.effectiveMeshPoints.first?.color ?? RGBA(1, 0, 0)
            let c = NSColor(srgbRed: lead.r, green: lead.g, blue: lead.b, alpha: 1)
            let d = c.saturationComponent < 0.01 ? 0 : (1 - max(c.saturationComponent, 0.1)) * pad.width / 2 * 1.05
            let a = c.hueComponent * 2 * .pi
            return NSPoint(x: centre.x + cos(a) * d, y: centre.y - sin(a) * d)
        }
        func send(_ type: NSEvent.EventType, _ at: NSPoint) {
            NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: popover.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }
        var ticks = 0, handling: [Double] = []
        func drag(for seconds: Double) async {
            let from = lead(), began = CACurrentMediaTime()
            send(.leftMouseDown, from)
            var at = from
            while CACurrentMediaTime() - began < seconds {
                let t = CACurrentMediaTime() - began, r = 60 + 30 * sin(3 * t)
                at = NSPoint(x: centre.x + cos(2 * t) * r, y: centre.y + sin(2 * t) * r)
                let sent = CACurrentMediaTime()
                send(.leftMouseDragged, at)
                handling.append(CACurrentMediaTime() - sent)
                ticks += 1
                try? await Task.sleep(for: .milliseconds(8))
            }
            send(.leftMouseUp, at)
        }
        let before = space.appearance
        var missed = 0
        let bodies = await Bench.bodies { missed = await span("knob drag", 3.2) { await drag(for: 3) } }
        note("guided drag perf: bodies over \(ticks) drag events: \(bodies.sorted { $0.value > $1.value }.prefix(14).map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        let sidebar = bodies["Sidebar", default: 0], editorBodies = bodies["SpaceEditor", default: 0]
        #if DEBUG
            let framesJudged = false
        #else
            let framesJudged = true
        #endif
        record(
            "guided drag perf: a drag keeps up at 120 Hz and re-runs neither the sidebar nor the editor per tick",
            sidebar == 0 && editorBodies <= 4 && (!framesJudged || missed <= 30),
            "missed \(missed) frames\(framesJudged ? "" : " (not judged in Debug)") with the ⌘T bar \(manager.isCommandBarVisible ? "up" : "down"), Sidebar \(sidebar), SpaceEditor \(editorBodies) over \(ticks) drag events")
        let handled = handling.sorted()
        record(
            "guided drag perf: the drag moved the lead", space.appearance != before,
            "\(ticks) drag events, event handling ms p50 \(String(format: "%.1f", (handled.isEmpty ? 0 : handled[handled.count / 2]) * 1000)), lead \(space.appearance.effectiveMeshPoints.first.map { "\($0.color)" } ?? "none")")

        // a second drag under the sampler, for where the time goes; its frames are not counted
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "guideddrag")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func sampled(_ name: String, seconds: Int, _ body: () async -> Void) async {
            let sampler = Process()
            sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sampler.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "\(seconds)", "1", "-mayDie", "-file", out.appending(path: "\(name)-sample.txt").path]
            sampler.standardOutput = FileHandle.nullDevice
            sampler.standardError = FileHandle.nullDevice
            guard (try? sampler.run()) != nil else { return note("guided drag perf: the sampler would not start") }
            await body()
            await settle(.seconds(30)) { !sampler.isRunning }
            note("guided drag perf: sampled \(name) written, sampler exit \(sampler.isRunning ? -1 : Int(sampler.terminationStatus))")
        }
        // the sampler takes seconds to attach; its window falls inside the longer run
        await sampled("drag", seconds: 3) { await drag(for: 10) }

        await close()
        defaults.set(false, forKey: key)
        try? await Task.sleep(for: .seconds(1))
        await sampled("open", seconds: 6) {
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < 14 {
                await open()
                try? await Task.sleep(for: .milliseconds(400))
                await close()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        manager.deleteSpace(space)
        manager.selectSpace(home)
        manager.undo.removeAllActions()
    }
}
#endif
