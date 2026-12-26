// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// the space editor's two colour pickers, driven through its own controls
    static func testSpaceColours(manager: TabManager, shots: Bool = false) async {
        let home = manager.currentSpace, defaults = UserDefaults.standard, key = "guidedSpaceColours"
        let hadGuided = defaults.object(forKey: key), wasCollapsed = manager.isSidebarCollapsed, hadAppearance = NSApp.appearance
        var start = SpaceAppearance()
        start.fill = .gradient
        start.meshPoints = [
            MeshPoint(x: 0.2, y: 0.3, color: RGBA(0.80, 0.20, 0.25)),
            MeshPoint(x: 0.75, y: 0.25, color: RGBA(0.20, 0.60, 0.30)),
            MeshPoint(x: 0.5, y: 0.75, color: RGBA(0.25, 0.30, 0.85)),
        ]
        let space = manager.createSpace(
            name: "SelfTest Colours", icon: "paintpalette", appearance: start, profileID: manager.currentProfile.id)
        manager.isSidebarCollapsed = false
        defaults.removeObject(forKey: key)

        func editor() -> NSView? {
            NSApp.windows.lazy.compactMap(\.contentView).first { control("Discard changes", in: $0) != nil }
        }
        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label { return element }
            guard depth < 60 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func shown(_ label: String) -> NSObject? { editor().flatMap { control(label, in: $0) } }
        func act(_ label: String, _ action: String) {
            if let element = shown(label), element.responds(to: Selector(action)) { _ = element.perform(Selector(action)) }
        }
        func bytes(_ appearance: SpaceAppearance) -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try? encoder.encode(appearance)
        }
        func pick(guided: Bool) async {
            defaults.set(guided, forKey: key)
            await settle { shown(guided ? "Lead colour" : "Sharpness") != nil }
            try? await Task.sleep(for: .milliseconds(300))
        }

        manager.editSpacePending = space.id
        await settle { editor() != nil }
        try? await Task.sleep(for: .milliseconds(300))
        let opened = bytes(space.appearance)
        let freeFirst = shown("Sharpness") != nil && shown("Lead colour") == nil
        record(
            "space colours: the free picker is the default and opening it writes nothing",
            freeFirst && opened != nil && opened == bytes(start),
            "free first \(freeFirst), unchanged \(opened == bytes(start))")

        await pick(guided: true)
        let guidedShown = shown("Lead colour") != nil
        let afterGuided = bytes(space.appearance)
        await pick(guided: false)
        let freeBack = shown("Sharpness") != nil
        let afterFree = bytes(space.appearance)
        record(
            "space colours: switching pickers keeps the stored colours, byte for byte",
            guidedShown && freeBack && afterGuided == opened && afterFree == opened,
            "guided shown \(guidedShown), free back \(freeBack), same in guided \(afterGuided == opened), back in free \(afterFree == opened)")

        // followers sit at the harmony's turns from the lead, at its saturation and brightness:
        // complementary + 180° or spread over + 150…210°, analogous + 40°, − 40°, then ± 80°
        func hsb(_ c: RGBA) -> (h: Double, s: Double, b: Double) {
            let ns = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
            return (ns.hueComponent, ns.saturationComponent, ns.brightnessComponent)
        }
        func turns(analogous: Bool, count: Int) -> [Double] {
            (1..<count).map { k in
                analogous ? Double((k + 1) / 2) * (k % 2 == 1 ? 40 : -40)
                    : count == 2 ? 180 : 150 + 60 * Double(k - 1) / Double(count - 2)
            }
        }
        func disharmony(_ colours: [RGBA], analogous: Bool) -> String? {
            guard colours.count >= 2 else { return "\(colours.count) colours" }
            let lead = hsb(colours[0])
            for (k, (colour, want)) in zip(colours.dropFirst(), turns(analogous: analogous, count: colours.count)).enumerated() {
                let c = hsb(colour)
                let got = ((c.h - lead.h) * 360 + 360).truncatingRemainder(dividingBy: 360)
                let off = abs(got - (want + 360).truncatingRemainder(dividingBy: 360))
                if min(off, 360 - off) > 1 || abs(c.s - lead.s) > 0.01 || abs(c.b - lead.b) > 0.01 {
                    return "\(analogous ? "analogous" : "complementary") \(colours.count), follower \(k) at \(Int(got.rounded()))° not \(Int(want))°"
                }
            }
            return nil
        }
        func count() -> Int { space.appearance.effectiveMeshPoints.count }
        func press(_ label: String) async -> Bool {
            await settle { shown(label) != nil }
            let found = shown(label) != nil
            act(label, "accessibilityPerformPress")
            try? await Task.sleep(for: .milliseconds(150))
            return found
        }
        await pick(guided: true)
        var misses: [String] = [], counts: [Int] = [], hues = Set<Int>(), chosen: [Bool] = []
        // a page sets the harmony: Bright sets is analogous, Bright complementary
        for (page, swatch, analogous) in [("Next colours", "Bright sets 1", true), ("Previous colours", "Bright 1", false)] {
            let turned = await press(page), took = await press(swatch)
            chosen.append(turned && took)
            for want in [3, 4, 5, 2] {
                for _ in 0..<8 where count() != want { _ = await press(count() < want ? "Add a colour" : "Remove a colour") }
                counts.append(count())
                for _ in 0..<24 {
                    act("Lead colour", "accessibilityPerformIncrement")
                    try? await Task.sleep(for: .milliseconds(60))
                    let colours = space.appearance.effectiveMeshPoints.map(\.color)
                    if let lead = colours.first { hues.insert(Int((hsb(lead).h * 360).rounded())) }
                    if let miss = disharmony(colours, analogous: analogous) { misses.append(miss) }
                }
            }
        }
        record(
            "space colours: a swatch page sets the harmony, − and + the count, and the colours keep it as the lead moves",
            chosen == [true, true] && misses.isEmpty && counts == [3, 4, 5, 2, 3, 4, 5, 2] && hues.count >= 24,
            "pages chosen \(chosen), counts \(counts), lead hues \(hues.count), misses \(misses.prefix(3))")

        act("Next colours", "accessibilityPerformPress")
        act("Next colours", "accessibilityPerformPress")
        await settle { shown("Soft 4") != nil }
        let swatch = shown("Soft 4")?.value(forKey: "accessibilityValue") as? String
        func isSelected() -> Bool {
            guard let found = shown("Soft 4"), found.responds(to: Selector(("isAccessibilitySelected"))) else { return false }
            return found.value(forKey: "accessibilitySelected") as? Bool == true
        }
        let before = isSelected()
        act("Soft 4", "accessibilityPerformPress")
        func leadIsSoft4() -> Bool {
            guard let lead = space.appearance.effectiveMeshPoints.first.map({ hsb($0.color) }) else { return false }
            return abs(lead.h - 3.0 / 7) < 0.005 && abs(lead.s - 0.35) < 0.01 && abs(lead.b - 0.95) < 0.01
        }
        await settle { leadIsSoft4() && isSelected() }
        let after = isSelected()
        let picked = space.appearance.effectiveMeshPoints.map(\.color)
        record(
            "space colours: a swatch two pages on takes the lead to its colour, the rest in harmony",
            leadIsSoft4() && disharmony(picked, analogous: false) == nil,
            "lead \(picked.first.map { "\(hsb($0))" } ?? "nil"), \(disharmony(picked, analogous: false) ?? "in harmony")")
        record(
            "space colours: a swatch tells VoiceOver its colour by name, and that it is selected once pressed",
            swatch?.isEmpty == false && swatch?.contains("#") == false && !before && after,
            "said \(swatch ?? "nil"), selected before \(before), after \(after)")

        // steps under 0.5 s apart undo as one
        try? await Task.sleep(for: .milliseconds(600))
        let turned = await press("Previous colours"), took = await press("Bright sets 1")
        let analogous = disharmony(space.appearance.effectiveMeshPoints.map(\.color), analogous: true) == nil
        manager.themeSteps?.undo()
        await settle { space.appearance.effectiveMeshPoints.map(\.color) == picked }
        // the picker redraws after the space changes
        try? await Task.sleep(for: .milliseconds(150))
        let undone = space.appearance.effectiveMeshPoints.map(\.color) == picked
        act("Lead colour", "accessibilityPerformIncrement")
        try? await Task.sleep(for: .milliseconds(150))
        let moved = space.appearance.effectiveMeshPoints.map(\.color), off = disharmony(moved, analogous: false)
        record(
            "space colours: after ⌘Z takes back a swatch of another harmony, the lead moves the colours in the harmony they are in",
            turned && took && analogous && undone && moved != picked && off == nil,
            "swatch taken \(took), analogous \(analogous), undone \(undone), moved \(moved != picked), \(off ?? "in harmony")")

        var single = start
        single.meshPoints = [start.meshPoints[0]]
        manager.wearTheme(single, on: space)
        try? await Task.sleep(for: .milliseconds(600))
        manager.wearTheme(start, on: space)
        // the editor takes the space's theme only from an undo
        manager.themeSteps?.undo()
        await settle { count() == 1 }
        try? await Task.sleep(for: .milliseconds(150))
        let one = count() == 1
        act("Lead colour", "accessibilityPerformIncrement")
        try? await Task.sleep(for: .milliseconds(150))
        let led = space.appearance.effectiveMeshPoints.map(\.color)
        record(
            "space colours: moving the lead of a one-colour space keeps one colour",
            one && led.count == 1 && led != single.meshPoints.map(\.color), "one colour before \(one), \(led.count) after")

        if shots {
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
                .appending(path: "spacecoloursshots")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
            // hues round the pad at 60% of its radius, in 30° buckets: a hue wheel fills all twelve
            func buckets(_ image: CGImage, window: CGRect, pad: CGRect) -> Int {
                let rep = NSBitmapImageRep(cgImage: image), scale = CGFloat(image.width) / window.width
                let x = (pad.midX - window.minX) * scale, y = (window.maxY - pad.midY) * scale
                let r = 0.6 * min(pad.width, pad.height) / 2 * scale
                return Set((0..<24).compactMap { k -> Int? in
                    let a = Double(k) / 24 * 2 * .pi
                    guard let c = rep.colorAt(x: Int(x + cos(a) * r), y: Int(y + sin(a) * r))?.usingColorSpace(.sRGB),
                        c.saturationComponent > 0.15
                    else { return nil }
                    return Int(c.hueComponent * 12) % 12
                }).count
            }
            // the pad just outside each knob, away from the pad's centre, against the knob's own centre: the most any sRGB channel strays
            func offKnobs(_ image: CGImage, window: CGRect, pad: CGRect) -> [Double] {
                let rep = NSBitmapImageRep(cgImage: image), scale = Double(image.width) / Double(window.width)
                let half = Double(pad.width) / 2, left = Double(pad.minX - window.minX), top = Double(window.maxY - pad.maxY)
                func pixel(_ x: Double, _ y: Double) -> [Double]? {
                    guard let p = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return nil }
                    return [Double(p.redComponent), Double(p.greenComponent), Double(p.blueComponent)]
                }
                return space.appearance.effectiveMeshPoints.map(\.color).enumerated().map { i, colour -> Double in
                    let c = hsb(colour), a = c.h * 2 * .pi
                    let d: Double = c.s < 0.01 ? 0 : (1 - max(c.s, 0.1)) * half * 1.05
                    let out: Double = (i == 0 ? 18 : 11) + 6, x = left + half + cos(a) * d, y = top + half + sin(a) * d
                    let samples = [-60.0, -30, 0, 30, 60].compactMap { turn -> [Double]? in
                        let b = a + turn * .pi / 180
                        return pixel(x + cos(b) * out, y + sin(b) * out)
                    }
                    guard let knob = pixel(x, y), samples.count == 5 else { return 1 }
                    return knob.enumerated().map { k, want in abs(samples.map { $0[k] }.sorted()[2] - want) }.max() ?? 1
                }
            }
            // the three-colour start: its stored layout puts red where the blue knob sits
            act("Discard changes", "accessibilityPerformPress")
            await settle { count() == 3 }
            var missed: [String] = [], hues: [Int] = [], under: [Double] = []
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for guided in [false, true] {
                    await pick(guided: guided)
                    try? await Task.sleep(for: .milliseconds(500))
                    let name = "\(guided ? "guided" : "free")-\(dark ? "dark" : "light")"
                    let image = editor()?.window.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                    let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                    let on = shown(guided ? "Lead colour" : "Sharpness") != nil
                    if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil || !on { missed.append(name) }
                    if guided, let image, let window = editor()?.window?.frame,
                        let pad = (shown("Lead colour")?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
                    {
                        hues.append(buckets(image, window: window, pad: pad))
                        under.append(contentsOf: offKnobs(image, window: window, pad: pad))
                    }
                }
            }
            record("space colours shots: both pickers are imaged, light and dark", missed.isEmpty, "missed \(missed)")
            record(
                "space colours shots: the guided pad shows the space's own colours, not a hue wheel",
                hues.count == 2 && hues.allSatisfy { $0 < 12 }, "hue buckets light, dark \(hues)")
            record(
                "space colours shots: the pad under each knob is that knob's colour",
                under.count >= 4 && under.allSatisfy { $0 <= 0.05 }, "most off per knob, light then dark \(under.map { String(format: "%.2f", $0) })")
        }

        NSApp.appearance = hadAppearance
        editor()?.window?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
        await settle { editor() == nil }
        if let hadGuided { defaults.set(hadGuided, forKey: key) } else { defaults.removeObject(forKey: key) }
        manager.deleteSpace(space)
        manager.selectSpace(home)
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = wasCollapsed
        manager.undo.removeAllActions()
    }
}
#endif
