// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// ⌘ held alone fans the ⌘T bar's scopes out of its magnifier; ⌘ chords pass through untouched
    static func testCommandBarScopes(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("bar scopes: the window is up", false)
        }
        func barHost(in view: NSView) -> CommandBarHost? {
            view as? CommandBarHost ?? view.subviews.lazy.compactMap { barHost(in: $0) }.first
        }
        func post(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, _ characters: String, _ code: UInt16) {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        func flags(_ held: NSEvent.ModifierFlags) { post(.flagsChanged, held, "", held.contains(.shift) ? 56 : 55) }
        func chord(_ characters: String, _ code: UInt16) {
            post(.keyDown, .command, characters, code)
            post(.keyUp, .command, characters, code)
        }
        func click(_ point: CGPoint, in host: CommandBarHost) {
            let at = host.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: at, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        func open(_ text: String = "") async {
            manager.isCommandBarVisible = false
            becomeKey(window)
            try? await Task.sleep(for: .milliseconds(400))
            manager.openNewTabBar()
            await settle { barHasKeyboard(window) }
            field()?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            try? await Task.sleep(for: .milliseconds(300))
        }
        let pause = Duration.milliseconds(700)

        await open()
        guard let host = barHost(in: content) else { return record("bar scopes: the bar is up", false) }
        let bar = host.barRect
        let fieldWidth = field().map { $0.convert($0.bounds, to: nil).width } ?? 0
        record(
            "bar scopes: ⌘T opens the field at the bar's whole width, with no scope buttons beside it",
            fieldWidth > bar.width - 48 - CommandBar.textLeading - 30, "field \(Int(fieldWidth)) of bar \(Int(bar.width))")

        /// four separate round buttons equally far from the magnifier, clear of the field and its rows, and lower than the
        /// field's top only leading-wards of it; read once the pop's spring tail stops moving them
        func fanned() async -> (ok: Bool, note: String) {
            var last = CommandBar.scopeFrames
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if CommandBar.scopeFrames == last { break }
                last = CommandBar.scopeFrames
            }
            let frames = CommandBar.scopeFrames
            let eye = CommandBar.magnifierFrame
            let field = CommandBar.fieldFrame
            let radii = frames.map { hypot($0.midX - eye.midX, $0.midY - eye.midY) }
            let apart = frames.indices.allSatisfy { i in
                frames.indices.allSatisfy { j in
                    i == j || hypot(frames[i].midX - frames[j].midX, frames[i].midY - frames[j].midY) > frames[i].width
                }
            }
            // past the 6 pt within which the field's glass would hold them
            let clear = frames.allSatisfy { !$0.intersects(field.insetBy(dx: -6, dy: -6)) }
            let over = frames.allSatisfy { $0.maxY <= field.minY || $0.maxX <= field.minX }
            let ok =
                frames.allSatisfy { $0.width >= 48 && host.bounds.contains($0) } && apart && clear && over
                && radii.max()! - radii.min()! < 2
            let spots = frames.map { "(\(Int($0.midX - eye.midX)),\(Int($0.midY - eye.midY)))" }.joined(separator: " ")
            return (CommandBar.poppedOut && ok, "out \(CommandBar.poppedOut), apart \(apart), clear \(clear), over or leading \(over), field \(Int(field.height)) tall, radii \(radii.map { String(format: "%.1f", $0) }), from magnifier \(spots), host \(Int(host.bounds.width))×\(Int(host.bounds.height))")
        }
        func center(_ mode: CommandScope) -> CGPoint {
            let frame = CommandBar.scopeFrames[CommandScope.allCases.firstIndex(of: mode) ?? 0]
            return CGPoint(x: frame.midX, y: frame.midY)
        }

        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        /// `area`, in the host's points, as RGBA bytes row by row from its top
        func capture(_ area: CGRect) -> (width: Int, bytes: [UInt8]) {
            let screen = window.convertToScreen(host.convert(area, to: nil))
            let flipped = CGRect(
                x: screen.minX, y: NSScreen.screens[0].frame.maxY - screen.maxY, width: screen.width, height: screen.height)
            guard let image = createImage?(flipped, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue(),
                let context = CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return (0, []) }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return (0, []) }
            return (image.width, Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4)))
        }
        func pixelLuma(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Double {
            (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255
        }
        /// the luma of `area`, in the host's points, row by row from its top
        func luma(_ area: CGRect) -> (width: Int, values: [Double]) {
            let shot = capture(area)
            let bytes = shot.bytes
            return (shot.width, (0..<bytes.count / 4).map { pixelLuma(bytes[$0 * 4], bytes[$0 * 4 + 1], bytes[$0 * 4 + 2]) })
        }
        /// how blue the symbol in `area` is drawn: over the pixels well off the area's median luma, the median of blue
        /// less red
        func blueness(_ area: CGRect) -> Double {
            let bytes = capture(area).bytes
            let pixels = (0..<bytes.count / 4).map { (pixelLuma(bytes[$0 * 4], bytes[$0 * 4 + 1], bytes[$0 * 4 + 2]), $0 * 4) }
            guard !pixels.isEmpty else { return .nan }
            let median = pixels.map(\.0).sorted()[pixels.count / 2]
            let ink = pixels.filter { abs($0.0 - median) > 0.12 }.map { (Double(bytes[$0.1 + 2]) - Double(bytes[$0.1])) / 255 }.sorted()
            return ink.isEmpty ? .nan : ink[ink.count / 2]
        }
        func middle(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
        func square(_ point: CGPoint) -> CGRect { CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24) }

        // the field's leading end, inside its rim's refraction, over the caret's blink
        let face = CommandBar.fieldFrame
        let end = CGRect(x: face.minX, y: face.minY, width: face.height * 2, height: face.height)
        let still = luma(end)
        let outline = Capsule().path(in: face.insetBy(dx: 10, dy: 10))
        let inside = still.values.indices.filter { index in
            let scale = CGFloat(still.width) / end.width
            return outline.contains(CGPoint(
                x: end.minX + (CGFloat(index % still.width) + 0.5) / scale, y: end.minY + (CGFloat(index / still.width) + 0.5) / scale))
        }
        var (low, high) = (still.values, still.values)
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(100))
            let now = luma(end).values
            guard now.count == low.count else { continue }
            for index in inside { (low[index], high[index]) = (min(low[index], now[index]), max(high[index], now[index])) }
        }
        /// for a second: the most pixels of the field's end one capture changed, the captures that caught a moving
        /// scope over the field, and when each scope first moved off its spot in `spots`
        func watch(from spots: [CGPoint]) async -> (changed: Int, caught: Int, moved: [Double]) {
            var (changed, caught) = (0, 0)
            var moved = [Double](repeating: .infinity, count: spots.count)
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 1 {
                let now = luma(end).values
                let frames = CommandBar.drawnFrames
                for index in frames.indices where moved[index] == .infinity {
                    let at = middle(frames[index])
                    if hypot(at.x - spots[index].x, at.y - spots[index].y) > 4 { moved[index] = CACurrentMediaTime() - start }
                }
                if frames.indices.contains(where: { moved[$0] < .infinity && frames[$0].intersects(face.insetBy(dx: 4, dy: 4)) }) {
                    caught += 1
                }
                if now.count == low.count {
                    changed = max(changed, inside.count { now[$0] < low[$0] - 0.08 || now[$0] > high[$0] + 0.08 })
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            return (changed, caught, moved)
        }
        flags(.command)
        let out = await watch(from: CommandBar.drawnFrames.map(middle))
        _ = await fanned()
        let rest = CommandBar.scopeFrames.map(middle)
        let shown = rest.map { luma(square($0)).values }
        flags([])
        let back = await watch(from: CommandBar.drawnFrames.map(middle))
        func differing(_ up: [Double], _ down: [Double]) -> Int { zip(up, down).count { abs($0 - $1) > 0.08 } }
        let gone = rest.map { luma(square($0)).values }
        let seen = zip(shown, gone).allSatisfy { (up: [Double], down: [Double]) -> Bool in
            !up.isEmpty && up.count == down.count && differing(up, down) > up.count / 20
        }
        let covered = !inside.isEmpty && out.caught > 0 && back.caught > 0 && max(out.changed, back.changed) < inside.count / 100
        record(
            "bar scopes: nothing is drawn over the field's text and icon while the scopes bud out of its glass and back, and they show once out",
            covered && seen,
            "pixels changed under the field \(out.changed) out, \(back.changed) back, of \(inside.count); captures over the field \(out.caught) out, \(back.caught) back; shown once out \(seen)")
        /// every scope moved, none before the one ahead of it, and the last after the first
        func upward(_ times: [Double]) -> Bool {
            times.allSatisfy(\.isFinite) && zip(times, times.dropFirst()).allSatisfy { $0 <= $1 } && times.first! < times.last!
        }
        func order(_ times: [Double]) -> String { times.map { $0.isFinite ? "\(Int($0 * 1000))" : "never" }.joined(separator: " ") }
        record(
            "bar scopes: the bottom scope leaves first and the top one last; folding, the top one goes back first",
            upward(Array(out.moved.reversed())) && upward(back.moved),
            "ms to move, Tabs to Spaces: out \(order(out.moved)), back \(order(back.moved))")

        let before = CommandBar.popOuts
        flags(.command)
        try? await Task.sleep(for: pause)
        let fan = await fanned()
        record(
            "bar scopes: ⌘ held alone spreads the four scopes as separate buttons on an arc round the magnifier, equally far, over the field or leading-wards of it and clear of it",
            fan.ok && CommandBar.popOuts == before + 1 && host.reachRect.contains(center(.tabs)), fan.note)

        let four = CommandBar.scopeFrames.map(middle)
        let eye = middle(CommandBar.magnifierFrame)
        func slot(_ mode: CommandScope) -> Int { CommandScope.allCases.firstIndex(of: mode) ?? 0 }
        /// degrees counter-clockwise from trailing, round the magnifier
        func angle(_ point: CGPoint) -> Double {
            let degrees = atan2(eye.y - point.y, point.x - eye.x) * 180 / .pi
            return degrees < 0 ? degrees + 360 : degrees
        }
        /// along the ring, from where it crosses the field's top to where it crosses the bar's leading edge, below the
        /// field as if rows showed, every gap is the same: bar to scope, scope to scope and scope to bar
        func spaced(without home: CommandScope?) -> (ok: Bool, note: String) {
            let points = CommandScope.allCases.filter { $0 != home }.map { middle(CommandBar.scopeFrames[slot($0)]) }
            let field = CommandBar.fieldFrame
            let radii = points.map { hypot($0.x - eye.x, $0.y - eye.y) }
            let ring = radii.reduce(0, +) / Double(radii.count)
            let top = asin((eye.y - field.minY) / ring) * 180 / .pi
            let leading = 180 + acos((eye.x - field.minX) / ring) * 180 / .pi
            let half = 2 * asin(CommandBar.scopeFrames[0].width / 4 / ring) * 180 / .pi
            let sides: [Double] = points.map(angle).flatMap { [$0 - half, $0 + half] }
            let edges: [Double] = [top] + sides + [leading]
            let gaps: [Double] = stride(from: 0, to: edges.count, by: 2).map { edges[$0 + 1] - edges[$0] }
            let bar = CGRect(x: field.minX, y: field.minY, width: field.width, height: 10_000)
            let clearance: [Double] = [points.first!, points.last!].map { point in
                let dx: Double = max(bar.minX - point.x, 0, point.x - bar.maxX)
                let dy: Double = max(bar.minY - point.y, 0)
                return hypot(dx, dy) - CommandBar.scopeFrames[0].width / 2
            }
            return (
                radii.allSatisfy { abs($0 - ring) < 1 } && gaps.max()! - gaps.min()! < 0.5 && clearance.allSatisfy { $0 > 6 },
                "gaps along the ring \(gaps.map { String(format: "%.2f", $0) })°, at \(points.map { String(format: "%.1f", angle($0)) })°, radius \(String(format: "%.2f", ring)), end scopes \(clearance.map { String(format: "%.1f", $0) }) pt off the bar"
            )
        }
        let ringFour = spaced(without: nil)
        record(
            "bar scopes: with no scope picked, the four sit on the ring with every gap along it the same, the bar's edges included",
            ringFour.ok, ringFour.note)
        func glyph(_ point: CGPoint) -> CGRect { CGRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20) }
        typealias Flown = (first: [Double], before: [Double], after: [Double], inks: [(ink: Double, onField: Bool)])
        /// a pick with the fan out: the icon's square before it and just before and after the flight hands it over, and
        /// how blue `moving` is drawn, and whether over the field, at each capture up to the handover
        func flown(_ moving: CommandScope, _ pick: () -> Void) async -> Flown {
            let icon = square(eye)
            let first = luma(icon).values
            let landed = CommandBar.landed
            pick()
            var shots: [(at: CFTimeInterval, values: [Double], ink: (ink: Double, onField: Bool))] = []
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 1 {
                let centre = middle(CommandBar.drawnFrames[slot(moving)])
                let ink = (blueness(glyph(centre)), CommandBar.fieldFrame.contains(centre))
                shots.append((CACurrentMediaTime(), luma(icon).values, ink))
                try? await Task.sleep(for: .milliseconds(4))
            }
            let handover = CommandBar.landed
            guard handover > landed else { return (first, [], [], []) }
            return (
                first, shots.last { $0.at < handover - 0.03 }?.values ?? [],
                shots.first { $0.at > handover + 0.08 }?.values ?? [], shots.filter { $0.at < handover }.map(\.ink)
            )
        }
        /// the scope's symbol lands centred on the field's icon at its size, the field then shows it, and the square
        /// looks the same across the handover and unlike before the pick
        func landed(_ mode: CommandScope, _ shots: Flown) -> (ok: Bool, note: String) {
            let symbol = CommandBar.symbolFrames[slot(mode)]
            let size = 50 * 17 / 18.0
            let centred = abs(symbol.midX - eye.x) < 0.5 && abs(symbol.midY - eye.y) < 0.5 && abs(symbol.width - size) < 0.5
            let shown = CommandBar.iconSymbol == mode.symbol
            let across = shots.before.count == shots.after.count && !shots.after.isEmpty ? differing(shots.before, shots.after) : -1
            let from = shots.first.count == shots.after.count && !shots.after.isEmpty ? differing(shots.first, shots.after) : -1
            let count = shots.after.count
            let seamless = across >= 0 && across < count / 50 && from > count / 20
            return (
                manager.commandBarScope == mode && centred && shown && seamless,
                "symbol at (\(String(format: "%.1f", symbol.midX - eye.x)),\(String(format: "%.1f", symbol.midY - eye.y))) from the icon, \(String(format: "%.1f", symbol.width)) of \(String(format: "%.1f", size)) wide, icon \(CommandBar.iconSymbol), pixels changed across the handover \(across), since the pick \(from), of \(count)"
            )
        }

        let historyIn = await flown(.history) { click(four[slot(.history)], in: host) }
        let history = landed(.history, historyIn)
        record(
            "bar scopes: a scope picked with the fan out flies into the field and its symbol lands as the field's icon, in the magnifier's place",
            history.ok, history.note)
        _ = await fanned()
        let tint = blueness(glyph(eye))
        let plain = blueness(glyph(middle(CommandBar.scopeFrames[slot(.actions)])))
        let three = spaced(without: .history)
        record(
            "bar scopes: with one scope in the field, the other three sit on the ring with every gap along it the same, the bar's edges included",
            three.ok, three.note)
        let historyOut = await flown(.history) { chord("1", 18) }
        let tabsIn = landed(.tabs, historyOut)
        _ = await fanned()
        let returned = middle(CommandBar.scopeFrames[slot(.history)])
        let again = spaced(without: .tabs)
        record(
            "bar scopes: ⌘1 with the fan out flies Tabs into the field and sends History back out of it to its spot on the ring",
            tabsIn.ok && again.ok && CommandBar.poppedOut,
            "\(tabsIn.note); History at (\(Int(returned.x - eye.x)),\(Int(returned.y - eye.y))), \(again.note)")
        /// over the glass the scope ends on, where only its colour changes what it looks like: the median blue of the
        /// first and last thirds of its captures before the handover
        func turn(_ inks: [(ink: Double, onField: Bool)], onField: Bool) -> (from: Double, to: Double, all: [Double]) {
            let side = inks.filter { $0.onField == onField && !$0.ink.isNaN }.map(\.ink)
            guard side.count >= 6 else { return (.nan, .nan, side) }
            let third = side.count / 3
            return (side.prefix(third).sorted()[third / 2], side.suffix(third).sorted()[third / 2], side)
        }
        let into = turn(historyIn.inks, onField: true)
        let outOf = turn(historyOut.inks, onField: false)
        let quarter: Double = (tint - plain) / 4
        record(
            "bar scopes: a scope's colour turns while it travels, its blue climbing over the field flying in and draining over the ring flying out",
            quarter > 0.02 && into.to - into.from > quarter && outOf.from - outOf.to > quarter,
            "blue less red: field's tint \(String(format: "%.2f", tint)), ring's ink \(String(format: "%.2f", plain)); History flying in, over the field \(String(format: "%.2f", into.from)) to \(String(format: "%.2f", into.to)) \(into.all.map { String(format: "%.2f", $0) }); flying out, over the ring \(String(format: "%.2f", outOf.from)) to \(String(format: "%.2f", outOf.to)) \(outOf.all.map { String(format: "%.2f", $0) })")
        flags([])
        try? await Task.sleep(for: pause)
        record("bar scopes: letting ⌘ go folds them back into the magnifier", !CommandBar.poppedOut)
        // this click lands after a fold and a fresh fan-out, where interactive glass can swallow presses
        flags(.command)
        try? await Task.sleep(for: pause)
        click(eye, in: host)
        await settle { manager.commandBarScope == nil }
        _ = await fanned()
        let out4 = middle(CommandBar.scopeFrames[slot(.tabs)])
        flags([])
        record(
            "bar scopes: clicking the field's icon with the fan out goes back to all results, its scope flying back out to its spot",
            manager.commandBarScope == nil && manager.isCommandBarVisible && CommandBar.iconSymbol == "magnifyingglass"
                && hypot(out4.x - four[0].x, out4.y - four[0].y) < 1,
            "scope \(manager.commandBarScope.map(\.rawValue) ?? "none"), icon \(CommandBar.iconSymbol), Tabs at (\(Int(out4.x - eye.x)),\(Int(out4.y - eye.y)))")

        let frame = window.frame
        manager.isCommandBarVisible = false
        let least = NSSize(width: max(520, window.minSize.width), height: max(300, window.minSize.height))
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - least.height, width: least.width, height: least.height), display: true)
        try? await Task.sleep(for: .milliseconds(500))
        await open("127.0.0.1:9/scopes")
        let tabCount = manager.currentSpace.tabs.count
        flags(.command)
        try? await Task.sleep(for: pause)
        let small = await fanned()
        let rowsBeside = CommandBar.fieldFrame.maxY > CommandBar.scopeFrames.last!.maxY
        // the bottom one first, while the rows still reach down beside it
        click(center(.spaces), in: host)
        await settle { manager.commandBarScope == .spaces }
        let bottom = manager.commandBarScope
        _ = await fanned()
        click(center(.tabs), in: host)
        await settle { manager.commandBarScope == .tabs }
        flags([])
        record(
            "bar scopes: in a narrow, short window the fan moves the field to stay inside it, clear of the rows beside it, and its end scopes take clicks",
            small.ok && rowsBeside && bottom == .spaces && manager.commandBarScope == .tabs && manager.isCommandBarVisible
                && manager.currentSpace.tabs.count == tabCount,
            "\(small.note), rows beside \(rowsBeside), bottom \(bottom.map(\.rawValue) ?? "none"), top \(manager.commandBarScope.map(\.rawValue) ?? "none")")
        manager.isCommandBarVisible = false
        window.setFrame(frame, display: true)
        try? await Task.sleep(for: .milliseconds(500))

        let text = "scopes\(String(UUID().uuidString.prefix(6)).lowercased())"
        await open(text)
        flags(.command)
        chord("a", 0)
        try? await Task.sleep(for: pause)
        let all = field()?.selectedRange() == NSRange(location: 0, length: (field()?.string as NSString?)?.length ?? -1)
        flags([])
        flags(.command)
        chord("1", 18)
        try? await Task.sleep(for: pause)
        let tabs = manager.commandBarScope == .tabs
        chord("1", 18)
        try? await Task.sleep(for: .milliseconds(300))
        flags([])
        record(
            "bar scopes: ⌘A and ⌘1 straight after ⌘ still select all and pick Tabs, and ⌘1 again goes back to all",
            all && tabs && manager.commandBarScope == nil,
            "selected all \(all), tabs \(tabs), scope \(manager.commandBarScope.map(\.rawValue) ?? "none")")

        await settle { !CommandBar.poppedOut }
        let quiet = CommandBar.popOuts
        flags([.command, .shift])
        flags(.command)
        try? await Task.sleep(for: pause)
        let leftover = CommandBar.popOuts == quiet
        flags([])
        record("bar scopes: a ⌘ left down after ⇧ lifts never shows them", leftover)

        let url = "127.0.0.1:9/\(text)"
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))
        await open(url)
        let count = manager.currentSpace.tabs.count
        flags(.command)
        try? await Task.sleep(for: pause)
        let outFirst = CommandBar.poppedOut
        post(.keyDown, .command, "\r", 36)
        post(.keyUp, .command, "\r", 36)
        await settle { !manager.isCommandBarVisible && manager.currentSpace.tabs.count == count + 1 }
        flags([])
        let opened = manager.currentSpace.tabs.first { ($0.lastAttemptedURL ?? $0.url)?.absoluteString.contains(text) == true }
        record(
            "bar scopes: ⌘↵ with the scopes out still opens the result beside, the bar closing",
            outFirst && opened != nil && !manager.isCommandBarVisible,
            "out first \(outFirst), opened \(opened != nil), bar \(manager.isCommandBarVisible)")
        if let opened { manager.close(opened) }

        await open()
        let named = Self.scopeActions(in: content)
        if let action = named.first(where: { $0.name == "Search Spaces" }) {
            if let handler = action.handler { _ = handler() } else { _ = (action.target as? NSObject)?.perform(action.selector, with: action) }
        }
        await settle { manager.commandBarScope == .spaces }
        record(
            "bar scopes: VoiceOver reaches every scope as the field's actions, without ⌘",
            CommandScope.allCases.allSatisfy { mode in named.contains { $0.name == "Search \(mode.label)" } }
                && manager.commandBarScope == .spaces,
            "\(named.map(\.name)), scope \(manager.commandBarScope.map(\.rawValue) ?? "none")")
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))

        UserDefaults.standard.set("hug", forKey: "commandBarScopeLayout")
        defer { UserDefaults.standard.removeObject(forKey: "commandBarScopeLayout") }
        /// the scopes along the bar, in order: each one's gap off the bar's outline, off the next one, and its clearance
        /// of the area under the field, where rows go; equal gaps within 0.5 pt
        func hugging(_ text: String, in scope: CommandScope?) async -> (ok: Bool, note: String) {
            manager.commandBarScope = scope
            await open()
            if manager.commandBarScope != scope { manager.commandBarScope = scope }
            // the host drops text inserted before a fresh field has taken its first update
            try? await Task.sleep(for: .milliseconds(150))
            field()?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            try? await Task.sleep(for: .milliseconds(300))
            flags(.command)
            try? await Task.sleep(for: pause)
            var last = CommandBar.scopeFrames
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if CommandBar.scopeFrames == last { break }
                last = CommandBar.scopeFrames
            }
            let bar = CommandBar.fieldFrame
            var outline: [CGPoint] = []
            RoundedRectangle(cornerRadius: bar.height > 60 ? Radius.panel : bar.height / 2, style: .continuous)
                .path(in: bar).cgPath.flattened(threshold: 0.02)
                .applyWithBlock { if $0.pointee.type != .closeSubpath { outline.append($0.pointee.points[0]) } }
            func distance(_ p: CGPoint) -> CGFloat {
                zip(outline, outline.dropFirst() + [outline[0]]).map { a, b in
                    let (dx, dy) = (b.x - a.x, b.y - a.y)
                    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(dx * dx + dy * dy, 1e-9)))
                    return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
                }.min()!
            }
            let frames = CommandScope.allCases.filter { $0 != scope }.map { CommandBar.scopeFrames[CommandScope.allCases.firstIndex(of: $0)!] }
            let centres = frames.map { CGPoint(x: $0.midX, y: $0.midY) }
            let radius = frames[0].width / 2
            let offBar = centres.map { distance($0) - radius }
            let apart = zip(centres, centres.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) - 2 * radius }
            let under = centres.map { hypot(max(bar.minX - $0.x, 0), max(CommandBar.fieldFrame.minY + 56 - $0.y, 0)) - radius }
            let gaps = offBar + apart
            let typed = field()?.string ?? ""
            let ok = CommandBar.poppedOut && gaps.max()! - gaps.min()! < 0.5 && under.allSatisfy { $0 > -0.5 }
            flags([])
            func list(_ values: [CGFloat]) -> String { values.map { String(format: "%.2f", $0) }.joined(separator: " ") }
            return (ok, "off the bar \(list(offBar)), apart \(list(apart)), clear of under the field \(list(under)), \(Int(2 * radius)) pt across, bar \(Int(bar.width))×\(Int(bar.height)), field \"\(typed)\"")
        }
        let hugFour = await hugging("", in: nil)
        record(
            "bar scopes along the bar: ⌘ held spreads the four round the bar's leading corner, each the same gap off its outline and its neighbours, none under the field",
            hugFour.ok, hugFour.note)
        // a background tab the text matches, so the unscoped bar lists rows under the field
        let match = manager.newTab(url: URL(string: "http://127.0.0.1:9/\(text)"), select: false, opensBar: false)
        let hugRows = await hugging(text, in: nil)
        manager.close(match)
        record(
            "bar scopes along the bar: with rows hanging under the field the four keep the one gap off the card's outline",
            hugRows.ok && CommandBar.fieldFrame.height > 60, hugRows.note)
        let hugThree = await hugging("", in: .history)
        record(
            "bar scopes along the bar: with a scope in the field the other three keep the one gap, off the bar and each other",
            hugThree.ok, hugThree.note)
        manager.commandBarScope = nil
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))
    }

    /// the custom actions the bar's own accessibility elements carry, searched breadth first
    private static func scopeActions(in root: NSView) -> [NSAccessibilityCustomAction] {
        var queue: [Any] = [root]
        var seen = 0
        while !queue.isEmpty, seen < 4000 {
            let element = queue.removeFirst()
            seen += 1
            guard let node = element as? NSObject & NSAccessibilityProtocol else { continue }
            if let actions = node.accessibilityCustomActions(), actions.contains(where: { $0.name.hasPrefix("Search ") }) {
                return actions
            }
            if node is WKWebView { continue }
            queue += node.accessibilityChildren() ?? []
        }
        return []
    }
}
#endif
