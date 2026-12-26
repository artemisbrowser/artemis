// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import os
import SwiftUI
import WebKit

extension SelfTest {
    /// the real pointer over a tab row, and over the URL bar's buttons, draws their hover; the window is
    /// imaged, so what is read is what a user sees
    static func testRowHover(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let top = NSScreen.screens.first?.frame.maxY,
            let root = window.contentView
        else { return record("row hover: the window is up", false) }
        let wasCollapsed = manager.isSidebarCollapsed
        let selected = manager.selectedTabID
        manager.isSidebarCollapsed = false
        // the command bar floats over the sidebar's top rows, which the pixel reads below take for the sidebar
        manager.isCommandBarVisible = false
        let tab = manager.newTab(url: nil, select: false)
        await navigate(tab, to: URL(string: "https://rowhover.selftest.example/")!)
        tab.customName = "Row hover"
        manager.moveTab(tab, to: .section(.today), at: 0)
        let favourite = manager.newTab(url: nil, select: false)
        await navigate(favourite, to: URL(string: "https://tilehover.selftest.example/")!)
        favourite.customName = "Tile hover"
        manager.toggleEssential(favourite)
        // a new favourite becomes the space's shown tab; the tile under test is not the selected one
        manager.selectedTabID = selected
        manager.isCommandBarVisible = false
        defer {
            manager.selectedTabID = selected
            if manager.tabs.contains(where: { $0 === tab }) { manager.close(tab) }
            manager.toggleEssential(favourite)
            manager.close(favourite)
            manager.isSidebarCollapsed = wasCollapsed
        }
        becomeKey(window)

        func ax(_ node: NSObject?, _ key: String) -> Any? {
            node?.responds(to: Selector(key)) == true ? node?.value(forKey: key) : nil
        }
        /// the frames of the elements labelled `label`, in screen points y up
        func frames(_ label: String, wide: Bool, in node: NSObject, depth: Int = 0) -> [CGRect] {
            if ax(node, "accessibilityLabel") as? String == label,
                let frame = (ax(node, "accessibilityFrame") as? NSValue)?.rectValue, !wide || frame.width > 120
            {
                return [frame]
            }
            guard depth < 60 else { return [] }
            return (ax(node, "accessibilityChildren") as? [Any] ?? [])
                .flatMap { ($0 as? NSObject).map { frames(label, wide: wide, in: $0, depth: depth + 1) } ?? [] }
        }
        /// whether the pointer at `frame`'s centre lands on the element labelled `label`, not on something over it
        func uncovered(_ frame: CGRect, _ label: String) -> Bool {
            var node = window.accessibilityHitTest(CGPoint(x: frame.midX, y: frame.midY)) as? NSObject
            for _ in 0..<8 where node != nil {
                if ax(node, "accessibilityLabel") as? String == label { return true }
                node = ax(node, "accessibilityParent") as? NSObject
            }
            return false
        }
        func shown(_ label: String, wide: Bool) -> [CGRect] {
            frames(label, wide: wide, in: root).filter { window.frame.contains($0) }
        }
        /// the copy in view, or of several the one a hit test lands on, once two reads agree, so a sidebar
        /// still sliding in isn't caught mid-way
        func find(_ label: String, wide: Bool) async -> CGRect? {
            var frame: CGRect?
            await settle {
                let copies = shown(label, wide: wide)
                let now = copies.count > 1 ? copies.first { uncovered($0, label) } ?? copies.first : copies.first
                defer { frame = now }
                return now != nil && now == frame
            }
            return frame
        }

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the luminance of each pixel of `rect`, in screen points y up, row by row
        func pixels(_ rect: CGRect) -> (width: Int, values: [Double]) {
            let flipped = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            guard let image = createImage?(flipped, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue(),
                let context = CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return (0, []) }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return (0, []) }
            return (image.width, (0..<image.width * image.height).map {
                (0.2126 * Double(data[$0 * 4]) + 0.7152 * Double(data[$0 * 4 + 1]) + 0.0722 * Double(data[$0 * 4 + 2])) / 255
            })
        }
        func luma(_ rect: CGRect) -> [Double] { pixels(rect).values }
        func mean(_ rect: CGRect) -> Double {
            let values = luma(rect)
            return values.isEmpty ? -1 : values.reduce(0, +) / Double(values.count)
        }
        func contrast(_ rect: CGRect) -> Double {
            let values = luma(rect)
            return (values.max() ?? 0) - (values.min() ?? 0)
        }

