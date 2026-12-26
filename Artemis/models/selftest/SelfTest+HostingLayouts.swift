// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ObjectiveC

/// layouts per NSHostingView class, counted by `SelfTest.countHostingLayouts`; a view inside its own layout counts once
nonisolated final class HostingLayoutTally: @unchecked Sendable {
    static let shared = HostingLayoutTally()
    let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var seconds: [String: Double] = [:]
    private var inside: [ObjectIdentifier: CFTimeInterval] = [:]
    var wrapped = Set<ObjectIdentifier>()
    /// the shell's and the sidebar pager's hosts by owner and property, as they share one class
    var roles: [ObjectIdentifier: String] = [:]
    private func name(_ view: NSView) -> String {
        roles[ObjectIdentifier(view)] ?? String(String(describing: type(of: view)).prefix(140))
    }
    func enter(_ view: NSView) -> Bool {
        lock.withLock {
            guard inside[ObjectIdentifier(view)] == nil else { return false }
            inside[ObjectIdentifier(view)] = CACurrentMediaTime()
            counts[name(view), default: 0] += 1
            return true
        }
    }
    func leave(_ view: NSView) {
        lock.withLock {
            guard let start = inside.removeValue(forKey: ObjectIdentifier(view)) else { return }
            seconds[name(view), default: 0] += CACurrentMediaTime() - start
        }
    }
    /// layouts and seconds in them per class since the last take
    func take() -> [(name: String, count: Int, seconds: Double)] {
        lock.withLock {
            defer { counts = [:]; seconds = [:] }
            return counts.map { ($0.key, $0.value, seconds[$0.key] ?? 0) }
        }
    }
}

