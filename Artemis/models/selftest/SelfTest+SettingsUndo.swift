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
    /// Settings changes undo through their own binding, on the Settings window's stack
    static func testSettingsUndo(manager: TabManager) {
        let stack = UndoManager()
        stack.groupsByEvent = false
        func change(_ body: () -> Void) {
            stack.beginUndoGrouping()
            body()
            stack.endUndoGrouping()
        }
        var value = 1
        let probe = Binding(get: { value }, set: { value = $0 }).undoable("Probe", on: stack)
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        defer { UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey) }
        UserDefaults.standard.set(SettingsPane.general.rawValue, forKey: SettingsView.paneKey)
        change { probe.wrappedValue = 2 }
        UserDefaults.standard.set(SettingsPane.appearance.rawValue, forKey: SettingsView.paneKey)
        record("settings undo: a change is named for its setting", stack.undoActionName == "Change Probe")
        stack.undo()
        record("settings undo: undo takes it back through its binding", value == 1)
        record(
            "settings undo: and shows the pane it was made on",
            UserDefaults.standard.string(forKey: SettingsView.paneKey) == SettingsPane.general.rawValue)
        stack.redo()
        record("settings undo: redo puts it back", value == 2)
        // an explicit empty group still counts as undoable
        stack.removeAllActions()
        stack.groupsByEvent = true
        probe.wrappedValue = 2
        record("settings undo: an unchanged value registers nothing", !stack.canUndo)
        stack.removeAllActions()
        stack.groupsByEvent = false

        // the profile row's own binding: it reads the profile, not the copy it was drawn from
        let profile = manager.createProfile(name: "SelfTest Undo", icon: "person")
        let icon = Binding(get: { profile.icon }, set: { manager.updateProfile(profile, icon: $0) }).undoable("Icon", on: stack)
        change { icon.wrappedValue = "star" }
        stack.undo()
        let restored = profile.icon == "person"
        stack.redo()
        record("settings undo: a model-backed setting goes back and forth through its model", restored && profile.icon == "star")
        manager.deleteProfile(profile)
        stack.removeAllActions()

        if let window = mainWindow(), window.isKeyWindow, let browser = BrowserWindows.shared.manager(for: window) {
            let native = window.undoManager
            native?.removeAllActions()
            browser.undo.removeAllActions()
            Binding(get: { value }, set: { value = $0 }).undoable("Probe").wrappedValue = 9
            record(
                "settings undo: a change while a browser window is key registers nothing",
                native?.canUndo != true && !browser.undo.canUndo)
        } else {
            note("the browser window isn't key: its no-register record is skipped")
        }
    }

    // MARK: - Privacy / print / hibernation
}
#endif