        func pointer(_ screen: CGPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
        }
        func away(from frame: CGRect) -> CGPoint {
            CGPoint(x: frame.midX < window.frame.midX ? window.frame.maxX - 120 : window.frame.minX + 120, y: window.frame.midY)
        }
        /// what `read` sees at rest, with the pointer come over `frame` from its left, and once it has gone
        /// to the window's far side; `over` is whether the system pointer really sat on `frame`
        func hover<T>(_ frame: CGRect, _ read: () -> T) async -> (rest: T, on: T, after: T, over: Bool) {
            let off = away(from: frame)
            pointer(off)
            try? await Task.sleep(for: .milliseconds(600))
            let rest = read()
            for x in stride(from: frame.minX + 4, through: frame.midX, by: 20) {
                pointer(CGPoint(x: x, y: frame.midY))
                try? await Task.sleep(for: .milliseconds(30))
            }
            // imaged once the fade-in has finished
            try? await Task.sleep(for: .milliseconds(600))
            let on = read(), over = frame.contains(NSEvent.mouseLocation)
            pointer(off)
            try? await Task.sleep(for: .milliseconds(600))
            return (rest, on, read(), over)
        }

        guard let row = await find(tab.badgedTitle, wide: true) else {
            return record(
                "row hover: the tab's row is in view in the sidebar", false,
                "\(frames(tab.badgedTitle, wide: true, in: root)) labelled \(tab.badgedTitle)")
        }
        // a strip clear of the favicon, title and trailing control, and the trailing control's box
        let strip = CGRect(x: row.minX + 34, y: row.maxY - 5, width: row.width - 80, height: 2)
        let control = CGRect(x: row.maxX - 30, y: row.midY - 8, width: 26, height: 16)
        var handled = false
        let shots = await hover(row) {
            handled = handled || manager.hoveredRow === tab
            return (strip: mean(strip), control: contrast(control))
        }
        let lit = abs(shots.on.strip - shots.rest.strip) > 0.01 && abs(shots.after.strip - shots.rest.strip) < 0.01
        let closes = shots.on.control > shots.rest.control + 0.15 && shots.after.control < shots.rest.control + 0.15
        record(
            "row hover: the pointer over a tab row lights it and shows its close button, and leaving puts both away",
            shots.over && handled && lit && closes,
            String(
                format: "pointer over %@ · handler %@ · strip %.3f → %.3f → %.3f · control contrast %.2f → %.2f → %.2f",
                "\(shots.over)", "\(handled)",
                shots.rest.strip, shots.on.strip, shots.after.strip, shots.rest.control, shots.on.control, shots.after.control))

        // a band inside the tile's lower edge, clear of the favicon and the rim
        if let tile = await find(favourite.badgedTitle, wide: false) {
            let band = CGRect(x: tile.minX + 8, y: tile.minY + 4, width: tile.width - 16, height: 3)
            var reached = false
            let lit = await hover(tile) {
                reached = reached || manager.hoveredRow === favourite
                return mean(band)
            }
            let row = shots.on.strip - shots.rest.strip, delta = lit.on - lit.rest
            record(
                "row hover: a favourite under the pointer takes the tab row's hover, not glass, and drops it on leaving",
                lit.over && reached && abs(delta - row) < 0.35 * abs(row) && abs(lit.after - lit.rest) < 0.01,
                String(
                    format: "pointer over %@ · handler %@ · tile %@ of %d · %.3f → %.3f → %.3f (Δ %.3f) · row Δ %.3f",
                    "\(lit.over)", "\(reached)", "\(tile)", shown(favourite.badgedTitle, wide: false).count,
                    lit.rest, lit.on, lit.after, delta, row))
        } else {
            record("row hover: the favourite's tile is in view", false, "labelled \(favourite.badgedTitle)")
        }

