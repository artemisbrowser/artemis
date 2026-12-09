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
    /// the real Settings window switched pane every 40 ms, inside each change's animation: the toolbar's
    /// extensions switch is there only on Extensions, once, and shows the setting
    static func testSettingsPaneBurst() async {
        let defaults = UserDefaults.standard, extensions = ExtensionManager.shared
        let before = (defaults.object(forKey: SettingsView.paneKey), extensions.isMasterEnabled)
        // SwiftUI reopens the window an earlier group closed, and may find it still open
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        settings()?.close()
        await settle(.seconds(2)) { settings() == nil }
        SettingsView.open(.general)
        await settle(.seconds(10)) { settings()?.title == SettingsPane.general.rawValue }
        guard let window = settings() else {
            return record("settings pane burst: the Settings window opens", false, "visible: \(NSApp.windows.filter(\.isVisible).map(\.title))")
        }
        func ax(_ e: Any, _ key: String) -> Any? { (e as? NSObject)?.value(forKey: key) }
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 30 else { return [] }
            return [e] + ((ax(e, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func switches() -> [NSObject] {
            (window.toolbar?.visibleItems ?? []).compactMap(\.view).flatMap { elements($0) }.filter {
                ax($0, "accessibilityLabel") as? String == "Enable extensions" && ax($0, "accessibilityRole") as? String == NSAccessibility.Role.checkBox.rawValue
            }
        }
        func burst(_ panes: [SettingsPane]) async -> (count: Int, on: [Bool]) {
            for pane in panes {
                defaults.set(pane.rawValue, forKey: SettingsView.paneKey)
                try? await Task.sleep(for: .milliseconds(40))
            }
            try? await Task.sleep(for: .seconds(1))
            let found = switches()
            return (found.count, found.map { (ax($0, "accessibilityValue") as? NSNumber)?.boolValue == true })
        }
        let away = await burst([.extensions, .general, .extensions, .privacy, .extensions, .general])
        let here = await burst([.general, .extensions, .privacy, .extensions])
        defaults.set(SettingsPane.general.rawValue, forKey: SettingsView.paneKey)
        try? await Task.sleep(for: .milliseconds(40))
        extensions.isMasterEnabled.toggle()
        let flipped = extensions.isMasterEnabled
        let back = await burst([.extensions])
        extensions.isMasterEnabled = before.1
        record(
            "settings pane burst: switching panes mid-animation leaves the extensions switch only on Extensions, once, showing the setting",
            away.count == 0 && here.count == 1 && here.on == [before.1] && back.count == 1 && back.on == [flipped],
            "\(type(of: window)) \"\(window.title)\": ending elsewhere \(away.count), ending on Extensions \(here.count) \(here.on), "
                + "after a flip away \(back.count) \(back.on) (set \(flipped))")
        defaults.set(before.0, forKey: SettingsView.paneKey)
        try? await Task.sleep(for: .seconds(1))
        window.performClose(nil)
        try? await Task.sleep(for: .seconds(2))
        record("settings pane burst: the window closes after a burst and the app carries on", !window.isVisible)
    }
}
#endif
