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
    /// installed-extension rows: every switch named for VoiceOver, "couldn't start" only where the extension
    /// should be running, a 200-character name kept inside the page, and 200 rows laid out in one pass
    static func testExtensionsPage() async {
        let manager = ExtensionManager.shared, profile = manager.currentProfile
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-extpage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let longName = String(repeating: "Extension With A Long Name ", count: 8)
        try? JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": longName, "version": "1.0"])
            .write(to: root.appendingPathComponent("manifest.json"))
        guard let parsed = try? await WKWebExtension(resourceBaseURL: root)
        else { return record("extensions page: the probe extension parses", false) }
        func rows(_ count: Int, profiles: Set<UUID> = []) -> [InstalledExtension] {
            (0..<count).map {
                InstalledExtension(
                    id: "selftest-row-\($0)", source: .disk, webExtension: parsed,
                    profiles: profiles.isEmpty ? [profile] : profiles, isPinned: false)
            }
        }
        func host(_ exts: [InstalledExtension], lazily: Bool) -> (NSWindow, NSHostingView<AnyView>) {
            let rows = lazily ? AnyView(ExtensionRows(installed: exts) { _ in }) : AnyView(ForEach(exts) { ExtensionRow(ext: $0) {} })
            let view = NSHostingView(rootView: AnyView(
                SettingsPage { SettingsCard(title: "Installed") { rows } }.environment(manager).environment(TooltipState())))
            view.frame = NSRect(x: 0, y: 0, width: 660, height: 720)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            window.orderFront(nil)
            view.layoutSubtreeIfNeeded()
            return (window, view)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            return [e] + (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func saying(_ text: String, in view: NSView, role: NSAccessibility.Role = .staticText) -> Int {
            elements(view).filter { e in
                ax(e, "accessibilityRole") as? String == role.rawValue
                    && [ax(e, "accessibilityLabel"), ax(e, "accessibilityValue")].contains { ($0 as? String)?.contains(text) == true }
            }.count
        }

        let other = UUID()
        let (window, view) = host(rows(1) + rows(1, profiles: [other]), lazily: false)
        try? await Task.sleep(for: .milliseconds(300))
        let switches = elements(view).filter { ax($0, "accessibilityRole") as? String == NSAccessibility.Role.checkBox.rawValue }
        let unnamed = switches.filter { ((ax($0, "accessibilityLabel") as? String) ?? "").isEmpty }
        let removes = saying("Remove \(longName)", in: view, role: .button)
        record(
            "extensions page: every switch has a VoiceOver name",
            removes == 2 && switches.count >= 4 && unnamed.isEmpty,
            "\(switches.count) switches: \(switches.map { ax($0, "accessibilityLabel") as? String ?? "–" })")
        window.orderOut(nil)
        let (otherWindow, otherView) = host(rows(1, profiles: [other]), lazily: false)
        try? await Task.sleep(for: .milliseconds(300))
        let shownOther = saying("couldn't start", in: otherView)
        otherWindow.orderOut(nil)
        let (ownWindow, ownView) = host(rows(1), lazily: false)
        try? await Task.sleep(for: .milliseconds(300))
        let shownOn = saying("couldn't start", in: ownView)
        let masterBefore = manager.isMasterEnabled
        manager.isMasterEnabled = false
        try? await Task.sleep(for: .milliseconds(300))
        let shownOff = saying("couldn't start", in: ownView)
        manager.isMasterEnabled = masterBefore
        ownWindow.orderOut(nil)
        record(
            "extensions page: \"couldn't start\" shows only for an extension meant to run in this profile, not when all are off",
            shownOn > 0 && shownOther == 0 && shownOff == 0,
            "its own row \(shownOn), another profile's \(shownOther), all switched off \(shownOff)")

        let (lazyWindow, lazyView) = host(rows(2), lazily: true)
        try? await Task.sleep(for: .milliseconds(300))
        let lazyRemoves = saying("Remove \(longName)", in: lazyView, role: .button)
        lazyWindow.orderOut(nil)
        record("extensions page: VoiceOver reaches every row of a short installed list", lazyRemoves == 2, "\(lazyRemoves) of 2 rows")

        let many = rows(200)
        for ext in many { _ = ext.context(in: profile) }
        let started = Date()
        let (bigWindow, big) = host(many, lazily: true)
        let laidOut = Date().timeIntervalSince(started)
        let overflow = elements(big).compactMap { (ax($0, "accessibilityFrame") as? NSValue)?.rectValue }
            .filter { $0.width > 0 && $0.maxX > bigWindow.frame.maxX + 1 }
        bigWindow.orderOut(nil)
        record(
            "extensions page: 200 extensions with a 200-character name open in a tenth of a second and stay inside the page",
            laidOut < 0.1 && overflow.isEmpty,
            "\(ms(laidOut)) for 200 rows, \(overflow.count) frames past the page's edge")
    }
}
#endif