        // a title of solid blocks: past the favicon, ink runs flat until the title ends, then either stops (an
        // ellipsis's dots sit below the band read) or ramps down under a fade
        /// in points: how long the title's ink takes to fall from 85% to 15% of full, and where it reaches 15%
        func fade(background: Double) -> (length: Double, end: Double) {
            let band = CGRect(x: row.minX + 36, y: row.midY - 1.5, width: row.width - 40, height: 3)
            let (width, values) = pixels(band)
            guard width > 0 else { return (-1, 0) }
            let rows = values.count / width, scale = Double(width) / band.width, reach = Int(2 * scale)
            let ink = (0..<width).map { x in (0..<rows).map { abs(values[$0 * width + x] - background) }.reduce(0, +) / Double(rows) }
            // bridges any gap between glyphs
            let bridged = ink.indices.map { ink[max(0, $0 - reach)...min(ink.count - 1, $0 + reach)].max() ?? 0 }
            let lead = Int(30 * scale)
            let full = bridged.prefix(lead).sorted()[lead / 2]
            guard full > 0.1, let start = bridged.indices.dropFirst(lead).first(where: { bridged[$0] < 0.85 * full }),
                let end = bridged.indices[start...].first(where: { bridged[$0] < 0.15 * full })
            else { return (-1, 0) }
            return (Double(end - start) / scale, band.minX + Double(end) / scale)
        }
        func titled(_ name: String) async -> Bool {
            tab.customName = name
            guard await find(tab.badgedTitle, wide: true) != nil else { return false }
            // past the rename's crumble
            try? await Task.sleep(for: .milliseconds(1200))
            return true
        }
        if await titled(String(repeating: "\u{2588}", count: 60)) {
            let long = await hover(row) { fade(background: mean(strip)) }
            record(
                "title fade: a title too long for its row fades out at its end, with no ellipsis",
                long.rest.length >= 6 && long.after.length >= 6, String(format: "ramp %.1f pt → %.1f pt", long.rest.length, long.after.length))
            record(
                "title fade: the fade moves in with the close button while the row is hovered",
                long.on.length >= 6 && long.on.end < long.rest.end - 8 && abs(long.after.end - long.rest.end) < 2,
                String(format: "ends %.0f → %.0f → %.0f · ramp %.1f pt", long.rest.end, long.on.end, long.after.end, long.on.length))
            // the end read frame by frame as the pointer lands and the close button comes in
            pointer(CGPoint(x: row.midX, y: row.midY))
            var ends: [Double] = []
            let landed = ContinuousClock.now
            while ContinuousClock.now - landed < .milliseconds(450) {
                ends.append(fade(background: mean(strip)).end)
                try? await Task.sleep(for: .milliseconds(8))
            }
            pointer(away(from: row))
            try? await Task.sleep(for: .milliseconds(600))
            let between = ends.filter { $0 > long.on.end + 2 && $0 < long.rest.end - 2 }
            record(
                "title fade: the fade's end slides in with the close button, not in one jump", between.count >= 2,
                "\(between.count) of \(ends.count) reads between: \(ends.map { Int($0) })")
        } else {
            record("title fade: the long title's row is in the sidebar", false)
        }
        if await titled(String(repeating: "\u{2588}", count: 8)) {
            let short = fade(background: mean(strip))
            record(
                "title fade: a title that fits has no fade", short.length >= 0 && short.length < 3,
                String(format: "ramp %.1f pt", short.length))
        } else {
            record("title fade: the short title's row is in the sidebar", false)
        }

        // a row mounting with a long title in this row's place, read frame by frame: until its first measure it
        // draws unfaded, then the fade is there whole. reads still on the short title end left of the row's middle
        let fresh = manager.newTab(url: nil, select: false)
        fresh.customName = String(repeating: "\u{2588}", count: 60)
        manager.moveTab(fresh, to: .section(.today), at: 0)
        var reads: [(length: Double, end: Double)] = []
        let mounted = ContinuousClock.now
        while ContinuousClock.now - mounted < .milliseconds(450) {
            reads.append(fade(background: mean(strip)))
            try? await Task.sleep(for: .milliseconds(8))
        }
        manager.close(fresh)
        let ramps = reads.filter { $0.end > Double(row.midX) + 20 }.map(\.length)
        let settled = ramps.last ?? 0
        record(
            "title fade: a row that mounts with a title too long for it gets its fade at once, not eased in",
            ramps.count >= 5 && settled >= 6 && ramps.allSatisfy { $0 <= 1 || $0 >= settled - 1 },
            "ramps \(ramps.map { Int($0) }) of \(reads.count) reads")
        try? await Task.sleep(for: .milliseconds(400))

