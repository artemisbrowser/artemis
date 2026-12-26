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
    static func testIncognitoAndCreator(manager: TabManager) async {
        let home = manager.currentSpace

        // the creator's model path: a space is born fully configured
        let created = manager.createSpace(
            name: "SelfTest Space", icon: "star.fill",
            appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
        record(
            "creator: space is born with its chosen identity",
            created.name == "SelfTest Space" && created.icon == "star.fill"
                && manager.spaces.contains { $0.id == created.id })
        record(
            "creator: new space is selected with its first tab open",
            manager.selectedSpaceID == created.id && created.tabs.count == 1)

        // the space editor through its own controls: a change is worn live, committed only by the tick
        let kept = created.appearance
        let preset = SpacePreset.all[2]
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
        func press(_ label: String) async {
            _ = editor().flatMap { control(label, in: $0) }?.perform(Selector(("accessibilityPerformPress")))
            try? await Task.sleep(for: .milliseconds(300))
        }
        func enabled(_ label: String) -> Bool? {
            editor().flatMap { control(label, in: $0) }?.value(forKey: "accessibilityEnabled") as? Bool
        }
        func open() async {
            manager.editSpacePending = manager.currentSpace.id
            await settle { editor() != nil }
            try? await Task.sleep(for: .milliseconds(300))
        }
        func close() async {
            editor()?.window?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            await settle { editor() == nil }
            try? await Task.sleep(for: .milliseconds(300))
        }
        func saved() -> SpaceAppearance? { manager.sessionSnapshot().spaces.first { $0.id == created.id }?.appearance }
        let wasCollapsed = manager.isSidebarCollapsed
        manager.isSidebarCollapsed = false
        manager.undo.removeAllActions()
        await open()
        let clean = [enabled("Save"), enabled("Discard changes")]
        await press(preset.name)
        record(
            "editor: Save and Discard wait for a change",
            clean == [false, false] && enabled("Save") == true && enabled("Discard changes") == true,
            "clean \(clean), changed \([enabled("Save"), enabled("Discard changes")])")
        record(
            "editor: every theme control is there",
            ["Fill", "Sharpness", "Grain", "Require Touch ID to open", "Choose Icon"].allSatisfy { label in
                editor().flatMap { control(label, in: $0) } != nil
            })
        let fillSize = (editor().flatMap { control("Fill", in: $0) }?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue.size
        record(
            "editor: the fill picker is the glass segments at the Settings search field's size",
            fillSize.map { abs($0.width - GlassControl.width) <= 1 && abs($0.height - GlassControl.height) <= 1 } == true,
            "\(fillSize.map { "\($0)" } ?? "nil")")
        var worn = created.appearance
        record(
            "editor: a change is worn by the space at once, uncommitted",
            worn == preset.appearance && worn != kept && !manager.undo.canUndo, "editor up \(editor() != nil)")
        record("editor: a save during an uncommitted edit writes the committed theme", saved() == kept)
        await press("Discard changes")
        record("editor: the x gives the space back its committed theme", worn != kept && created.appearance == kept)
        await press(preset.name)
        worn = created.appearance
        await close()
        record(
            "editor: closed without the tick, the space takes its committed theme back",
            editor() == nil && worn != kept && created.appearance == kept && saved() == kept && !manager.undo.canUndo)
        await open()
        await press(preset.name)
        await press("Save")
        let committed = created.appearance == preset.appearance && saved() == preset.appearance
        await close()
        let stays = created.appearance == preset.appearance
        manager.undo.undo()
        try? await Task.sleep(for: .milliseconds(100))
        record(
            "editor: the tick commits the theme as exactly one undo entry",
            committed && stays && created.appearance == kept && !manager.undo.canUndo,
            "committed \(committed), stays after close \(stays), undone \(created.appearance == kept)")
        // ⌘Z in the open editor walks back its changes one at a time, off the shared stack
        let next = SpacePreset.all[3]
        await open()
        await press(preset.name)
        try? await Task.sleep(for: .seconds(1))
        await press(next.name)
        let steps = editor()?.window.flatMap { UndoRoute.stack(in: $0) }
        let routed = steps != nil && steps === manager.themeSteps
        var walk: [Bool] = []
        var trace: [String] = []
        for (redo, want) in [(false, preset.appearance), (false, kept), (true, preset.appearance)] {
            redo ? steps?.redo() : steps?.undo()
            try? await Task.sleep(for: .milliseconds(200))
            walk.append(created.appearance == want)
            trace.append("\(steps?.canUndo == true)/\(steps?.canRedo == true)")
        }
        let shared = manager.undo.canUndo
        await press("Save")
        await close()
        manager.undo.undo()
        try? await Task.sleep(for: .milliseconds(100))
        record(
            "editor: ⌘Z steps back through the open editor's changes; the tick still commits one entry",
            routed && walk == [true, true, true] && !shared && created.appearance == kept && !manager.undo.canUndo,
            "routed \(routed), walk \(walk), undo/redo \(trace), shared \(shared)")
        manager.undo.removeAllActions()
        manager.isSidebarCollapsed = wasCollapsed

        await testProfiles(manager: manager, space: created)
        let doomed = created.tabs.map(\.id)
        for id in doomed { TabStateStore.save(Data("selftest".utf8), for: id, immediately: true) }
        manager.deleteSpace(created)
        record(
            "creator: deleting a space drops its tabs' saved page state",
            !doomed.isEmpty && doomed.allSatisfy { TabStateStore.read($0) == nil })
        manager.selectSpace(home)
        // the new space's tab opened the command bar, which a space switch leaves open
        manager.isCommandBarVisible = false

        await testIncognitoWindow(manager: manager)
    }
}
#endif
