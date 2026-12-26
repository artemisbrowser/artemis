// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

private final class LayoutCounter: NSHostingView<AnyView> {
    var layouts = 0

    override func layout() {
        layouts += 1
        super.layout()
    }
}

extension SelfTest {
    /// the space dots at the sidebar's foot follow selection, hover, a tab dragged over them, a reorder, ⌃ held,
    /// edits to the space they draw, and offer their context menu; read off the accessibility tree, the tooltip and pixels
    static func testSpaceDots(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let top = NSScreen.screens.first?.frame.maxY,
            let root = window.contentView
        else { return record("space dots: the window is up", false) }
        let origin = manager.currentSpace
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let names = ["Dot A", "Dot B", "Dot C"]
        let made = zip(names, ["🍋", "🫐", "🥝"]).map { name, icon in
            manager.createSpace(name: name, icon: icon, appearance: origin.appearance, profileID: origin.profileID)
        }
        defer {
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin)
            manager.isSidebarCollapsed = wasCollapsed
        }
        manager.selectSpace(made[0])
        becomeKey(window)
        try? await Task.sleep(for: .milliseconds(800))

        func ax(_ node: NSObject?, _ key: String) -> Any? {
            node?.responds(to: Selector(key)) == true ? node?.value(forKey: key) : nil
        }
        /// the frame, in screen points y up, of the dot labelled `name`
        func dot(_ name: String, in node: NSObject? = nil, depth: Int = 0) -> CGRect? {
            let node = node ?? root
            if ax(node, "accessibilityLabel") as? String == name,
                let frame = (ax(node, "accessibilityFrame") as? NSValue)?.rectValue, frame.width < 60
            {
                return frame
            }
            guard depth < 60 else { return nil }
            for child in ax(node, "accessibilityChildren") as? [Any] ?? [] {
                if let child = child as? NSObject, let hit = dot(name, in: child, depth: depth + 1) { return hit }
            }
            return nil
        }
        /// the dot's width once two reads 40 ms apart agree, so a dot mid-spring isn't caught
        func width(_ name: String) async -> CGFloat {
            var last: CGFloat = -1
            var w: CGFloat = 0
            await settle {
                try? await Task.sleep(for: .milliseconds(40))
                w = dot(name)?.width ?? 0
                defer { last = w }
                return abs(w - last) < 0.5
            }
            return w
        }
        guard names.allSatisfy({ dot($0) != nil }) else { return record("space dots: each dot is in the accessibility tree", false) }

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// the RGBA bytes of `rect`, in screen points y up
        func pixels(_ rect: CGRect) -> [UInt8] {
            let flipped = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            guard let image = createImage?(flipped, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue(),
                image.width > 0
            else { return [] }
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        /// how many pixels of two reads differ by more than 8/255 in a channel
        func changed(_ a: [UInt8], _ b: [UInt8]) -> Int {
            guard a.count == b.count else { return -1 }
            return stride(from: 0, to: a.count, by: 4).filter { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 8 } }.count
        }
        /// how far the dot's centre stands off the sidebar just above it, in mean luminance
        func ink(_ name: String) -> Double {
            guard let frame = dot(name) else { return -1 }
            func luma(_ at: CGPoint) -> Double {
                let data = pixels(CGRect(x: at.x - 1.5, y: at.y - 1.5, width: 3, height: 3))
                let values = stride(from: 0, to: data.count, by: 4).map {
                    (0.2126 * Double(data[$0]) + 0.7152 * Double(data[$0 + 1]) + 0.0722 * Double(data[$0 + 2])) / 255
                }
                return values.reduce(0, +) / Double(max(values.count, 1))
            }
            return abs(luma(CGPoint(x: frame.midX, y: frame.midY)) - luma(CGPoint(x: frame.midX, y: frame.maxY + 8)))
        }
        func brightest() -> String? { names.max { ink($0) < ink($1) } }

        // selection: the selected dot carries the most ink, and the ink follows a switch
        let firstLit = brightest()
        manager.selectSpace(made[2])
        var lit: String?
        await settle { lit = brightest(); return lit == names[2] }
        record("space dots: the selected dot is the brightest, and follows a switch", firstLit == names[0] && lit == names[2],
               "\(firstLit ?? "nil") then \(lit ?? "nil")")

        // hover: the real pointer over a dot grows it into its icon and shows its tooltip
        func pointer(_ screen: CGPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
        }
        let away = CGPoint(x: window.frame.maxX - 120, y: window.frame.midY)
        func hover(_ name: String) async -> String? {
            guard let frame = dot(name) else { return nil }
            pointer(away)
            try? await Task.sleep(for: .milliseconds(300))
            pointer(CGPoint(x: frame.midX, y: frame.midY))
            var tip: String?
            await settle { tip = manager.tooltipState.active?.text; return tip != nil }
            return tip
        }
        let rest = await width(names[1])
        let tip = await hover(names[1])
        let grown = await width(names[1])
        // the expanded icon, as the pointer shows it
        let iconRect = dot(names[1]) ?? .zero
        let iconBefore = pixels(iconRect)
        made[1].icon = "🍇"
        var iconChange = 0
        await settle { iconChange = changed(iconBefore, pixels(iconRect)); return iconChange > 10 }
        pointer(away)
        let after = await width(names[1])
        record("space dots: hover grows a dot and shows its name",
               rest < 20 && grown > 20 && after < 20 && tip?.hasPrefix(names[1]) == true,
               "\(rest) → \(grown) → \(after), tip \(tip ?? "nil")")
        record("space dots: a new icon redraws the hovered dot", iconChange > 10, "\(iconChange) px")

        // a rename reaches the dot's label and tooltip
        made[1].name = "Dot Bee"
        var relabelled = false
        await settle { relabelled = dot("Dot Bee") != nil; return relabelled }
        let renamedTip = await hover("Dot Bee")
        pointer(away)
        record("space dots: a rename reaches the dot and its tooltip", relabelled && renamedTip?.hasPrefix("Dot Bee") == true,
               "tip \(renamedTip ?? "nil")")
        let shown = [names[0], "Dot Bee", names[2]]

        // a tab dragged over a dot grows it
        await settle { SpaceDotsProbe.drags.object(forKey: manager) != nil }
        guard let drag = SpaceDotsProbe.drags.object(forKey: manager) else { return record("space dots: the sidebar's drag is reachable", false) }
        let carried = manager.newTab(select: false, opensBar: false)
        defer { if manager.tabs.contains(where: { $0 === carried }) { manager.close(carried) } }
        var targeted: CGFloat = 0
        if let frame = drag.spaceDropFrames[made[0].id] {
            drag.begin(carried, fromEssentials: false, at: CGPoint(x: frame.midX, y: frame.minY - 200), grab: CGSize(width: 40, height: 14))
            drag.location = CGPoint(x: frame.midX, y: frame.midY)
            targeted = await width(names[0])
            drag.location = CGPoint(x: frame.midX, y: frame.minY - 200)
            drag.end()
        }
        let released = await width(names[0])
        record("space dots: a tab dragged over a dot grows it", targeted > 20 && released < 20, "\(targeted) → \(released)")

        // a reorder: the model's order reaches the row
        func order() -> [String] { shown.compactMap { name in dot(name).map { (name, $0.minX) } }.sorted { $0.1 < $1.1 }.map(\.0) }
        let before = order()
        manager.moveSpace(made[0], to: manager.spaces.firstIndex { $0 === made[2] } ?? 0)
        var moved: [String] = []
        await settle { moved = order(); return moved.last == names[0] }
        record("space dots: a reorder moves the dots", before == shown && moved.last == names[0], "\(before) → \(moved)")

        // ⌃ alone held: the dots turn into their numbers, and back on release
        func flags(_ modifiers: NSEvent.ModifierFlags) {
            NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: 59
            ).map { NSApp.sendEvent($0) }
        }
        let rowRect = shown.compactMap { dot($0) }.reduce(CGRect.null) { $0.union($1) }
        try? await Task.sleep(for: .milliseconds(400))
        let plain = pixels(rowRect)
        flags(.control)
        var numbered = 0
        await settle { numbered = changed(plain, pixels(rowRect)); return numbered > 20 }
        flags([])
        var left = 0
        await settle { left = changed(plain, pixels(rowRect)); return left == 0 }
        record("space dots: ⌃ held numbers the dots, and release clears them", numbered > 20 && left == 0,
               "\(numbered) px changed, \(left) px left")