        if await titled(String(repeating: "\u{2588}", count: 60)) {
            let area = row.insetBy(dx: -8, dy: -8)
            var shot = pixels(area)
            let scale = Double(shot.width) / area.width
            /// luminance at a screen point, y up, read between pixels
            func lum(_ x: Double, _ y: Double) -> Double {
                guard shot.width > 1, x.isFinite, y.isFinite else { return 0 }
                let px = (x - area.minX) * scale - 0.5, py = (area.maxY - y) * scale - 0.5
                let x0 = max(0, min(shot.width - 2, Int(px))), y0 = max(0, min(shot.values.count / shot.width - 2, Int(py)))
                let fx = min(max(px - Double(x0), 0), 1), fy = min(max(py - Double(y0), 0), 1)
                let at = { (x: Int, y: Int) in shot.values[y * shot.width + x] }
                return (at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx) * (1 - fy) + (at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx) * fy
            }
            /// how far from (x, y) along (dx, dy) the luminance first gets halfway from `from` to `to`
            func edge(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, from: Double, to: Double) -> Double {
                let half = (from + to) / 2
                return (1...240).map { Double($0) / 8 }.first { (lum(x + dx * $0, y + dy * $0) - half) * (from - half) <= 0 } ?? .nan
            }
            // the title's fade, the ✕ and the row's end, with the pointer on the title
            pointer(CGPoint(x: row.midX, y: row.midY))
            try? await Task.sleep(for: .milliseconds(700))
            shot = pixels(area)
            let ramp = fade(background: mean(strip))
            let lit = lum(ramp.end + 1, row.midY)
            let span = stride(from: ramp.end + 1, to: Double(row.maxX) - 1, by: 0.125).map { ($0, abs(lum($0, row.midY) - lit)) }
            let peak = span.max { $0.1 < $1.1 }?.1 ?? 0
            let inked = span.filter { $0.1 > peak / 2 }.map(\.0)
            // the bars cross at the ✕'s centre, the only ink on its middle line
            let centre = ((inked.first ?? 0) + (inked.last ?? 0)) / 2
            // the title's ink read between pixels, bridged 1 pt each way over gaps between glyphs (so its fall reads
            // 1 pt late), then where the fade crosses 85% and 15%; its linear ramp runs on from 15% to nothing
            let xs = Array(stride(from: centre - 48, to: centre - 10, by: 0.125))
            let raw = xs.map { abs(lum($0, row.midY) - lit) }
            let ink = raw.indices.map { raw[max(0, $0 - 8)...min(raw.count - 1, $0 + 8)].max() ?? 0 }
            func falls(to share: Double) -> Double {
                guard let i = ink.indices.dropFirst().first(where: { ink[$0] < share * ink[8] }) else { return .nan }
                return xs[i - 1] + 0.125 * (ink[i - 1] - share * ink[8]) / (ink[i - 1] - ink[i]) - 1
            }
            let gone = falls(to: 0.15) + 0.15 * (falls(to: 0.15) - falls(to: 0.85)) / 0.7
            let side = lum(row.maxX + 3, row.midY)
            let end = centre + 6 + edge(centre + 6, row.midY, 1, 0, from: lit, to: side)
            record(
                "close button: the ✕ sits as far from the title's faded end as from the row's end",
                ramp.length >= 6 && abs((centre - gone) - (end - centre)) < 0.5,
                String(format: "title end → ✕ centre %.2f pt · ✕ centre → row end %.2f pt", centre - gone, end - centre))

            // hovered, its box: as far in from the row's top, bottom and end, its corners the row's radius less that
            pointer(CGPoint(x: centre, y: row.midY))
            try? await Task.sleep(for: .milliseconds(700))
            shot = pixels(area)
            let fill = lum(centre + 7, row.midY + 7), plain = lum(centre - 14, row.midY)
            let right = centre + 6 + edge(centre + 6, row.midY, 1, 0, from: fill, to: plain)
            let top = row.midY + 6 + edge(centre, row.midY + 6, 0, 1, from: fill, to: plain)
            let bottom = row.midY - 6 - edge(centre, row.midY - 6, 0, -1, from: fill, to: plain)
            let insets = [
                edge(right, row.midY, 1, 0, from: plain, to: side), edge(centre, top, 0, 1, from: plain, to: side),
                edge(centre, bottom, 0, -1, from: plain, to: side),
            ]
            let rowTop = top + insets[1]
            // along the diagonal a corner's curve sits in by a share of its radius
            let corners = (
                own: edge(right, top, -0.7071, -0.7071, from: plain, to: fill),
                row: edge(right + insets[0], rowTop, -0.7071, -0.7071, from: side, to: plain))
            let ratio = corners.own / corners.row, wanted = (Radius.row - insets[0]) / Radius.row
            pointer(away(from: row))
            try? await Task.sleep(for: .milliseconds(600))
            record(
                "close button: hovered, the ✕'s box sits evenly inside the row, its corners the row's radius less that inset",
                (insets.max() ?? 0) - (insets.min() ?? 0) < 0.5 && abs(ratio - wanted) < 0.12,
                String(
                    format: "insets end %.2f top %.2f bottom %.2f pt · corner %.2f of the row's, want %.2f", insets[0], insets[1],
                    insets[2], ratio, wanted))
        } else {
            record("close button: the long title's row is in the sidebar", false)
        }