extension SelfTest {
    /// wraps `layout` on every hosting view class shown in a window so far
    static func countHostingLayouts() {
        let selector = #selector(NSView.layout)
        typealias Layout = @convention(c) (NSView, Selector) -> Void
        let tally = HostingLayoutTally.shared
        func visit(_ view: NSView) {
            let cls: AnyClass = type(of: view)
            if ["ShellView", "PagerHostView", "SpaceStripView"].contains(where: NSStringFromClass(cls).contains) {
                let owner = String(describing: cls).prefix { $0 != "<" }
                for case (let label?, let host as NSView) in Mirror(reflecting: view).children {
                    tally.lock.withLock { tally.roles[ObjectIdentifier(host)] = "\(owner).\(label)" }
                }
            }
            if NSStringFromClass(cls).contains("HostingView"), tally.wrapped.insert(ObjectIdentifier(cls)).inserted,
                let method = class_getInstanceMethod(cls, selector)
            {
                let call = unsafeBitCast(method_getImplementation(method), to: Layout.self)
                let block: @convention(block) (NSView) -> Void = { view in
                    let outer = tally.enter(view)
                    call(view, selector)
                    if outer { tally.leave(view) }
                }
                let wrapped = imp_implementationWithBlock(block)
                if !class_addMethod(cls, selector, wrapped, method_getTypeEncoding(method)) { method_setImplementation(method, wrapped) }
            }
            view.subviews.forEach(visit)
        }
        for window in NSApp.windows { (window.contentView?.superview ?? window.contentView).map(visit) }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// a heavy window: 10 gradient spaces, 150 tabs, sidebar open
    static func testHostingLayouts(manager: TabManager) async {
        var look = SpaceAppearance()
        look.sidebarFrost = 0.19
        look.backgroundFrost = 0
        let rooms = (0..<9).map { Space(name: "SelfTest Layout Room \($0)", icon: "square", appearance: look, profileID: manager.currentProfile.id) }
        let home = manager.currentSpace
        manager.spaces.insert(contentsOf: rooms, at: (manager.spaces.firstIndex { $0 === home } ?? 0) + 1)
        var made: [BrowserTab] = []
        for i in 0..<(150 - home.tabs.count) { made.append(manager.newTab(select: false, in: i < 20 ? home : rooms[i % rooms.count])) }
        let retitled = Data(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 70\r\n\r\n<script>let i=0;setInterval(()=>{document.title='t'+i++},100)</script>".utf8)
        let stall = LiveLoopback(reply: { _, _ in
            Thread.sleep(forTimeInterval: 60)
            return Data("HTTP/1.1 204 No Content\r\n\r\n".utf8)
        })
        let titles = LiveLoopback(reply: { _, _ in retitled })
        let page = Data(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 52\r\n\r\n<body style='background:#eee'><h1>a page</h1></body>".utf8)
        let pages = LiveLoopback(reply: { _, _ in page })
        defer {
            stall?.close()
            titles?.close()
            pages?.close()
            manager.selectSpace(home, animatePosition: false)
            made.forEach { manager.close($0) }
            manager.spaces.removeAll { space in rooms.contains { $0 === space } }
        }
        let window = BrowserWindows.shared.window(of: manager)
        let ms = { (seconds: Double) in String(format: "%.0fms", seconds * 1000) }
        func measure(_ label: String, during: () async -> Void) async -> (line: String, total: Int, counts: [(name: String, count: Int, seconds: Double)]) {
            await yieldScreen(emit)
            window?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(3))
            countHostingLayouts()
            _ = HostingLayoutTally.shared.take()
            let start = cpuSeconds(), began = ContinuousClock.now
            await during()
            let seconds = Double((ContinuousClock.now - began).components.seconds)
            let cpu = (cpuSeconds() - start) / max(seconds, 1)
            let counts = HostingLayoutTally.shared.take().sorted { $0.seconds > $1.seconds }
            let total = counts.reduce(0) { $0 + $1.count }
            let top = counts.prefix(5).map { "\($0.count)× \(ms($0.seconds)) \($0.name)" }.joined(separator: "; ")
            return ("\(label): cpu \(String(format: "%.1f", cpu * 100))%, \(total) layouts \(ms(counts.reduce(0) { $0 + $1.seconds })) [\(top)]", total, counts)
        }
        if let pages {
            for space in [rooms[0], home] {
                manager.selectSpace(space, animatePosition: false)
                made.append(manager.newTab(url: URL(string: "http://127.0.0.1:\(pages.port)/\(space.id)")!, select: true, in: space))
                try? await Task.sleep(for: .seconds(2))
            }
        }
        try? await Task.sleep(for: .seconds(5))
        let control = await measure("resized") {
            for step in 0..<5 {
                guard let window else { break }
                var frame = window.frame
                frame.size.width += step % 2 == 0 ? -2 : 2
                window.setFrame(frame, display: true)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        let idle = await measure("idle") { try? await Task.sleep(for: .seconds(5)) }
        var lines = [control.line, idle.line]
        var hidden = -1
        if let stall, let titles {
            made.append(manager.newTab(url: URL(string: "http://127.0.0.1:\(stall.port)/")!, select: false, in: rooms[0]))
            made.append(manager.newTab(url: URL(string: "http://127.0.0.1:\(titles.port)/")!, select: false, in: rooms[0]))
            let busy = await measure("loading and retitling 10/s in the next space") { try? await Task.sleep(for: .seconds(5)) }
            lines.append(busy.line)
            hidden = busy.total
        }
        record(
            "hosting layouts: with 10 spaces and 150 tabs, no hosting view lays out while idle, nor while the next space loads and retitles",
            control.total > 0 && idle.total == 0 && hidden == 0, lines.joined(separator: " | "))
        // a stalled load or a retitling page lays out its space's rows per frame, which is not the switch's
        if hidden >= 0 {
            made.suffix(2).forEach { manager.close($0) }
            made.removeLast(2)
        }

        let switches = 6
        var switching = (line: "", total: 0, counts: [(name: String, count: Int, seconds: Double)]())
        let bodies = await Bench.bodies {
            switching = await measure("\(switches) switches to the next space and back") {
                for step in 0..<switches {
                    manager.selectSpace(step % 2 == 0 ? rooms[0] : home)
                    try? await Task.sleep(for: .seconds(1.2))
                }
            }
        }
        let content = switching.counts.first { $0.name == "ShellView.contentHost" }
        let perSwitch = Double(content?.count ?? 0) / Double(switches)
        record(
            "hosting layouts: a space switch lays out the web card's host at most 10 times",
            perSwitch <= 10,
            "\(String(format: "%.1f", perSwitch)) card host layouts, \(ms((content?.seconds ?? 0) / Double(switches))) a switch | \(switching.line) | bodies "
                + bodies.sorted { $0.value > $1.value }.prefix(10).map { "\($0.value)× \($0.key)" }.joined(separator: ", "))
        let pagers = switching.counts.filter { ["PagerHostView.hosting", "Slot.hosting"].contains($0.name) }
        let pager = Double(pagers.map(\.count).reduce(0, +)) / Double(switches)
        let backdrop = Double(bodies["SpaceBackdrop"] ?? 0) / Double(switches)
        record(
            "hosting layouts: a space switch glides the sidebar's strip and the colour backdrop with no layout or body per frame",
            pager <= 20 && backdrop <= 8,
            "\(String(format: "%.1f", pager)) pager host layouts, \(String(format: "%.1f", backdrop)) backdrop bodies a switch")
    }
}
#endif
