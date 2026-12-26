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
    /// only when named, twice: the first launch is killed mid-download by the script driving it, the second reports
    static func testAddonsQuit() async {
        let addons = Addons.shared, defaults = UserDefaults.standard, key = "selftestAddonsQuit"
        let folder = Addons.folder(.devTools)
        func left() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
        guard defaults.bool(forKey: key) else {
            let body = Data(repeating: 7, count: 1 << 16)
            let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            guard let slow = serveFiles(["/devtools/ArtemisDevTools-\(sha.prefix(8)).zip": body], cut: 1 << 12, hold: 600) else {
                return record("addonsquit: the loopback server starts", false)
            }
            Addons.base = URL(string: "http://127.0.0.1:\(slow.port)/")!
            Addons.manifest[.devTools] = ["ArtemisDevTools.zip": .init(sha256: sha, size: body.count, cdhash: String(repeating: "0", count: 40))]
            Addons.added.insert(.devTools)
            defaults.set(true, forKey: key)
            Task { await addons.update() }
            while !addons.installing.contains(.devTools) { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .seconds(1))
            emit("addonsquit: downloading, on disk: \(left())")
            while true { try? await Task.sleep(for: .seconds(1)) }
        }
        defaults.removeObject(forKey: key)
        let staged = left().filter { $0.hasPrefix(".staging-") }
        let end = Date(timeIntervalSinceNow: 15)
        while !addons.installed.contains(.devTools), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        var pinned = false
        if let entry: AddonDownload.Entry = Addons.manifest[.devTools]?["ArtemisDevTools.zip"], let cdhash: String = entry.cdhash {
            pinned = AddonPlugins.valid(Addons.bundle(.devTools, "ArtemisDevTools.zip", entry), cdhash: cdhash)
        }
        let whole: Bool = addons.installed.contains(.devTools) && addons.failed.isEmpty && Addons.added.contains(.devTools)
        let detail: String = "staging \(staged), on disk \(left())"
        record(
            "addonsquit: after a quit mid-download the next launch finds nothing half-installed and installs the add-on by itself",
            staged.isEmpty && whole && pinned, detail)
        addons.uninstall(.devTools)
    }

    /// a nightly-packed lab against its served catalogue: the first launch installs Developer tools from the site through
    /// Settings and the offer card; the second finds it still there, then takes the site's failure paths
    /// SwiftUI builds its accessibility tree only while an assistive client has this set, as VoiceOver does
    static func setAssistive(_ isOn: Bool) {
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        if NSApp.responds(to: enhanced) { NSApp.perform(enhanced, with: NSNumber(value: isOn)) }
    }

    /// the element named `label` in a visible window, sheets first, or in `window`, that `fits`; a plain text holds its words
    /// in `accessibilityValue`
    static func labelled(
        _ label: String, in window: NSWindow? = nil, by keys: [String] = ["accessibilityLabel", "accessibilityTitle"],
        where fits: (NSObject) -> Bool = { _ in true }
    ) -> NSObject? {
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return [e] + children.compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        let windows = window.map { [$0] } ?? NSApp.windows.filter(\.isVisible).sorted { $0.isSheet && !$1.isSheet }
        return windows.compactMap(\.contentView).lazy.flatMap { elements($0) }.first {
            element in keys.contains { element.responds(to: Selector($0)) && element.value(forKey: $0) as? String == label } && fits(element)
        }
    }

    /// presses the control labelled `label`, as VoiceOver would, once it shows
    static func tapLabelled(_ label: String, in window: NSWindow? = nil) async -> Bool {
        await settle(.seconds(10)) { labelled(label, in: window) != nil }
        return labelled(label, in: window)?.perform(Selector(("accessibilityPerformPress"))) != nil
    }
}
#endif
