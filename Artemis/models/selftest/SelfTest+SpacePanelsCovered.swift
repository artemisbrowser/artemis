// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a window minimised or covered while its spaces slide comes back at rest on the space it was going to
    static func testSpacePanelsCovered(manager: TabManager) async {
        await yieldScreen(emit)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = views(content).first(where: { $0 is PassthroughHostingView<AnyView> }), let top = NSScreen.screens.first?.frame.maxY
        else { return record("covered panels: the window and its sidebar are up", false) }
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        let speed = "spaceTransitionDuration", wasSpeed = UserDefaults.standard.object(forKey: speed)
        manager.isSidebarCollapsed = false
        // out of view takes a covered window 0.1 s and a minimised one 0.6 s
        UserDefaults.standard.set(1.0, forKey: speed)
        let added = (0..<5).map { s in
            Space(
                name: "SelfTest Covered \(s)", icon: "circle.fill",
                appearance: SpaceAppearance(fill: .solid, colors: [RGBA(0.1, 0.05 + 0.14 * Double(s), 0.3)]))
        }
        manager.spaces.append(contentsOf: added)
        for (s, space) in added.enumerated() {
            for t in 0..<(3 + 2 * s) { manager.newTab(url: nil, select: false, in: space, opensBar: false).customName = "Covered \(s) row \(t)" }
        }
        let cover = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.backgroundColor = .darkGray
        defer {
            cover.close()
            if window.isMiniaturized { window.deminiaturize(nil) }
            UserDefaults.standard.set(wasSpeed, forKey: speed)
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { space in added.contains { $0 === space } }
            manager.undo.removeAllActions()
            manager.isSidebarCollapsed = wasCollapsed
        }
        func inView() -> Bool { window.occlusionState.contains(.visible) }
        func land(on space: Space) async {
            becomeKey(window)
            CGWarpMouseCursorPosition(CGPoint(x: window.frame.maxX - 120, y: top - window.frame.midY))
            manager.selectSpace(space)
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .seconds(2))
        }
        await land(on: added[2])
        await settle(.seconds(10)) { added.allSatisfy { manager.builtPanels.contains($0.id) } }
        guard let strip = SpaceStripProbe(in: content), inView(), added.allSatisfy({ manager.builtPanels.contains($0.id) }) else {
            return record("covered panels: the window is in view with every space's panel built", false, "in view \(inView())")
        }
        func shown() -> [NSView] { strip.clip.subviews.filter { !$0.isHidden } }
        func tidies() -> Bool { Mirror(reflecting: strip.clip).descendant("tidying") as? Task<Void, Never> != nil }

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the strip as the window shows it, one byte a pixel
        func picture() -> [UInt8] {
            let frame = window.convertToScreen(strip.clip.convert(strip.clip.bounds, to: nil))
            let area = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
            guard let image = createImage?(area, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue() else { return [] }
            var data = [UInt8](repeating: 0, count: image.width * image.height)
            CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        func unlike(_ a: [UInt8], _ b: [UInt8]) -> Int {
            a.isEmpty || a.count != b.count ? .max : zip(a, b).count { abs(Int($0) - Int($1)) > 16 }
        }
        var rest: [Int: [UInt8]] = [:], noise = 0, apart = Int.max
        for s in [2, 4] {
            await land(on: added[s])
            let first = picture()
            await land(on: added[1])
            apart = min(apart, unlike(first, picture()))
            await land(on: added[s])
            rest[s] = picture()
            noise = max(noise, unlike(first, picture()))
        }
        let limit = max(2 * min(noise, 100_000), 400)
        record(
            "covered panels: a space's picture is the same at each visit and unlike another's",
            noise < .max && apart < .max && apart > 10 * limit, "same but for \(noise) px, others by \(apart) px")

        // half a page, past the quarter that switches
        let flick = Array(repeating: Int32((-0.5 * strip.pitch * 1.3 / 8).rounded()), count: 8)
        for minimises in [true, false] {
            for (move, s) in [("slide", 2), ("jump", 4), ("held swipe", 2)] {
                await yieldScreen(emit)
                await land(on: added[1])
                var swipe: Task<Void, Never>?
                if move == "held swipe" {
                    swipe = Task {
                        await trackpadSwipe(moves: flick, over: host, in: window, every: .milliseconds(8), hold: .milliseconds(1500))
                    }
                    await settle(.seconds(1)) { manager.swipeOrigin != nil && manager.currentSpace === added[s] }
                } else {
                    manager.selectSpace(added[s])
                }
                manager.isCommandBarVisible = false
                try? await Task.sleep(for: .milliseconds(60))
                let at = strip.position(), moving = abs(at - at.rounded()) > 0.001
                if minimises {
                    window.miniaturize(nil)
                } else {
                    cover.setFrame(window.frame.insetBy(dx: -20, dy: -20), display: true)
                    cover.order(.above, relativeTo: window.windowNumber)
                }
                await settle { !inView() }
                let hid = !inView()
                await swipe?.value
                try? await Task.sleep(for: .seconds(2))
                let rests = !tidies() && shown().count == 1
                if minimises { window.deminiaturize(nil) } else { cover.orderOut(nil) }
                await settle { inView() }
                becomeKey(window)
                try? await Task.sleep(for: .seconds(1))

                let index = manager.spaces.firstIndex { $0 === added[s] } ?? -1, page = Double(index)
                let slot = shown().last?.layer.map { abs($0.sublayerTransform.m41) / strip.pitch } ?? -1
                let placed = manager.currentSpace === added[s] && shown() == [strip.clip.subviews.last] && abs(slot - page) < 0.01
                    && abs(strip.position() - page) < 0.01 && manager.spacePagePosition == page && manager.backdropPosition == page
                let masked = strip.clip.layer?.mask != nil, off = unlike(rest[s] ?? [], picture())
                let way = minimises ? "minimised" : "covered", held = manager.swipeOrigin != nil
                record(
                    "covered panels: a window \(way) during a \(move) comes back at rest on the space it was going to",
                    moving && hid && rests && placed && !masked && off <= limit,
                    "hidden at \(at) (moving \(moving), out of view \(hid)), rested there \(rests), swipe still held \(held), "
                        + "on \(manager.currentSpace.name) at \(strip.position()) of \(page), panel at \(slot), \(shown().count) shown, "
                        + "mask \(masked), \(off) px off, limit \(limit)")
            }
        }
    }
}
#endif
