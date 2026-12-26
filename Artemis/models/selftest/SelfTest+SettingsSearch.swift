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
    /// the Settings index ranks by meaning, and every entry it can show lands on a
    /// real row: revealing it scrolls that row into the page and lights it
    static func testSettingsSearch() async {
        await testSearchFieldFirstLetter()
        let search = SettingsSearch.shared
        let adblock = await search.search("adblock")
        record("settings search: adblock finds content blocking", adblock.first == .blockAds, "\(adblock.prefix(3))")
        let tracked = await search.search("how do I stop sites tracking me")
        record("settings search: a question finds its setting by meaning",
               tracked.prefix(3).contains { [.blockAds, .fingerprintDefence].contains($0) }, "\(tracked.prefix(3))")
        let ram = await search.search("tabs eating my ram")
        record("settings search: a phrase finds tab sleep", ram.first == .tabSleep, "\(ram.prefix(3))")
        let typing = await search.search("passw")
        record("settings search: an unfinished word matches by its letters",
               typing.first.map { $0.entry.page == .passwords || $0.entry.title.contains("Password") } == true, "\(typing.prefix(3))")
        let places = SettingID.allCases.map { $0.entry.title + " in " + $0.place }
        record("settings search: no two entries name the same row", Set(places).count == places.count,
               "\(Dictionary(grouping: places, by: { $0 }).filter { $1.count > 1 }.keys.sorted())")

        let spotlight = SettingsSpotlight.shared
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        // the agent rows exist only while agents are allowed
        let agentsBefore = AgentBridge.shared.isEnabled
        AgentBridge.shared.isEnabled = true
        let shown = SettingID.allCases.filter(\.isAvailable)
        var missed: [String] = []
        for id in shown {
            spotlight.lit = nil
            spotlight.litFrame = nil
            spotlight.reveal(id)
            var landed = false
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                let height = NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }?
                    .contentLayoutRect.height ?? 700
                if spotlight.lit == id, let frame = spotlight.litFrame, frame.height > 0, (0...height).contains(frame.midY) {
                    landed = true
                    break
                }
            }
            if !landed { missed.append("\(id.rawValue) \(spotlight.litFrame.map { "\(Int($0.midY))" } ?? "unseen")") }
        }
        record("settings search: all \(shown.count) shown entries scroll to a lit row", missed.isEmpty, missed.joined(separator: ", "))
        note("settings search: \(SettingID.allCases.count - shown.count) entries hidden by their feature being off")
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("Settings") == true }),
           let find = NSEvent.keyEvent(
               with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
               windowNumber: window.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f",
               isARepeat: false, keyCode: 3) {
            let before = (window.firstResponder as? NSText)?.delegate is NSSearchField
            _ = window.performKeyEquivalent(with: find)
            try? await Task.sleep(for: .milliseconds(300))
            record("settings search: the window opens with the field unfocused, and ⌘F focuses it",
                   !before && (window.firstResponder as? NSText)?.delegate is NSSearchField, "before \(before), now \(String(describing: window.firstResponder))")
        }
        AgentBridge.shared.isEnabled = agentsBefore
        spotlight.lit = nil
        NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }?.close()
        UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)

        guard (Addons.intelligence?.isReady ?? false) else { return note("setting ideas skipped: the on-device model isn't ready") }
        let question = "websites keep showing me annoying adverts"
        let ideas = await Addons.intelligence?.settingTerms(for: question) ?? []
        let answered = await search.search(question, ideas: ideas)
        record("settings search: the model reads a question for the setting it means",
               answered.prefix(3).contains(.blockAds), "\(ideas) → \(answered.prefix(3))")
    }
}
#endif