        manager.selectedTabID = tab.id
        guard let found = await find("Copy URL", wide: false) else {
            return record("row hover: Copy URL is in view", false, "labelled at \(frames("Copy URL", wide: false, in: root))")
        }
        // each button's 22 pt box: Copy URL's centred on its element, Site settings' 6 pt after it
        let copy = CGRect(x: found.midX - 11, y: found.midY - 11, width: 22, height: 22)
        let site = copy.offsetBy(dx: 28, dy: 0)
        for (label, button) in [("Copy URL", copy), ("Site settings", site)] {
            let shots = await hover(button) { mean(button) }
            record(
                "row hover: hovering \(label) lights it, and leaving puts it out",
                shots.over && abs(shots.on - shots.rest) > 0.01 && abs(shots.after - shots.rest) < 0.01,
                String(
                    format: "pointer over %@ · %.3f → %.3f → %.3f · at %@", "\(shots.over)", shots.rest, shots.on, shots.after,
                    "\(button)"))
        }

        // every point of a button's 36 pt circle is a click on it; past it, the pill opens the address bar.
        // the highlight is the 28 pt circle inside, 4 pt clear of the pill's edge
        func popover() -> NSWindow? { NSApp.windows.first { $0.isVisible && "\(type(of: $0))".contains("Popover") } }
        func dismiss() async {
            if let shown = popover(), let esc = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: shown.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53)
            {
                shown.sendEvent(esc)
            }
            manager.isCommandBarVisible = false
            await settle { manager.addressBarOrigin == nil }
            try? await Task.sleep(for: .milliseconds(300))
        }
        func click(_ screen: CGPoint, right: Bool = false, held: Duration = .zero) async {
            pointer(screen)
            try? await Task.sleep(for: .milliseconds(150))
            for type in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                if type == .leftMouseUp { try? await Task.sleep(for: held) }
                NSEvent.mouseEvent(
                    with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: [.leftMouseDown, .rightMouseDown].contains(type) ? 1 : 0
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        /// how much a hover at `from` changes the points 12 and 16 pt from a button's centre, either side of the inset highlight's edge
        func reach(_ at: (Double) -> CGPoint, off button: CGRect, from: Double = 12) async -> (inner: Double, outer: Double) {
            func read() -> [Double] { [12.0, 16].map { mean(CGRect(origin: at($0), size: .zero).insetBy(dx: -1, dy: -1)) } }
            pointer(away(from: button))
            try? await Task.sleep(for: .milliseconds(400))
            let rest = read()
            pointer(at(from))
            try? await Task.sleep(for: .milliseconds(400))
            let on = read()
            return (abs(on[0] - rest[0]), abs(on[1] - rest[1]))
        }
        let board = NSPasteboard.general
        var misses: [String] = []
        // Copy URL's right side is under Site settings' circle, so each is tried on its outer side
        for (label, button, angles) in [("Copy URL", copy, [90.0, 135, 180, 225, 270]), ("Site settings", site, [270.0, 315, 0, 45, 90])] {
            for (angle, radius) in [(0.0, 0.0)] + angles.map({ ($0, 17.0) }) {
                func at(_ r: Double) -> CGPoint {
                    CGPoint(x: button.midX + r * cos(angle * .pi / 180), y: button.midY + r * sin(angle * .pi / 180))
                }
                if radius > 0 {
                    let lit = await reach(at, off: button)
                    if lit.inner < 0.01 || lit.outer > lit.inner / 3 { misses.append("\(label) \(Int(angle))°: lit \(lit)") }
                }
                let count = board.changeCount
                await click(at(radius))
                let pressed = label == "Copy URL" ? board.changeCount != count : popover() != nil
                let opened = manager.isCommandBarVisible
                if !pressed || opened { misses.append("\(label) \(Int(angle))° r\(Int(radius)): pressed \(pressed) bar \(opened)") }
                await dismiss()
                if popover() != nil { misses.append("\(label) \(Int(angle))°: its panel stayed open") }
            }
        }
        // up and left of Copy URL, clear of its circle and of any neighbour's
        await click(CGPoint(x: copy.midX - 15, y: copy.midY + 15))
        let past = manager.isCommandBarVisible
        manager.isCommandBarVisible = false
        record(
            "url bar: a hover lights a circle clear of the pill's edge, a click out to that edge presses the button, and one past it opens the address bar",
            misses.isEmpty && past, "missed: \(misses) · past the rim opens the bar \(past)")

        // a pinned extension's button, held to the bar's own
        let probe = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-rimprobe-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: probe) }
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Rim Probe", "version": "1.0", "action": ["default_popup": "popup.html"],
        ]).write(to: probe.appendingPathComponent("manifest.json"))
        try? "<html><body>rim</body></html>".write(to: probe.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
        for stale in ExtensionManager.shared.installed where stale.name == "Artemis Rim Probe" { ExtensionManager.shared.remove(stale) }
        if let ext = try? await ExtensionManager.shared.installFromDisk(probe) {
            let wasOn = ExtensionManager.shared.isMasterEnabled
            defer {
                ExtensionManager.shared.remove(ext)
                ExtensionManager.shared.isMasterEnabled = wasOn
            }
            ExtensionManager.shared.isMasterEnabled = true
            ExtensionManager.shared.setEnabled(ext, true)
            ExtensionManager.shared.togglePin(ext)
            let context = ext.context(in: manager.currentProfile.id)
            await settle { context.isLoaded }
            var rims: [String] = []
            if let found = await find("Artemis Rim Probe", wide: false) {
                // its right side is under Copy URL's circle, so its outer side is tried
                for angle in [90.0, 135, 180, 225, 270] {
                    func at(_ r: Double) -> CGPoint {
                        CGPoint(x: found.midX + r * cos(angle * .pi / 180), y: found.midY + r * sin(angle * .pi / 180))
                    }
                    let lit = await reach(at, off: found)
                    if lit.inner < 0.01 || lit.outer > lit.inner / 3 { rims.append("\(Int(angle))°: lit \(lit)") }
                    await click(at(17))
                    let pressed = popover() != nil, opened = manager.isCommandBarVisible
                    if !pressed || opened { rims.append("\(Int(angle))° r17: pressed \(pressed) bar \(opened)") }
                    await dismiss()
                }
            } else {
                rims.append("not in view")
            }
            record(
                "url bar: a pinned extension's highlight is clear of the pill's edge all round, and a click out to that edge opens its popup",
                rims.isEmpty, "missed: \(rims)")
        } else {
            record("url bar: the rim probe extension installs", false)
        }

        func testSharedGlass() async {
            let loads = OSAllocatedUnfairLock(initialState: 0)
            guard let served = serveLoopback("<html><title>Glass</title><body>a</body></html>", seen: { line in
                if line.hasPrefix("GET / ") { loads.withLock { $0 += 1 } }
            }) else { return record("shared glass: a page to go back to", false) }
            defer { close(served.socket) }
            let site = "http://127.0.0.1:\(served.port)/"
            let pages = manager.newTab(select: true, opensBar: false)
            defer { manager.close(pages) }
            func load(_ address: String) async {
                pages.webView.load(URLRequest(url: URL(string: address)!))
                await settle(.seconds(20)) { pages.url?.absoluteString == address && !pages.isLoading }
            }
            for address in [site, site + "#two", site + "#three"] { await load(address) }
            /// what a hover lights straight up from the button's centre
            func lit(_ label: String) async -> (inner: Double, outer: Double) {
                guard let box = await find(label, wide: false) else { return (0, 0) }
                return await reach({ CGPoint(x: box.midX, y: box.midY + $0) }, off: box)
            }
            let alone = await lit("Back")
            pages.goBack()
            await settle { pages.canGoForward }
            try? await Task.sleep(for: .seconds(1))
            var shared: [(String, (inner: Double, outer: Double))] = []
            for label in ["Back", "Forward", "Reload", "Reload Options"] { shared.append((label, await lit(label))) }
            record(
                "shared glass: Back alone lights its whole glass, and buttons sharing one light clear of its edge",
                alone.inner > 0.01 && alone.outer > alone.inner / 2
                    && shared.allSatisfy { $0.1.inner > 0.01 && $0.1.outer < $0.1.inner / 3 },
                "alone \(alone) · shared \(shared)")

            var went: [String?] = []
            for (label, side) in [("Back", -17.0), ("Forward", 17)] {
                guard let box = await find(label, wide: false) else { continue }
                await click(CGPoint(x: box.midX + side, y: box.midY))
                await settle { pages.url?.absoluteString != site + (label == "Back" ? "#two" : "") }
                went.append(pages.url?.absoluteString)
            }
            record("shared glass: a click at the glass's edge still goes back and forward", went == [site, site + "#two"], "\(went)")

            // every menu raised here is closed as it opens; one told as its tracking begins can miss it
            var menus: [[String]] = []
            let opens = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let menu = note.object as? NSMenu else { return }
                    menus.append(menu.items.map(\.title))
                    RunLoop.main.perform(inModes: [.eventTracking, .common]) { MainActor.assumeIsolated { menu.cancelTracking() } }
                }
            }
            defer { NotificationCenter.default.removeObserver(opens) }

            // the strip of Reload's circle beside its arrow, 9 to 18 pt right of its centre
            if let reload = await find("Reload", wide: false), let arrow = await find("Reload Options", wide: false) {
                let strip = { (x: Double) in CGPoint(x: reload.midX + x, y: reload.midY) }
                let lit = await reach(strip, off: reload)
                /// the loads and the menus' titles a click brings
                func brings(_ spot: CGPoint, right: Bool = false, held: Duration = .zero) async -> (loads: Int, menus: [[String]]) {
                    let before = loads.withLock { $0 }
                    menus = []
                    await click(spot, right: right, held: held)
                    await settle(.seconds(2)) { loads.withLock { $0 } != before || !menus.isEmpty }
                    await settle(.seconds(5)) { !pages.isLoading }
                    return (loads.withLock { $0 } - before, menus)
                }
                let pressed = await brings(strip(15)), held = await brings(strip(15), held: .seconds(1))
                record(
                    "shared glass: the side of Reload by its arrow lights and presses Reload, held or not",
                    lit.inner > 0.01 && pressed.loads == 1 && pressed.menus.isEmpty && held.loads == 1 && held.menus.isEmpty,
                    "lit \(lit) · pressed \(pressed) · held \(held)")
                let centre = await brings(strip(0), right: true), side = await brings(strip(15), right: true)
                record(
                    "shared glass: a right-click on Reload does the same by its arrow as at its centre",
                    centre == side, "centre \(centre) · side \(side)")
                var arrows: [[[String]]] = []
                for x in [-7.0, 0, 11] { arrows.append(await brings(CGPoint(x: arrow.midX + x, y: arrow.midY)).menus) }
                record(
                    "shared glass: Reload's arrow opens its menu across its slot and out to the glass's end",
                    arrows.allSatisfy { $0.count == 1 && $0[0].contains("Reload from Origin") }, "\(arrows)")
            } else {
                record("shared glass: Reload and its arrow are in view", false)
            }

            manager.newEasel()
            let easel = manager.selectedTab
            await settle(.seconds(10)) { easel.flatMap { EaselPages.canvas(over: $0) } != nil }
            defer {
                if let id = easel.flatMap({ EaselPages.id(of: $0.url) }) { EaselPages.shared.delete(id, in: EaselPages.folder(of: manager.currentProfile)) }
            }
            // Share is off while an easel is empty
            let filled = manager.dropLink(URL(string: site)!, onRowOf: easel)
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            /// a button in the easel's bars, which hang under the web view, out of its accessibility children
            func inBars(_ label: String) async -> CGRect? {
                var frame: CGRect?
                await settle(.seconds(6)) {
                    let hosts = easel.flatMap { EaselPages.canvas(over: $0) }.map(views) ?? []
                    let now = hosts.filter { "\(type(of: $0))".contains("NSHostingView") }.flatMap { frames(label, wide: false, in: $0) }.first
                    defer { frame = now }
                    return now != nil && now == frame
                }
                return frame
            }
            var rings: [String] = []
            for label in ["Add Pictures…", "Share and Export"] {
                guard let box = await inBars(label) else {
                    rings.append("\(label): not in view")
                    continue
                }
                for angle in [0.0, 90, 180, 270] {
                    let at = { (r: Double) in CGPoint(x: box.midX + r * cos(angle * .pi / 180), y: box.midY + r * sin(angle * .pi / 180)) }
                    let lit = await reach(at, off: box, from: 17)
                    if lit.inner < 0.01 || lit.outer < lit.inner / 2 { rings.append("\(label) \(Int(angle))°: lit \(lit)") }
                }
                menus = []
                await click(CGPoint(x: box.midX - 17, y: box.midY))
                await settle(.seconds(3)) { window.attachedSheet != nil || !menus.isEmpty }
                let panel = window.attachedSheet as? NSOpenPanel
                if label == "Add Pictures…" ? panel == nil : !menus.contains(where: { $0.contains("Copy as Picture") }) {
                    rings.append("\(label): a click in the ring brought sheet \(panel != nil), menus \(menus)")
                }
                panel?.cancel(nil)
                await settle(.seconds(3)) { window.attachedSheet == nil }
            }
            record(
                "shared glass: Add Pictures and Share light and press out to the edge of their glass", filled && rings.isEmpty,
                "filled \(filled) · \(rings)")

            /// how wide a bar's lit first button is, of `count`
            func lit(of count: Int) -> CGFloat {
                func image(_ isOn: Bool) -> NSBitmapImageRep? {
                    ImageRenderer(
                        content: BarGroup {
                            BarButton("circle", "", isOn: isOn) {}
                            if count > 1 { BarButton("circle", "") {} }
                        }
                        .background(.black)
                    ).cgImage.map(NSBitmapImageRep.init)
                }
                guard let on = image(true), let off = image(false) else { return 0 }
                return CGFloat((0..<on.pixelsWide).count { x in
                    (on.colorAt(x: x, y: on.pixelsHigh / 2)?.redComponent ?? 0) - (off.colorAt(x: x, y: off.pixelsHigh / 2)?.redComponent ?? 0) > 0.05
                })
            }
            let widths = [lit(of: 1), lit(of: 2)]
            record("shared glass: an easel bar's one button lights all 38 pt of its glass, one of two its 30 pt face", widths == [38, 30], "\(widths)")
        }

        // VoiceOver's press: the element whose frame holds the button's box
        func element(_ label: String, holding box: CGRect, in node: NSObject, depth: Int = 0) -> NSObject? {
            if ax(node, "accessibilityLabel") as? String == label,
                (ax(node, "accessibilityFrame") as? NSValue)?.rectValue.contains(CGPoint(x: box.midX, y: box.midY)) == true
            {
                return node
            }
            guard depth < 60 else { return nil }
            for case let child as NSObject in ax(node, "accessibilityChildren") as? [Any] ?? [] {
                if let hit = element(label, holding: box, in: child, depth: depth + 1) { return hit }
            }
            return nil
        }
        func press(_ node: NSObject?) -> Bool {
            let press = Selector(("accessibilityPerformPress"))
            return node?.responds(to: press) == true && node?.perform(press) != nil
        }
        pointer(away(from: copy))
        let count = board.changeCount
        let copyPressed = press(element("Copy URL", holding: copy, in: root))
        await settle(.seconds(2)) { board.changeCount != count }
        let copied = board.changeCount != count
        let sitePressed = press(element("Site settings", holding: site, in: root))
        await settle(.seconds(2)) { popover() != nil }
        let panel = popover() != nil
        await dismiss()
        record(
            "url bar: VoiceOver's press works Copy URL and Site settings", copied && panel,
            "Copy URL pressed \(copyPressed) copied \(copied) · Site settings pressed \(sitePressed) panel \(panel)")
        await testSharedGlass()

        // the ✕'s two bars take the ink once where they cross
        let cross = ImageRenderer(
            content: MinusCrossGlyph(isCross: true).foregroundStyle(.white.opacity(0.8)).frame(width: 16, height: 16)
                .background(.black))
        cross.scale = 4
        let canvas = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let image = cross.cgImage { canvas?.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64)) }
        let at = { (x: Int, y: Int) in canvas?.data.map { Double($0.load(fromByteOffset: (y * 64 + x) * 4, as: UInt8.self)) / 255 } ?? 0 }
        // pixels: the crossing, and 2 pt out along one bar
        let centre = at(32, 32), arm = at(40, 40)
        record(
            "close button: the ✕ is one even tone, its crossing no brighter than its arms",
            arm > 0.5 && abs(centre - arm) < 0.03, String(format: "crossing %.3f · arm %.3f", centre, arm))
    }
}
#endif