        // the context menu offers edit and delete
        var titles: [String] = []
        if let frame = dot(names[2]) {
            let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            var view = root.hitTest(root.convert(point, from: nil))
            while let current = view, titles.isEmpty {
                titles = click.flatMap { current.menu(for: $0) }?.items.map(\.title) ?? []
                view = current.superview
            }
        }
        record("space dots: the context menu offers edit and delete",
               titles.contains("Edit Space…") && titles.contains("Delete Space…"), "\(titles)")

        // a switch: the row's fades run in Core Animation, so its host lays out for the change, not for each frame
        let row = LayoutCounter(
            rootView: AnyView(SpaceSwitcher().environment(manager).environment(SidebarDragState()).environment(TooltipState())))
        row.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        let holder = NSWindow(contentRect: row.frame, styleMask: .borderless, backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentView = row
        holder.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        let drawn = row.layouts
        manager.selectSpace(made[1])
        try? await Task.sleep(for: .milliseconds(600))
        let layouts = row.layouts - drawn
        row.rootView = AnyView(EmptyView())
        SpaceDotsProbe.drags.setObject(drag, forKey: manager)
        record("space dots: a switch lays the row out for the change, not for each frame",
               drawn > 0 && (1..<8).contains(layouts), "\(layouts) layouts, \(drawn) before it")

        // Switching speed at 0 ms: a fade over within a frame, and not 0, which Core Animation takes for its default
        let speed = "spaceTransitionDuration", wasSpeed = UserDefaults.standard.object(forKey: speed)
        UserDefaults.standard.set(0.0, forKey: speed)
        let least = CABasicAnimation.spaceFade("opacity", under: .easeInOut).duration
        UserDefaults.standard.set(wasSpeed, forKey: speed)
        record("space dots: at 0 ms a switch's fade is over within a frame", least > 0 && least < 0.008, "\(least) s")
    }
}
#endif
