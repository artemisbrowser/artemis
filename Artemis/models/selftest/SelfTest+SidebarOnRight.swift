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
    /// a two-finger horizontal swipe of 12 × `dx` points over `host`, queued as real events through
    /// the local monitors. returns when the finger lifted, on the media clock
    @discardableResult
    static func trackpadSwipe(
        _ dx: Int32, over host: NSView, in window: NSWindow, every gap: Duration = .milliseconds(12),
        settle: Duration = .milliseconds(900)
    ) async -> CFTimeInterval {
        await trackpadSwipe(moves: Array(repeating: dx, count: 12), over: host, in: window, every: gap, settle: settle)
    }

    /// a swipe of `moves` points each, `gap` apart, the fingers resting `hold` before they lift. `onTime`, the moves due
    /// while the main thread was held are all posted when it is free, as a trackpad's are.
    /// field 51 is the event's window and CGEventSetWindowLocation its top-left-origin point there
    @discardableResult
    static func trackpadSwipe(
        moves: [Int32], over host: NSView, in window: NSWindow, every gap: Duration = .milliseconds(12),
        hold: Duration = .zero, settle: Duration = .milliseconds(900), onTime: Bool = false
    ) async -> CFTimeInterval {
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let setWindowLocation = dlsym(dlopen(nil, RTLD_NOW), "CGEventSetWindowLocation")
            .map { unsafeBitCast($0, to: SetWindowLocation.self) }
        let r = host.convert(host.bounds, to: nil)
        // stamped on schedule (uptime, as NSEvent reads it), so a stalled main thread can't skew the release velocity
        var stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var events = [(phase: Int64(1), dx: Int32(0), after: Duration.milliseconds(30))]
        events += moves.map { (phase: 2, dx: $0, after: gap) } + [(phase: 4, dx: 0, after: .zero)]
        events[events.count - 2].after += hold
        var due = SuspendingClock.now
        for event in events {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: event.dx, wheel3: 0),
                let field = CGEventField(rawValue: 51)
            else { continue }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: event.phase)
            cg.setIntegerValueField(field, value: Int64(window.windowNumber))
            setWindowLocation?(cg, CGPoint(x: r.midX, y: window.frame.height - r.midY))
            cg.timestamp = stamp
            stamp += UInt64(event.after / .nanoseconds(1))
            if let event = NSEvent(cgEvent: cg) { NSApp.postEvent(event, atStart: false) }
            due += event.after
            let wait = onTime ? due - .now : event.after
            if wait > .zero { try? await Task.sleep(for: wait) }
        }
        let lifted = CACurrentMediaTime()
        try? await Task.sleep(for: settle)
        return lifted
    }

    static func testSidebarOnRight(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content), let card = host.superview?.subviews.first(where: { $0 !== host })
        else { return record("sidebar on right: the window and its sidebar are up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        let saved = UserDefaults.standard.object(forKey: WindowChrome.sidebarOnRightKey)
        let width = content.bounds.width
        func lights() -> CGRect { sidebarLights(window).first.map { $0.convert($0.bounds, to: nil) } ?? .null }
        func layout() -> String { "sidebar \(host.frame) card \(card.frame) close \(lights()) in \(width)" }
        // over the page, clear of the right edge's reveal band
        if let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: window.frame.midX, y: primary.frame.maxY - window.frame.midY))
        }

        manager.isSidebarCollapsed = false
        UserDefaults.standard.set(true, forKey: WindowChrome.sidebarOnRightKey)
        await settle(.seconds(3)) { host.frame.maxX >= width && card.frame.minX == 0 }
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "sidebar on right: pinned, the sidebar and its traffic lights sit at the right, the card fills the left",
            host.frame.maxX >= width && card.frame.minX == 0 && card.frame.maxX < lights().minX
                && lights().minX > width / 2 && lights().maxX < width,
            layout())

        // the pill, favourites, header and rows: between the top row and the bottom bar
        func inList(_ r: CGRect, light: CGRect, host: CGRect) -> Bool {
            r.midY < light.minY - 8 && r.midY > host.minY + 56
        }
        // every named control and scroll area in the sidebar, the hosts and the lights, in window points keyed
        // by name and order (left to right in the list, else from the sidebar's edge), so a pair shares a key;
        // a scroll area is its list's whole span, and a row it clips is left out
        func frames(onRight: Bool) -> [String: CGRect] {
            func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            var named: [(String, CGRect)] = []
            func visit(_ e: NSObject, _ depth: Int, _ clip: CGRect?) {
                guard depth < 60 else { return }
                let screen = (ax(e, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
                let scrolls = ax(e, "accessibilityRole") as? String == NSAccessibility.Role.scrollArea.rawValue
                let label = scrolls ? "scroll area" : ax(e, "accessibilityLabel") as? String ?? ""
                if scrolls || (ax(e, "isAccessibilityElement") as? Bool) == true, !label.isEmpty, screen.width > 0,
                    clip?.contains(CGPoint(x: screen.midX, y: screen.midY)) != false
                {
                    let r = screen.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
                    // the panel slid off under the clip still reports its frames
                    if (host.frame.minX...host.frame.maxX).contains(r.midX) { named.append((label, r)) }
                }
                for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                    visit(child, depth + 1, scrolls ? screen : clip)
                }
            }
            visit(host, 0, nil)
            func fromEdge(_ r: CGRect) -> CGFloat { onRight ? width - r.maxX : r.minX }
            var out: [String: CGRect] = ["host": host.frame, "card": card.frame]
            for (i, b) in sidebarLights(window).enumerated() { out["light \(i)"] = b.convert(b.bounds, to: nil) }
            let light = out["light 0"] ?? .zero
            func order(_ r: CGRect) -> CGFloat { inList(r, light: light, host: host.frame) ? r.minX : fromEdge(r) }
            var seen: [String: Int] = [:]
            for (label, r) in named.sorted(by: { (($0.1.minY * 2).rounded(), order($0.1)) < (($1.1.minY * 2).rounded(), order($1.1)) }) {
                out["\(label) #\(seen[label, default: 0])"] = r
                seen[label, default: 0] += 1
            }
            return out
        }
        // the list and the nav buttons keep left mode's order, each moved as one by its span's
        // reflection; everything else reflects
        func mirrorMismatches(_ left: [String: CGRect], _ right: [String: CGRect], rail: Set<String> = []) -> [String] {
            let light = left["light 0"] ?? .zero, hostFrame = left["host"] ?? .zero
            let fixed: Set = ["host", "card", "light 0", "light 1", "light 2"]
            let nav: Set = ["Back", "Forward", "Reload", "Stop"]
            func group(_ key: String, _ r: CGRect) -> Int? {
                let label = String(key.split(separator: " #")[0])
                // the resize handle lies beside the list, on the sidebar's own edge
                if fixed.contains(key) || label == "Resize sidebar" { return nil }
                if inList(r, light: light, host: hostFrame) { return rail.contains(label) ? nil : 0 }
                return nav.contains(label) ? 1 : nil
            }
            let shifts = [0, 1].map { g in
                left.filter { group($0.key, $0.value) == g }.values.reduce(CGRect.null) { $0.union($1) }
            }.map { $0.isNull ? 0 : width - $0.maxX - $0.minX }
            return left.keys.sorted().compactMap { key in
                guard let l = left[key], let r = right[key] else { return "\(key) only on the \(left[key] == nil ? "right" : "left")" }
                let x = group(key, l).map { l.minX + shifts[$0] } ?? width - l.maxX
                let ok = abs(r.minX - x) <= 1 && abs(r.minY - l.minY) <= 1
                    && abs(r.width - l.width) <= 1 && abs(r.height - l.height) <= 1
                return ok ? nil : "\(key) \(l) vs \(r)"
            }
        }
        // the same window in each state on each side: right must be left reflected about the midline,
        // its list (pill, favourites, header, rows) translated instead; in the Library only the rail
        // reflects, so each list gets a seeded row
        let seeded = FileManager.default.temporaryDirectory.appendingPathComponent("artemis-library-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: seeded, withIntermediateDirectories: true)
        try? Data("x".utf8).write(to: seeded.appendingPathComponent("selftest-library.pdf"))
        let pickedFolder = UserDefaults.standard.string(forKey: DownloadManager.folderKey)
        let pickedMode = UserDefaults.standard.string(forKey: LibraryMode.storageKey)
        let pickedKind = UserDefaults.standard.string(forKey: ArchiveKind.storageKey)
        UserDefaults.standard.set(ArchiveKind.all.rawValue, forKey: ArchiveKind.storageKey)
        UserDefaults.standard.set(seeded.path, forKey: DownloadManager.folderKey)
        let seedURL = URL(string: "https://selftest-library.example/row")!
        manager.archive.add(id: UUID(), url: seedURL, title: "selftest-archived", spaceName: "Personal", name: nil)
        manager.history.record(url: seedURL, title: "selftest-visited")
        // a tile in each column, so the grid spans the list as a row does
        let seededCaptures = [1, 2].map { CaptureLibrary.folder.appendingPathComponent("selftest-captured \($0).png") }
        if let pixel = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        {
            let png = NSBitmapImageRep(cgImage: pixel).representation(using: .png, properties: [:])
            for file in seededCaptures { try? png?.write(to: file) }
        }
        let easelFolder = EaselPages.folder(of: manager.currentProfile)
        let seededEasel = Addons.easels?.create(in: easelFolder)
        // a row's "edited … ago" ticks between the two sides' readings unless it is days old
        if let seededEasel {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3 * 86_400)],
                ofItemAtPath: easelFolder.appendingPathComponent("\(seededEasel.id)/easel.json").path)
        }
        let modes = LibraryMode.allCases
        let seededRow: [LibraryMode: String] = [
            .downloads: "selftest-library", .captures: "selftest-captured 2", .archive: "selftest-archived",
        ].merging([.easels: seededEasel?.name ?? "no seeded easel"]) { $1 }
        for state in ["pinned", "overlay", "hidden"] + modes.map(\.rawValue) {
            let mode = LibraryMode(rawValue: state)
            var captured: [[String: CGRect]] = []
            for onRight in [false, true] {
                UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
                manager.isSidebarCollapsed = state != "pinned" && mode == nil
                manager.isLibraryOpen = mode != nil
                if let mode { UserDefaults.standard.set(mode.rawValue, forKey: LibraryMode.storageKey) }
                try? await Task.sleep(for: .milliseconds(900))
                if state == "overlay" {
                    manager.sidebarPeekRequest += 1
                    try? await Task.sleep(for: .milliseconds(900))
                }
                // a list fills and a panel lands late on a busy machine: wait for two equal readings
                var reading = frames(onRight: onRight)
                await settle(.seconds(5)) {
                    try? await Task.sleep(for: .milliseconds(200))
                    let next = frames(onRight: onRight)
                    defer { reading = next }
                    let row = mode.flatMap { seededRow[$0] }
                    return next == reading && row.map { row in next.keys.contains { $0.contains(row) } } != false
                }
                captured.append(reading)
            }
            manager.isLibraryOpen = false
            var misses = mirrorMismatches(captured[0], captured[1], rail: mode == nil ? [] : Set(modes.map(\.rawValue)))
            if let row = mode.flatMap({ seededRow[$0] }), !captured.allSatisfy({ $0.keys.contains { $0.contains(row) } }) {
                misses.insert("no \(row) row", at: 0)
            }
            record(
                mode != nil
                    ? "sidebar on right (library \(state)): the rail and every control mirror left mode about the midline; the list, its seeded row and the nav buttons read as in left mode, moved across"
                    : "sidebar on right (\(state)): the list and nav buttons read as in left mode, moved across; every other control, the lights and both hosts mirror about the midline",
                misses.isEmpty && captured[0].count > 12,
                "\(captured[0].count) frames; " + misses.prefix(6).joined(separator: "; "))
        }

        // the card holds its edge while the lists jump as one strip and this toggle's own render-server
        // slide starts from minus that jump, sampled every frame: the lights ride the card, the lists
        // are NSScrollViews, and the seeded history row gives the Library a list of its own
        UserDefaults.standard.set(LibraryMode.archive.rawValue, forKey: LibraryMode.storageKey)
        func scrollViews(_ view: NSView) -> [NSView] {
            (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews)
        }
        for onRight in [false, true] {
            for state in ["pinned", "overlay"] {
                UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
                manager.isSidebarCollapsed = state == "overlay"
                try? await Task.sleep(for: .milliseconds(900))
                if state == "overlay" {
                    manager.sidebarPeekRequest += 1
                    try? await Task.sleep(for: .milliseconds(900))
                }
                for open in [true, false] {
                    var edges: [CGFloat] = [], drift: CGFloat = 0, frames = 0, jump: CGFloat = 0, gap: CGFloat?
                    var last: [ObjectIdentifier: CGFloat] = [:]
                    for view in scrollViews(host) { last[ObjectIdentifier(view)] = view.convert(view.bounds, to: nil).minX }
                    let earlier = Set(slides(host).map(\.id))
                    manager.isLibraryOpen = open
                    // a peek the Library opened leaves once the slide has come to rest
                    let rest = CACurrentMediaTime() + Motion.librarySpring.settlingDuration - 0.05
                    while CACurrentMediaTime() < rest {
                        try? await Task.sleep(for: .milliseconds(8))
                        edges.append(onRight ? width - lights().maxX : lights().minX)
                        var now: [ObjectIdentifier: CGFloat] = [:]
                        for view in scrollViews(host) { now[ObjectIdentifier(view)] = view.convert(view.bounds, to: nil).minX }
                        let moves = now.compactMap { id, x in last[id].map { x - $0 } }
                        if let lo = moves.min(), let hi = moves.max() { drift = max(drift, hi - lo) }
                        jump += moves.first ?? 0
                        let running = slides(host)
                        if gap == nil { gap = running.first { !earlier.contains($0.id) }?.from }
                        if moves.contains(where: { $0 != 0 }) || !running.isEmpty { frames += 1 }
                        last = now
                    }
                    let side = onRight ? "right" : "left", action = open ? "opening" : "closing"
                    let edgeMoved = (edges.max() ?? 0) - (edges.min() ?? 0)
                    record(
                        "library slide (\(side), \(state), \(action)): the card holds its edge and the lists slide as one strip; a render-server slide starts where the lists' jump left them",
                        edgeMoved <= 1 && drift <= 1 && frames >= 5 && abs(jump) > 100 && gap.map { abs($0 + jump) <= 1 } == true,
                        "edge moved \(edgeMoved), lists drifted \(drift) apart, \(frames) moving frames, jump \(jump), slide from \(gap.map { "\($0)" } ?? "none")")
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
        UserDefaults.standard.set(pickedFolder, forKey: DownloadManager.folderKey)
        UserDefaults.standard.set(pickedMode, forKey: LibraryMode.storageKey)
        UserDefaults.standard.set(pickedKind, forKey: ArchiveKind.storageKey)
        try? FileManager.default.removeItem(at: seeded)
        seededCaptures.forEach { try? FileManager.default.removeItem(at: $0) }
        if let seededEasel { dropEasel(seededEasel.id, in: easelFolder) }
        manager.archive.forget { $0.url == seedURL }
        manager.history.forget { $0.url == seedURL }

        // locking the peek swaps it in place on either side: no card slide, no sidebar dip; unlocking slides
        let page = manager.newTab(url: URL(string: "about:blank"))
        for onRight in [false, true] {
            let side = onRight ? "right" : "left"
            UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
            manager.isSidebarCollapsed = true
            await settle(.seconds(3)) { onRight ? host.frame.minX >= width : host.frame.maxX <= 0 }
            manager.sidebarPeekRequest += 1
            try? await Task.sleep(for: .milliseconds(900))
            let web = page.webView
            guard web.isDescendant(of: card) else {
                record("sidebar lock (\(side)): the card shows a page", false)
                continue
            }
            // the page keeps its widest size inside the card; the card is the view holding it
            func edge() -> CGFloat { web.superview.map { $0.convert($0.bounds, to: nil).width } ?? 0 }
            let peekHost = host.frame, peekEdge = edge()
            manager.isSidebarCollapsed = false
            var hosts: [CGRect] = [], edges: [CGFloat] = []
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(8))
                hosts.append(host.frame)
                edges.append(edge())
            }
            let pinnedEdge = edge()
            let between = edges.filter { $0 < peekEdge - 2 && $0 > pinnedEdge + 2 }
            record(
                "sidebar lock (\(side)): locking the peek pins it in place, the card jumps straight to its pinned width",
                hosts.allSatisfy { $0 == peekHost } && between.isEmpty && pinnedEdge < peekEdge - 100,
                "card \(Int(peekEdge))→\(Int(pinnedEdge)), \(between.count) frames between, "
                    + "sidebar moved \(hosts.contains { $0 != peekHost })")
            manager.isSidebarCollapsed = true
            var widths: [CGFloat] = []
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(8))
                widths.append(edge())
            }
            record(
                "sidebar lock (\(side)): unlocking slides the sidebar away and the card widens",
                widths.last.map { $0 > pinnedEdge + 100 } == true,
                "card \(Int(pinnedEdge))→\(Int(widths.last ?? 0))")
        }
        manager.close(page)

        // a trackpad swipe from the first space toward the Library's side opens it, and that side
        // flips with the sidebar
        manager.isSidebarCollapsed = false
        for onRight in [false, true] {
            UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
            manager.selectSpace(at: 0, animatePosition: false)
            manager.isLibraryOpen = false
            try? await Task.sleep(for: .milliseconds(900))
            let toward: Int32 = onRight ? -20 : 20
            await trackpadSwipe(-toward, over: host, in: window)
            let away = manager.isLibraryOpen
            manager.selectSpace(at: 0, animatePosition: false)
            try? await Task.sleep(for: .milliseconds(600))
            await trackpadSwipe(toward, over: host, in: window)
            let opened = manager.isLibraryOpen
            record(
                "sidebar swipe (\(onRight ? "right" : "left")): past the first space, only the swipe toward the window's \(onRight ? "right" : "left") edge opens the Library",
                opened && !away, "toward \(opened), away \(away)")
            manager.isLibraryOpen = false
        }

        // the host is wider than a sidebar narrower than the Library's; AppKit's own choice of
        // drag target (not `hitTest`) must give the page what is dragged over that spare strip
        UserDefaults.standard.set(false, forKey: WindowChrome.sidebarOnRightKey)
        let pickedWidth = UserDefaults.standard.object(forKey: "sidebarWidth")
        let dragPage = manager.newTab(url: URL(string: "about:blank"))
        for sidebarWidth in [250.0, 160.0] {
            UserDefaults.standard.set(sidebarWidth, forKey: "sidebarWidth")
            try? await Task.sleep(for: .milliseconds(900))
            func target(_ x: CGFloat) -> NSView? {
                let find = NSSelectorFromString("_findDragTargetFrom:")
                guard window.responds(to: find) else { return nil }
                return window.perform(find, with: DragProbe(at: NSPoint(x: x, y: content.bounds.midY)))?
                    .takeUnretainedValue() as? NSView
            }
            let inSidebar = target(sidebarWidth / 2), overPage = target(card.frame.minX + 40)
            record(
                "sidebar drag (\(Int(sidebarWidth)) wide): a drag over the sidebar is the sidebar's, and one over the page beside it is the page's",
                inSidebar?.isDescendant(of: host) == true && overPage.map { !$0.isDescendant(of: host) } == true
                    && card.frame.minX + 40 < host.frame.maxX,
                "sidebar \(inSidebar.map { "\(type(of: $0))" } ?? "nil"), page \(overPage.map { "\(type(of: $0))" } ?? "nil"), host to \(host.frame.maxX), card from \(card.frame.minX)")
        }
        manager.close(dragPage)
        UserDefaults.standard.set(pickedWidth, forKey: "sidebarWidth")

        // the link bubble and the load bar belong to the page, which is never mirrored
        func bubble() -> CGRect? {
            func find(_ e: NSObject, _ depth: Int) -> CGRect? {
                guard depth < 60 else { return nil }
                // static text carries its string as the value
                if let text = e.value(forKey: "accessibilityValue") as? String, text.contains("selftest-bubble"),
                    let screen = (e.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, screen.width > 0
                {
                    return screen.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
                }
                for case let child as NSObject in e.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
                    if let found = find(child, depth + 1) { return found }
                }
                return nil
            }
            return find(card, 0)
        }
        var rests: [CGFloat] = []
        for onRight in [false, true] {
            let side = onRight ? "right" : "left"
            UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
            manager.isSidebarCollapsed = false
            manager.isLibraryOpen = false
            try? await Task.sleep(for: .milliseconds(900))
            let page = card.frame
            manager.hoveredLinkPointer = CGPoint(x: page.midX, y: page.midY)
            manager.hoveredLinkURL = URL(string: "https://selftest-bubble.example/")
            try? await Task.sleep(for: .milliseconds(400))
            let rest = bubble()
            if let rest { manager.hoveredLinkPointer = CGPoint(x: rest.midX, y: content.bounds.height - rest.midY) }
            try? await Task.sleep(for: .milliseconds(400))
            let hopped = bubble()
            manager.hoveredLinkURL = nil
            // the card's rim lies on the host's window-edge side
            let rim = UserDefaults.standard.object(forKey: WindowChrome.edgeInsetKey) as? Double ?? WindowChrome.defaultEdgeInset
            rests.append((rest?.minX ?? -1) - page.minX - (onRight ? rim : 0))
            record(
                "link bubble (\(side)): it rests in the page's bottom-left corner",
                rest.map { $0.maxX < page.midX && $0.minX - page.minX < 40 } == true,
                "bubble \(String(describing: rest)) page \(page)")
            record(
                "link bubble (\(side)): a link under it sends it to the other corner",
                rest.flatMap { rest in hopped.map { ($0.midX > page.midX) != (rest.midX > page.midX) } } == true, "bubble \(String(describing: hopped)) page \(page)")
        }
        // the pointer moving along one link: the page reports nothing new. points are the window's, y up
        func move(_ p: CGPoint) async {
            if let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            {
                NSApp.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        // the hover above must be seen to end, or this one continues it from its corner
        try? await Task.sleep(for: .milliseconds(300))
        let pane = card.frame, middle = CGPoint(x: pane.midX, y: pane.midY)
        manager.hoveredLinkPointer = middle
        manager.hoveredLinkURL = URL(string: "https://selftest-bubble.example/")
        try? await Task.sleep(for: .milliseconds(400))
        if let left = bubble().map({ CGPoint(x: $0.midX, y: $0.midY) }) {
            await move(left)
            let dodged = bubble()
            let reported = manager.hoveredLinkPointer
            record(
                "link bubble: the pointer moving under it along one link sends it to the other corner",
                dodged.map { $0.midX > pane.midX } == true && left.x < pane.midX, "bubble \(String(describing: dodged)) pointer \(left)")
            await move(middle)
            let home = bubble()
            let returned = manager.hoveredLinkPointer
            await move(CGPoint(x: middle.x + 40, y: middle.y))
            record(
                "link bubble: it returns left once the pointer leaves the left corner, and moves elsewhere write nothing",
                home.map { $0.midX < pane.midX } == true && returned != reported && manager.hoveredLinkPointer == returned,
                "bubble \(String(describing: home)) pointer \(String(describing: manager.hoveredLinkPointer))")
            await move(left)
            let again = bubble()
            record(
                "link bubble: it dodges again each time the pointer comes back under it",
                again.map { $0.midX > pane.midX } == true, "bubble \(String(describing: again))")
            manager.hoveredLinkURL = nil
            try? await Task.sleep(for: .milliseconds(300))
            let idle = manager.hoveredLinkPointer
            await move(left)
            await move(middle)
            record(
                "link bubble: with no link hovered, pointer moves write nothing",
                manager.hoveredLinkPointer == idle && manager.hoveredLinkURL == nil)
        } else {
            manager.hoveredLinkURL = nil
            record("link bubble: it shows for a hovered link", false)
        }
        let box = CGRect(x: 100, y: 0, width: 900, height: 600), capsule = CGSize(width: 200, height: 24)
        func dodged(_ x: CGFloat, _ y: CGFloat, in card: CGRect = box) -> Bool {
            LinkHoverCapsule.dodged(CGPoint(x: x, y: y), size: capsule, card: card)
        }
        record(
            "link bubble: it leaves the left corner once the pointer is within its margin there, and not before",
            dodged(330, 545) && dodged(150, 590) && !dodged(340, 545) && !dodged(330, 535))
        record(
            "link bubble: it is on the left wherever else the pointer is, the right corner included",
            !dodged(900, 590) && !dodged(770, 545) && !dodged(500, 300))
        record(
            "link bubble: on a card too narrow to dodge in, it stays left",
            !dodged(250, 590, in: CGRect(x: 100, y: 0, width: 300, height: 600)))
        record(
            "link bubble: the same place on the page, sidebar left or right",
            rests.count == 2 && rests[0] >= 0 && abs(rests[0] - rests[1]) <= 1, "from the card's left edge: \(rests)")

        let stallConfiguration = WKWebViewConfiguration()
        stallConfiguration.setURLSchemeHandler(StallScheme(), forURLScheme: "artemis-stall")
        let stalled = manager.newTab(configuration: stallConfiguration, select: false)
        stalled.webView.loadHTMLString(
            "<html><body><img src='artemis-stall://x.png'></body></html>",
            baseURL: URL(string: "https://selftest.example/"))
        for _ in 0..<20 where !stalled.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        let barHost = NSHostingView(
            rootView: PageLoadBar(tab: stalled, accent: .blue)
                .frame(width: 200, height: 8, alignment: .top)
                .environment(\.layoutDirection, .rightToLeft))
        barHost.frame = NSRect(x: 0, y: 0, width: 200, height: 8)
        let barWindow = NSWindow(contentRect: barHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        barWindow.contentView = barHost
        barWindow.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        barWindow.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(600))
        if let rep = barHost.bitmapImageRepForCachingDisplay(in: barHost.bounds) {
            barHost.cacheDisplay(in: barHost.bounds, to: rep)
            let inked = (0..<rep.pixelsWide).filter { x in
                (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.1 }
            }
            record(
                "load bar (right): it still fills from the page's left edge",
                stalled.isLoading && inked.first.map { $0 < 8 } == true
                    && inked.last.map { $0 < rep.pixelsWide * 3 / 4 } == true,
                "loading \(stalled.isLoading), ink \(inked.first ?? -1)...\(inked.last ?? -1) of \(rep.pixelsWide)")
        }
        barWindow.orderOut(nil)
        manager.close(stalled)

        // the overlay card's page-side corners show what lies past the card, read from the
        // window as composited: an offscreen draw of the host clips correctly either way
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")
            .map { unsafeBitCast($0, to: CreateImage.self) }
        if let space = manager.stripSpaces.first {
            let look = space.appearance
            manager.selectSpace(at: 0, animatePosition: false)
            for fill in [SpaceFill.glass, .gradient] { for onRight in [false, true] { for open in [false, true] {
                space.appearance.fill = fill
                UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
                manager.isSidebarCollapsed = true
                manager.isLibraryOpen = open
                try? await Task.sleep(for: .milliseconds(900))
                manager.sidebarPeekRequest += 1
                try? await Task.sleep(for: .milliseconds(900))
                let defaults = UserDefaults.standard
                let panel = (open ? LibrarySidebar.sidebarWidth : defaults.object(forKey: "sidebarWidth") as? Double ?? 250)
                    + (defaults.object(forKey: WindowChrome.edgeInsetKey) as? Double ?? WindowChrome.defaultEdgeInset)
                let name = "overlay corners (\(onRight ? "right" : "left"), \(fill), Library \(open ? "open" : "closed"))"
                guard let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?
                    .takeRetainedValue()
                else {
                    record("\(name): the window can be captured", false)
                    continue
                }
                let rep = NSBitmapImageRep(cgImage: image)
                let scale = CGFloat(rep.pixelsWide) / window.frame.width
                // window points, top-left origin; inward is away from the page
                let edge = onRight ? width - panel : panel
                let inward: CGFloat = onRight ? 1 : -1
                func rgb(_ x: CGFloat, _ y: CGFloat) -> [CGFloat] {
                    let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
                    return [c?.redComponent ?? 0, c?.greenComponent ?? 0, c?.blueComponent ?? 0]
                }
                func distance(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat { zip(a, b).map { abs($0 - $1) }.reduce(0, +) }
                var notes: [String] = []
                let height = window.frame.height
                let rounded = [(2.0, 20.0), (height - 2, height - 20)].allSatisfy { y, below in
                    let corner = rgb(edge + 2 * inward, y)
                    let past = rgb(edge - 3 * inward, y)
                    let card = rgb(edge + 2 * inward, below)
                    notes.append("y\(Int(y)) corner \(corner.map { Int($0 * 255) }) past \(past.map { Int($0 * 255) }) card \(card.map { Int($0 * 255) })")
                    return distance(corner, past) < distance(corner, card)
                }
                record("\(name): the page-side corners are rounded, not filled", rounded, notes.joined(separator: "; "))
            } } }
            // pinned glass is one surface: the rim around the card reads at the sidebar's level,
            // over a flat backdrop so only the window's own layers can vary
            let behind = NSWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
            behind.backgroundColor = NSColor(white: 0.1, alpha: 1)
            behind.order(.below, relativeTo: window.windowNumber)
            manager.isLibraryOpen = false
            space.appearance = SpaceAppearance(fill: .glass)
            // a card with a page casts its shadow on the rim: measured with none selected
            let chosen = manager.selectedTabID
            manager.selectedTabID = nil
            for onRight in [false, true] {
                UserDefaults.standard.set(onRight, forKey: WindowChrome.sidebarOnRightKey)
                manager.isSidebarCollapsed = false
                try? await Task.sleep(for: .milliseconds(1500))
                let name = "pinned glass (\(onRight ? "right" : "left"))"
                let top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
                let bounds = CGRect(origin: CGPoint(x: window.frame.minX, y: top), size: window.frame.size)
                // this window alone: a list that reaches another app's windows asks for Screen Recording
                guard let image = createImage?(bounds, 1 << 3, CGWindowID(window.windowNumber), 1 << 3)?
                    .takeRetainedValue()
                else {
                    record("\(name): the window can be captured", false)
                    continue
                }
                let rep = NSBitmapImageRep(cgImage: image)
                let scale = CGFloat(rep.pixelsWide) / window.frame.width
                let rim = (UserDefaults.standard.object(forKey: WindowChrome.edgeInsetKey) as? Double
                    ?? WindowChrome.defaultEdgeInset) / 2
                func level(_ x: CGFloat, _ y: CGFloat) -> Int {
                    Int((rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceGray)?.whiteComponent ?? 0) * 255)
                }
                let rows = [rim, window.frame.height - rim].map { y in
                    stride(from: 24.0, through: width - 24, by: 12).map { level($0, y) }
                }
                record(
                    "\(name): the rim above and below the card is as bright as the sidebar's",
                    rows.allSatisfy { ($0.max() ?? 255) - ($0.min() ?? 0) <= 3 },
                    "top \(rows[0]) bottom \(rows[1])")
            }
            behind.orderOut(nil)
            manager.selectedTabID = chosen
            space.appearance = look
            manager.isLibraryOpen = false
        }

        UserDefaults.standard.set(saved, forKey: WindowChrome.sidebarOnRightKey)
        manager.isSidebarCollapsed = false
        await settle(.seconds(3)) { host.frame.minX <= 0 }
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "sidebar on right: back on the left, the traffic lights return to the window's left",
            host.frame.minX <= 0 && lights().minX < width / 2 && card.frame.minX > 0, layout())
        manager.isSidebarCollapsed = wasCollapsed
    }
}
#endif
