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
    /// a slider row and its ⓘ, hosted alone: the system slider's increment lands on the row's step, and the ⓘ
    /// is a button
    static func testSettingsControls() async {
        final class Box { var value = 0.2 }
        let box = Box()
        let hosting = NSHostingView(
            rootView: SettingsSliderRow(
                title: "Probe", info: "What the probe does", chip: "", value: Binding { box.value } set: { box.value = $0 },
                range: 0...1, step: 0.05, standard: 0.2, ends: ("Low", "High")
            ).environment(TooltipState()))
        hosting.frame = NSRect(x: 0, y: 0, width: 600, height: 80)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(500))
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 30 else { return [] }
            return [e] + ((e.value(forKey: "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        let sliders = elements(hosting).filter { $0.value(forKey: "accessibilityLabel") as? String == "Probe" }
        _ = sliders.first?.perform(Selector(("accessibilityPerformIncrement")))
        try? await Task.sleep(for: .milliseconds(200))
        let steps = box.value / 0.05
        record(
            "settings: a slider row is one element named by its title, and its increment lands on a higher step",
            sliders.count == 1 && box.value > 0.2 && abs(steps - steps.rounded()) < 1e-6, "\(sliders.count) sliders, 0.2 → \(box.value)")
        let info = elements(hosting).filter {
            $0.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue
                && $0.value(forKey: "accessibilityLabel") as? String == "What the probe does"
        }
        record("settings: an ⓘ is a button named by its explanation", info.count == 1, "\(info.count) found")

        // a step of exactly half a snap rounds back to where it started
        box.value = 200
        window.contentView = NSHostingView(
            rootView: SettingsSliderRow(
                title: "Halves", info: "", chip: "", value: Binding { box.value } set: { box.value = $0 },
                range: 100...600, step: 50, standard: 200, ends: ("Fast", "Slow")
            ).environment(TooltipState()))
        try? await Task.sleep(for: .milliseconds(500))
        let halves = window.contentView.map { elements($0) }?.filter { $0.value(forKey: "accessibilityLabel") as? String == "Halves" } ?? []
        _ = halves.first?.perform(Selector(("accessibilityPerformDecrement")))
        try? await Task.sleep(for: .milliseconds(200))
        record(
            "settings: a slider whose snap is over a twentieth of its range still steps down",
            halves.count == 1 && box.value == 150, "\(halves.count) sliders, 200 → \(box.value)")

        func plain(_ address: String) -> Bool {
            IntelligenceEngine(id: UUID(), name: "", baseURL: URL(string: address)!, model: "", wordBudget: 1500).isUnencrypted
        }
        record(
            "settings: an engine reached over plain http is marked unencrypted, unless it is on this Mac",
            plain("http://api.selftest.example/v1") && plain("http://192.168.1.20:11434/v1") && !plain("http://localhost:11434/v1")
                && !plain("https://api.selftest.example/v1") && !plain("HTTPS://api.selftest.example/v1"))
    }

    /// the Intelligence page drawn with "Icon ideas" off, then on: its switch's frame in each, and the box
    /// round every pixel left of the switches that differs, in points
    static func featureSwitchChange(withEngine: Bool, manager: TabManager) async -> (off: CGRect, on: CGRect, box: CGRect)? {
        let defaults = UserDefaults.standard, key = IntelligenceKeys.iconIdeas, engineKey = IntelligenceKeys.engine(key)
        let before = (defaults.object(forKey: key), defaults.object(forKey: engineKey), IntelligenceEngine.all)
        let engine = IntelligenceEngine(
            id: UUID(), name: "Selftest", baseURL: URL(string: "http://localhost:11434/v1")!, model: "selftest", wordBudget: 1500)
        IntelligenceEngine.all = withEngine ? [engine] : []
        defaults.set(withEngine ? engine.id.uuidString : nil, forKey: engineKey)
        defaults.set(false, forKey: key)
        let hosting = NSHostingView(
            rootView: SettingsPage { IntelligenceSections() }
                .environment(manager)
                .environment(ExtensionManager.shared)
                .environment(TooltipState()))
        hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            defaults.set(before.0, forKey: key)
            defaults.set(before.1, forKey: engineKey)
            IntelligenceEngine.all = before.2
        }
        func switches(in view: NSView) -> [NSSwitch] { view.subviews.flatMap { ($0 as? NSSwitch).map { [$0] } ?? switches(in: $0) } }
        func settled() async -> (frame: CGRect, picture: NSBitmapImageRep)? {
            try? await Task.sleep(for: .milliseconds(700))
            // top down: Tidy tab names, Ask about this page, Icon ideas
            let all = switches(in: hosting).map { $0.convert($0.bounds, to: nil) }.sorted { $0.maxY > $1.maxY }
            guard all.count > 2, let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return (all[2], rep)
        }
        guard let off = await settled() else { return nil }
        defaults.set(true, forKey: key)
        guard let on = await settled(), let a = off.picture.bitmapData, let b = on.picture.bitmapData,
            off.picture.bytesPerRow == on.picture.bytesPerRow, off.picture.pixelsHigh == on.picture.pixelsHigh
        else { return nil }
        let scale = CGFloat(off.picture.pixelsWide) / hosting.bounds.width, step = off.picture.bitsPerPixel / 8
        let columns = Int(min(off.frame.minX, on.frame.minX) * scale), stride = off.picture.bytesPerRow
        var box = CGRect.null
        for y in 0..<off.picture.pixelsHigh where memcmp(a + y * stride, b + y * stride, columns * step) != 0 {
            let changed = (0..<columns).filter { x in (0..<3).contains { abs(Int(a[y * stride + x * step + $0]) - Int(b[y * stride + x * step + $0])) > 8 } }
            guard let first = changed.first, let last = changed.last else { continue }
            box = box.union(CGRect(
                x: CGFloat(first) / scale, y: CGFloat(y) / scale, width: CGFloat(last - first + 1) / scale, height: 1 / scale))
        }
        return (off.frame, on.frame, box)
    }
}
#endif
