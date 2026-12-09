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
    static func testTabLayoutSetting(manager: TabManager) async {
        WindowChrome.offersTop = true
        defer { WindowChrome.offersTop = false }
        let defaults = UserDefaults.standard
        let keys = [WindowChrome.tabsOnTopKey, WindowChrome.sidebarOnRightKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        func stored(_ key: String) -> Binding<Bool> {
            Binding(get: { defaults.bool(forKey: key) }, set: { defaults.set($0, forKey: key) })
        }
        let layout = TabLayout.binding(onTop: stored(keys[0]), onRight: stored(keys[1]))
        var seen: [String] = []
        for (pick, expect) in [(TabLayout.right, (false, true)), (.top, (true, true)), (.left, (false, false)), (.top, (true, false))] {
            layout.wrappedValue = pick
            let got = (defaults.bool(forKey: keys[0]), defaults.bool(forKey: keys[1]))
            if got != expect || WindowChrome.tabLayout != pick { seen.append("\(pick) → \(got) reads \(WindowChrome.tabLayout)") }
        }
        record("tablayout: each pick stores its pair, Top keeps the drawer's side", seen.isEmpty, seen.joined(separator: "; "))

        func items(_ menu: NSMenu?) -> [NSMenuItem] {
            guard let menu else { return [] }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.flatMap { [$0] + items($0.submenu) }
        }
        layout.wrappedValue = .right
        await settle { items(NSApp.mainMenu).first { $0.title == "Right" && $0.state == .on } != nil }
        let picker = items(NSApp.mainMenu).first { $0.title == "Tab Layout" }
        let options = picker?.submenu?.items.map { "\($0.title)\($0.state == .on ? "✓" : "")" } ?? []
        record("tablayout: View ▸ Tab Layout lists Left, Right ✓, Top", options == ["Left", "Right✓", "Top"], "\(options)")

        WindowChrome.offersTop = false
        layout.wrappedValue = .left
        defaults.set(true, forKey: keys[0])
        await settle { items(NSApp.mainMenu).first { $0.title == "Left" && $0.state == .on } != nil }
        let channelOptions = items(NSApp.mainMenu).first { $0.title == "Tab Layout" }?.submenu?.items.map(\.title) ?? []
        record(
            "tablayout: a beta build offers no Top and lays out a sidebar over a stored Top",
            channelOptions == ["Left", "Right"] && WindowChrome.tabLayout == .left
                && !manager.tabsOnTop,
            "\(channelOptions) reads \(WindowChrome.tabLayout)")

        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
}
#endif
