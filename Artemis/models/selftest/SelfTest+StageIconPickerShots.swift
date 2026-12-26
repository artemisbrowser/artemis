// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// diag only: the icon picker over the space editor through shotd, Dark and Light, and one clip of it in use
    static func stageIconPickerShots(manager: TabManager) async {
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed, hadAppearance = NSApp.appearance
        let requests = URL.homeDirectory.appending(path: ".cache/artemis/orch/shotreq")
        let out = URL.homeDirectory.appending(path: ".cache/artemis/discord-shots/newlook")
        let space = manager.createSpace(
            name: "Uni work", icon: "star", appearance: SpacePreset.all[3].appearance, profileID: manager.currentProfile.id)
        manager.isSidebarCollapsed = false
        var missed: [String] = []
        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label { return element }
            guard depth < 60 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func holder(_ label: String) -> NSWindow? { NSApp.windows.first { $0.contentView.flatMap { control(label, in: $0) } != nil } }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func capture(_ name: String, _ rect: CGRect, seconds: Int? = nil, during: (@MainActor () async -> Void)? = nil) async {
            let file = out.appending(path: "\(name).\(seconds == nil ? "png" : "mov")"), request = requests.appending(path: "newlook-\(name)")
            let top = NSScreen.screens[0].frame.maxY - rect.maxY
            // the recorder saves no clip over an old one
            try? FileManager.default.removeItem(at: file)
            let spec = "\(Int(rect.minX)),\(Int(top)),\(Int(rect.width)),\(Int(rect.height)) \(file.path)" + (seconds.map { " \($0)" } ?? "")
            try? spec.write(to: request, atomically: true, encoding: .utf8)
            let done = URL(filePath: request.path + ".done"), failed = URL(filePath: request.path + ".err")
            await settle(.seconds(10)) { !FileManager.default.fileExists(atPath: request.path) }
            guard !FileManager.default.fileExists(atPath: request.path) else {
                try? FileManager.default.removeItem(at: request)
                return missed.append("\(name) not taken")
            }
            if let during {
                try? await Task.sleep(for: .seconds(2))
                await during()
            }
            await settle(.seconds(40)) { [done, failed].contains { FileManager.default.fileExists(atPath: $0.path) } }
            if !FileManager.default.fileExists(atPath: done.path) {
                missed.append("\(name) \((try? String(contentsOf: failed, encoding: .utf8)) ?? "no answer")")
            }
            for answer in [done, failed] { try? FileManager.default.removeItem(at: answer) }
        }

        NSApp.appearance = NSAppearance(named: .darkAqua)
        manager.editSpacePending = space.id
        await settle { holder("Discard changes") != nil }
        _ = holder("Choose Icon")?.contentView.flatMap { control("Choose Icon", in: $0) }?.perform(Selector(("accessibilityPerformPress")))
        await settle { holder("Suggested") != nil }
        try? await Task.sleep(for: .seconds(1))
        guard let picker = holder("Suggested"), let editor = holder("Discard changes"), let content = picker.contentView else {
            return record("icon picker shots: the picker opens from the space editor", false)
        }
        let area = picker.frame.union(editor.frame).insetBy(dx: -16, dy: -16).intersection(NSScreen.screens[0].visibleFrame)

        let backdrop = NSWindow(contentRect: area.insetBy(dx: -60, dy: -60), styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.backgroundColor = NSColor(white: 0.16, alpha: 1)
        if let window = editor.parent ?? NSApp.mainWindow { backdrop.order(.below, relativeTo: window.windowNumber) }
        defer { backdrop.close() }

        var at = CGPoint(x: picker.frame.midX, y: picker.frame.minY + 60)
        func mouse(_ type: NSEvent.EventType) {
            CGWarpMouseCursorPosition(CGPoint(x: at.x, y: NSScreen.screens[0].frame.maxY - at.y))
            NSEvent.mouseEvent(
                with: type, location: picker.convertPoint(fromScreen: at), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: picker.windowNumber, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ).map(picker.sendEvent)
        }
        func move(to end: CGPoint, _ steps: Int = 40) async {
            let start = at
            for step in 1...steps {
                let t = Double(step) / Double(steps), eased = t * t * (3 - 2 * t)
                at = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
                mouse(.mouseMoved)
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
        /// a group's name is on its heading and on its button in the bar
        func click(_ label: String, below top: CGFloat = 0) async {
            func frames(_ element: NSObject, depth: Int = 0) -> [CGRect] {
                func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
                let mine = ax("accessibilityLabel") as? String == label ? (ax("accessibilityFrame") as? NSValue)?.rectValue : nil
                guard depth < 60 else { return [] }
                return [mine].compactMap(\.self) + (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { frames($0, depth: depth + 1) }
            }
            guard let frame = frames(content).first(where: { top == 0 || $0.midY < top && picker.frame.contains($0) }) else {
                return missed.append("no \(label)")
            }
            await move(to: CGPoint(x: frame.midX, y: frame.midY))
            mouse(.leftMouseDown)
            mouse(.leftMouseUp)
            try? await Task.sleep(for: .milliseconds(900))
        }
        func type(_ text: String) async {
            guard let field = all(content).compactMap({ $0 as? NSTextField }).first(where: \.isEditable) else { return missed.append("no search field") }
            picker.makeFirstResponder(field)
            for letter in text {
                (picker.firstResponder as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(90))
            }
        }

        await capture("picker-dark", area)
        let before = space.icon
        await capture("picker-clip", area, seconds: 26) {
            let list = CGPoint(x: picker.frame.minX + 34, y: picker.frame.maxY - 158)
            await move(to: list)
            await click("graduationcap fill")
            let scroll = all(content).compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height }
            for _ in 0..<120 {
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -9, wheel2: 0, wheel3: 0)
                    .flatMap(NSEvent.init(cgEvent:)).map { scroll?.scrollWheel(with: $0) }
                try? await Task.sleep(for: .milliseconds(12))
            }
            await click("Travel & Home", below: picker.frame.minY + 70)
            await click("Health & Sport", below: picker.frame.minY + 70)
            if let kinds = all(content).compactMap({ $0 as? NSSegmentedControl }).first {
                kinds.selectedSegment = 1
                kinds.sendAction(kinds.action, to: kinds.target)
            }
            try? await Task.sleep(for: .milliseconds(900))
            await type("late night music")
        }
        record("icon picker shots: a click on a cell picks it", space.icon != before, "\(before) then \(space.icon)")
        await capture("picker-search", area)
        NSApp.appearance = NSAppearance(named: .aqua)
        await click("Clear")
        try? await Task.sleep(for: .seconds(1))
        await capture("picker-light", area)
        record("icon picker shots: every picture is taken", missed.isEmpty, missed.joined(separator: "; "))

        for _ in 0..<2 {
            NSApp.keyWindow?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            try? await Task.sleep(for: .milliseconds(300))
        }
        NSApp.appearance = hadAppearance
        manager.deleteSpace(space)
        manager.selectSpace(home)
        manager.isSidebarCollapsed = wasCollapsed
        manager.undo.removeAllActions()
    }
}
#endif
