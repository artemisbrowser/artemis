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
    /// Settings › Shortcuts: the catalogue covers the menus, a change reaches the live menu and its key fires,
    /// clashes are named, text-editing keys are refused, and changes persist as one backed-up string
    static func testShortcuts(manager: TabManager) async {
        let shortcuts = Shortcuts.shared
        let before = shortcuts.custom
        defer {
            shortcuts.recording = nil
            shortcuts.custom = before
        }
        shortcuts.custom = [:]
        // Services holds whatever other apps installed on this Mac
        func items(_ menu: NSMenu?) -> [NSMenuItem] {
            guard let menu, menu !== NSApp.servicesMenu else { return [] }
            return menu.items.flatMap { [$0] + items($0.submenu) }
        }
        func menuKey(_ titles: String...) -> String {
            NSApp.mainMenu.map(AppDelegate.refresh)
            return items(NSApp.mainMenu).first { titles.contains($0.title) }.map { KeyCombo($0)?.description ?? "none" } ?? "no item"
        }
        // ANSI key codes, which a recorded press is read from
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
        }
        func combo(_ glyphs: String) -> KeyCombo { KeyCombo(glyphs)! }

        let commands = ShortcutCommand.allCases
        let standards = commands.compactMap { command in command.standard.map { (command, $0) } }
        let fixed = Shortcuts.fixed.flatMap(\.keys)
        let clashes = standards.filter { command, key in
            fixed.contains(key) || standards.contains { $0.0 != command && $0.1 == key }
        }
        record(
            "shortcuts: no two commands share a standard key, and none sits on a fixed one", clashes.isEmpty,
            clashes.map { "\($0.0.rawValue) \($0.1)" }.joined(separator: ", "))
        let respelt = standards.filter { KeyCombo($0.1.description) != $0.1 }
        record(
            "shortcuts: every key survives being written out and read back", respelt.isEmpty,
            respelt.map { $0.1.description }.joined(separator: " "))
        record(
            "shortcuts: command titles are unique within a group",
            Set(commands.filter { !$0.isAlternate }.map { "\($0.group) \($0.title)" }).count == commands.filter { !$0.isAlternate }.count)

        func found(_ query: String, near: Bool) -> [String] {
            commands.filter { !$0.isAlternate && ShortcutsSettings.matches(query, $0.searchText, [$0].compactMap(shortcuts.combo), near: near) }
                .map(\.title)
        }
        let splits = found("split", near: false)
        record(
            "shortcuts: a misspelt search finds what was meant: spit, slit and spilt find the Split rows",
            !splits.isEmpty && found("spit", near: false).isEmpty
                && ["spit", "slit", "spilt"].allSatisfy { found($0, near: true) == splits },
            "split \(splits), spit \(found("spit", near: true)), slit \(found("slit", near: true))")
        record(
            "shortcuts: a near match stays near: mute finds only Mute Tab, and two letters guess at nothing",
            found("mute", near: true) == ["Mute Tab"] && found("mtue", near: true) == ["Mute Tab"] && found("xq", near: true).isEmpty,
            "mute \(found("mute", near: true)), mtue \(found("mtue", near: true))")
        record(
            "shortcuts: a search that spells a whole key finds just that key: cmd+t, shift cmd t and ⇧⌘T",
            found("cmd+t", near: false) == ["New Tab…"] && found("shift cmd t", near: false) == ["Reopen Closed Tab"]
                && found("cmd-t", near: false) == ["New Tab…"] && found("cmd =", near: false) == ["Zoom In"] && found("cmd +", near: false) == ["Zoom In"]
                && found("⇧⌘T", near: true) == ["Reopen Closed Tab"] && found("shift cmd", near: false).count > 3,
            "cmd+t \(found("cmd+t", near: false)), shift cmd t \(found("shift cmd t", near: false)), cmd = \(found("cmd =", near: false))")
        let tour = ShortcutsTour(shortcuts: shortcuts)
        let early = tour.press(key(1, .command)), hit = tour.press(key(17, .command)), other = tour.press(key(38, .command))
        tour.at = 1
        let late = tour.press(key(17, .command))
        record(
            "shortcuts: the essentials tour walks eight commands, each on its own key; all eight stay in the sheet, and only the shown step's tick it off",
            tour.steps.count == 8 && Set(tour.steps.map(\.combo)).count == 8 && early && hit && late && !other && tour.pressed == [.newTab],
            "\(tour.steps.map { "\($0.command.rawValue) \($0.combo.description)" }), ⌘S \(early), ⌘T \(hit), ⌘J \(other), late \(late)")

        NSApp.mainMenu.map(AppDelegate.refresh)
        let known = Set(fixed + commands.compactMap(shortcuts.combo))
        // the system's fn and Space keys are ones no row can record
        let strays = items(NSApp.mainMenu).filter { item in
            !item.keyEquivalentModifierMask.contains(.function) && item.keyEquivalent.allSatisfy { $0.isASCII && $0 != " " }
                && KeyCombo(item).map { !known.contains($0) } ?? false
        }
        record(
            "shortcuts: every key in the menu bar is listed in the pane", strays.isEmpty,
            strays.map { "\($0.title) \(KeyCombo($0)?.description ?? "")" }.joined(separator: ", "))
        let unbound = standards.filter { command, key in
            !command.isAvailable ? false : !items(NSApp.mainMenu).contains { KeyCombo($0) == key || KeyCombo($0) == KeyCombo(key.key == "+" ? "=" : key.key, key.modifiers) }
        }
        record(
            "shortcuts: every standard key is on a menu item", unbound.isEmpty,
            unbound.map { "\($0.0.rawValue) \($0.1)" }.joined(separator: ", "))

        record(
            "shortcuts: a taken key names its command",
            shortcuts.verdict(combo("⌘D"), for: .find) == .taken(.pin)
                && ShortcutVerdict.taken(.pin).message(for: combo("⌘D")) == "⌘D is Pin Tab."
                && ShortcutVerdict.taken(.newTab).message(for: combo("⌘T")) == "⌘T is New Tab."
                && ShortcutVerdict.kept("Settings…").message(for: combo("⌘,")) == "⌘, is kept for Settings.",
            "\(shortcuts.verdict(combo("⌘D"), for: .find))")
        let refusals: [(String, ShortcutVerdict)] = [
            ("⌘C", .kept("Copy")), ("⌘V", .kept("Paste")), ("⌘Z", .kept("Undo")), ("⌘A", .kept("Select All")),
            ("⌘Q", .kept("Quit Artemis")), ("⌘←", .kept("text editing")), ("⇧⌘→", .kept("text editing")),
            ("⌃A", .kept("text editing")), ("⌃K", .kept("text editing")), ("⌘1", .kept("Go to Tab 1–8")),
            ("K", .needsModifier), ("⇧K", .needsModifier), ("⌥K", .needsModifier),
        ]
        let wrong = refusals.filter { shortcuts.verdict(combo($0.0), for: .find) != $0.1 }
        record(
            "shortcuts: keys that edit text, the system's and bare letters are refused", wrong.isEmpty,
            wrong.map { "\($0.0) \(shortcuts.verdict(combo($0.0), for: .find))" }.joined(separator: ", "))
        record(
            "shortcuts: a command's own key read back as typed (⌘= for Zoom In's ⌘+) is its own, not taken",
            shortcuts.verdict(combo("⌘="), for: .zoomIn) == .free && shortcuts.verdict(combo("⌃⇧="), for: .addPane) == .free,
            "\(shortcuts.verdict(combo("⌘="), for: .zoomIn)) \(shortcuts.verdict(combo("⌃⇧="), for: .addPane))")
        let away = !ShortcutCommand.boostSite.isAvailable
        shortcuts.set(combo("⌥⌘B"), for: .duplicate)
        record(
            "shortcuts: a key taken while its command is unavailable leaves that command, so it never sits on two",
            away && shortcuts.combo(.boostSite) == nil && shortcuts.combo(.duplicate) == combo("⌥⌘B"),
            "unavailable \(away), \(String(describing: shortcuts.combo(.boostSite)))")
        shortcuts.custom = [:]
        record(
            "shortcuts: a free combination, a function key and a command's own key are allowed",
            shortcuts.verdict(combo("⌃⌥K"), for: .find) == .free && shortcuts.verdict(combo("F5"), for: .find) == .free
                && shortcuts.verdict(combo("⌘F"), for: .find) == .free && shortcuts.verdict(combo("⌘←"), for: .backAlternate) == .free)

        // recording: ⌘D (key code 2) is Pin Tab's, so Find is refused it until Replace
        shortcuts.recording = .find
        let swallowed = shortcuts.record(key(2, .command))
        let refused = shortcuts.refused?.verdict
        record(
            "shortcuts: recording a taken key changes nothing and shows the clash",
            swallowed && refused == .taken(.pin) && shortcuts.custom.isEmpty && shortcuts.recording == .find, "\(String(describing: refused))")
        shortcuts.replace()
        record(
            "shortcuts: Replace gives the key to the row and leaves the other with none",
            shortcuts.combo(.find) == combo("⌘D") && shortcuts.combo(.pin) == nil && shortcuts.recording == nil,
            "find \(shortcuts.combo(.find)?.description ?? "none"), pin \(shortcuts.combo(.pin)?.description ?? "none")")
        await settle { menuKey("Find…") == "⌘D" && menuKey("Pin Tab", "Unpin Tab") == "none" }
        record(
            "shortcuts: the menu bar shows the change at once", menuKey("Find…") == "⌘D" && menuKey("Pin Tab", "Unpin Tab") == "none",
            "Find \(menuKey("Find…")), Pin \(menuKey("Pin Tab", "Unpin Tab"))")
        record(
            "shortcuts: changes are stored as one line per command",
            UserDefaults.standard.string(forKey: Shortcuts.storageKey) == "find=⌘D\npin=",
            UserDefaults.standard.string(forKey: Shortcuts.storageKey) ?? "nil")
        record(
            "shortcuts: a backup carries them",
            BackupArchive.make(from: manager).preferences[Shortcuts.storageKey] != nil)

        shortcuts.reset(.pin)
        record(
            "shortcuts: resetting a row takes its standard key back from whoever was given it",
            shortcuts.combo(.pin) == combo("⌘D") && shortcuts.combo(.find) == nil && !shortcuts.isCustom(.pin))
        shortcuts.resetAll()
        await settle { menuKey("Find…") == "⌘F" && menuKey("Pin Tab", "Unpin Tab") == "⌘D" }
        record(
            "shortcuts: Reset All restores every key, in the menus too",
            shortcuts.custom.isEmpty && menuKey("Find…") == "⌘F" && menuKey("Pin Tab", "Unpin Tab") == "⌘D",
            "Find \(menuKey("Find…")), Pin \(menuKey("Pin Tab", "Unpin Tab"))")

        // Esc (53) gives up, Delete (51) clears, a refused key keeps the row recording
        shortcuts.recording = .find
        _ = shortcuts.record(key(8, .command))
        let keptCopy = shortcuts.refused?.verdict == .kept("Copy") && shortcuts.recording == .find
        _ = shortcuts.record(key(53))
        let escaped = shortcuts.recording == nil && shortcuts.custom.isEmpty
        shortcuts.recording = .find
        _ = shortcuts.record(key(51))
        record(
            "shortcuts: ⌘C is refused while recording, Esc gives up, Delete leaves the command with no key",
            keptCopy && escaped && shortcuts.recording == nil && shortcuts.combo(.find) == nil && shortcuts.isCustom(.find),
            "kept \(keptCopy), escaped \(escaped), find \(shortcuts.combo(.find)?.description ?? "none")")
        record("shortcuts: outside recording a key press is left alone", !shortcuts.record(key(2, .command)))

        // a recorded key fires its menu command: ⌃⌥S (key code 1) for the sidebar
        shortcuts.resetAll()
        shortcuts.recording = .sidebar
        _ = shortcuts.record(key(1, [.control, .option]))
        await settle { menuKey("Show Sidebar", "Hide Sidebar") == "⌃⌥S" }
        let collapsed = manager.isSidebarCollapsed
        press("s", [.control, .option])
        await settle { manager.isSidebarCollapsed != collapsed }
        let toggled = manager.isSidebarCollapsed != collapsed
        press("s")
        record(
            "shortcuts: a recorded key runs its command and the old key no longer does",
            toggled && manager.isSidebarCollapsed != collapsed, "menu \(menuKey("Show Sidebar", "Hide Sidebar")), toggled \(toggled)")
        if toggled { press("s", [.control, .option]) }
        await settle { manager.isSidebarCollapsed == collapsed }

        // what a restore does: the stored string is written, then read
        UserDefaults.standard.set("reload=⌃⌥R\nhistory=", forKey: Shortcuts.storageKey)
        shortcuts.reload()
        await settle { menuKey("Reload Page") == "⌃⌥R" }
        record(
            "shortcuts: a restored backup's keys apply without a relaunch",
            shortcuts.combo(.reload) == combo("⌃⌥R") && shortcuts.combo(.history) == nil && menuKey("Reload Page") == "⌃⌥R",
            "reload \(menuKey("Reload Page"))")

        // the pane's search is the same control as the sidebar's
        shortcuts.custom = [:]
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        SettingsView.open(.shortcuts)
        func fields(_ view: NSView?) -> [NSSearchField] {
            guard let view else { return [] }
            return [view as? NSSearchField].compactMap { $0 } + view.subviews.flatMap(fields)
        }
        func field(_ prompt: String) -> NSSearchField? {
            let window = settings()
            return (fields(window?.contentView?.superview) + (window?.toolbar?.items ?? []).flatMap { fields($0.view) })
                .first { $0.placeholderString == prompt }
        }
        // a real click starts editing and the text is typed; the editor's clip view overhangs its text by a few points
        func typed(_ text: String, into field: NSSearchField) async -> (ok: Bool, detail: String) {
            guard let window = field.window, let cell = field.cell as? NSSearchFieldCell else { return (false, "no window") }
            let spot = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            await settle { field.currentEditor() != nil }
            field.currentEditor()?.insertText(text)
            let clip = field.currentEditor().map { ($0.superview ?? $0).convert(($0.superview ?? $0).bounds, to: field) } ?? .zero
            let letter = (field.currentEditor() as? NSTextView).map {
                field.convert(window.convertFromScreen($0.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)), from: nil)
            } ?? .zero
            let glass = cell.searchButtonRect(forBounds: field.bounds), clear = cell.cancelButtonRect(forBounds: field.bounds)
            return (
                field.stringValue == text && letter.width > 0 && letter.minX >= glass.maxX && clip.maxX <= clear.minX + 4,
                "first letter from \(letter.minX), magnifier to \(glass.maxX), editor to \(clip.maxX), clear from \(clear.minX)"
            )
        }
        await settle(.seconds(10)) { field("Search by name or keys") != nil && field("Search settings") != nil }
        if let ours = field("Search by name or keys"), let sidebar = field("Search settings") {
            func look(_ f: NSSearchField) -> String { "\(f.controlSize.rawValue) \(f.font?.pointSize ?? 0)" }
            record(
                "shortcuts: the pane's search field is set as the sidebar's and takes no focus as the pane opens",
                look(ours) == look(sidebar) && ours.currentEditor() == nil,
                "pane \(look(ours)), sidebar \(look(sidebar)), focused \(ours.currentEditor() != nil)")
            ours.stringValue = "zzqqx"
            ours.sendAction(ours.action, to: ours.target)
            await settle { labelled("Find… shortcut", in: settings()) == nil }
            let filtered = labelled("Find… shortcut", in: settings()) == nil
            ours.stringValue = ""
            ours.sendAction(ours.action, to: ours.target)
            await settle { labelled("Find… shortcut", in: settings()) != nil }
            record("shortcuts: typing in it filters the rows and clearing it brings them back", filtered && labelled("Find… shortcut", in: settings()) != nil)

            let kept = await typed("Split", into: ours)
            await settle { labelled("Find… shortcut", in: settings()) == nil }
            record("shortcuts: while typing, the search text stays between the magnifier and the clear button", kept.ok, kept.detail)
            // the ring is stroked just outside the capsule, which reaches past the field at each end
            func ringed() -> Bool {
                guard let content = ours.window?.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return false }
                content.cacheDisplay(in: content.bounds, to: rep)
                let at = ours.convert(NSPoint(x: -SettingsSearchField.inset - 1.5, y: ours.bounds.midY), to: content)
                let scale = Double(rep.pixelsWide) / content.bounds.width
                let colour = rep.colorAt(x: Int(at.x * scale), y: Int((content.isFlipped ? at.y : content.bounds.height - at.y) * scale))?
                    .usingColorSpace(.sRGB)
                return colour.map { $0.blueComponent - $0.redComponent > 0.1 } ?? false
            }
            try? await Task.sleep(for: .milliseconds(300))
            let focused = ringed()
            ours.window?.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(300))
            record(
                "shortcuts: the pane's search field wears the focus colour round its capsule while it has the keyboard, and only then",
                focused && !ringed(), "focused \(focused), after \(ringed())")
            ours.stringValue = ""
            ours.sendAction(ours.action, to: ours.target)

            // Reset All asks first: cancelled, nothing changes
            shortcuts.set(combo("⌃⌥K"), for: .find)
            await settle { labelled("Changed", in: settings()) != nil }
            let asked = await tapLabelled("Reset All", in: settings())
            await settle(.seconds(5)) { settings()?.attachedSheet != nil }
            let sheet = settings()?.attachedSheet
            let held = shortcuts.isCustom(.find)
            // the alert's own buttons, by title
            func press(_ title: String) -> Bool {
                func buttons(_ view: NSView?) -> [NSButton] {
                    guard let view else { return [] }
                    return [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(buttons)
                }
                guard let button = buttons(settings()?.attachedSheet?.contentView).first(where: { $0.title == title }) else { return false }
                button.performClick(nil)
                return true
            }
            let cancelled = press("Cancel")
            await settle(.seconds(5)) { settings()?.attachedSheet == nil }
            record(
                "shortcuts: Reset All asks first, and cancelling changes nothing",
                asked && sheet != nil && held && cancelled && shortcuts.isCustom(.find),
                "asked \(asked), sheet \(sheet != nil), cancelled \(cancelled), still changed \(shortcuts.isCustom(.find))")
            _ = await tapLabelled("Reset All", in: settings())
            await settle(.seconds(5)) { settings()?.attachedSheet != nil }
            let confirmed = press("Reset")
            await settle(.seconds(5)) { shortcuts.custom.isEmpty }
            record("shortcuts: confirming resets every shortcut", confirmed && shortcuts.custom.isEmpty)
            settings()?.attachedSheet.map { settings()?.endSheet($0) }
        } else {
            record("shortcuts: the pane's search field is set as the sidebar's and takes no focus as the pane opens", false, "pane \(field("Search by name or keys") != nil), sidebar \(field("Search settings") != nil)")
        }

        // Passwords searches through the same field, with its count of matches inside
        let logins = ["zqshortcut-a", "zqshortcut-b"].enumerated().map { index, name in
            PasswordStore.shared.save(origin: "https://zqshortcut\(index).example", username: name, password: "x", in: Profile.defaultID)
        }
        defer { logins.forEach(PasswordStore.shared.delete) }
        // from another pane, with a different profile page left open
        ProfilesNavigator.shared.page = .clearData
        await settle(.seconds(5)) { settings()?.attachedSheet == nil }
        SettingsSpotlight.shared.reveal(.savedPasswords)
        await settle(.seconds(10)) { field("Search websites and usernames") != nil }
        let shown = "window \(settings()?.title ?? "none"), pending \(String(describing: SettingsSpotlight.shared.pending)), sheet \(settings()?.attachedSheet != nil), hidden \(NSApp.isHidden), seen \(settings()?.occlusionState.contains(.visible) == true), fields \(fields(settings()?.contentView?.superview).map { $0.placeholderString ?? "nil" }), page \(String(describing: ProfilesNavigator.shared.page))"
        if let passwords = field("Search websites and usernames") {
            let idle = passwords.currentEditor() == nil && labelled("2 matches", in: settings()) == nil
            let both = await typed("zqshortcut", into: passwords)
            await settle { labelled("2 matches", in: settings()) != nil }
            let two = labelled("2 matches", in: settings()) != nil
            passwords.currentEditor()?.insertText("-a")
            await settle { labelled("1 match", in: settings()) != nil }
            let one = labelled("1 match", in: settings()) != nil
            record(
                "passwords: the search is the shared glass field: no focus on opening, text clear of the magnifier and the count",
                idle && both.ok, "idle \(idle), \(both.detail)")
            record("passwords: searching filters the sites and counts the matches inside the field", two && one, "two \(two), one \(one)")
            passwords.window?.makeFirstResponder(nil)
        } else {
            record("passwords: the search is the shared glass field: no focus on opening, text clear of the magnifier and the count", false, "no field: \(shown)")
        }
        settings()?.close()

        // a command-bar action with no menu item runs from its key: ⌃⌥K (key code 40)
        shortcuts.custom = [:]
        shortcuts.set(combo("⌃⌥K"), for: .keepLoaded)
        if let window = NSApp.windows.first(where: { BrowserWindows.shared.manager(for: $0) === manager }) { becomeKey(window) }
        let page = manager.newTab(url: URL(string: "https://shortcuts.selftest.example/")!)
        defer { manager.close(page) }
        await settle { manager.unlockedContentTab === page }
        let title = CommandBarEngine(manager: manager).action("keep-loaded")?.title
        let ran = shortcuts.runBarAction(key(40, [.control, .option]))
        let after = CommandBarEngine(manager: manager).action("keep-loaded")?.title
        record(
            "shortcuts: a command-bar action given a key runs from it",
            ran && title == "Keep Tab Loaded" && after == "Stop Keeping Tab Loaded" && !shortcuts.runBarAction(key(40, .command)),
            "ran \(ran), \(title ?? "nil") → \(after ?? "nil")")
        if ran { _ = shortcuts.runBarAction(key(40, [.control, .option])) }

        func barFinds(_ input: String, _ id: String) -> Bool {
            CommandBarEngine(manager: manager).items(input: input, scope: nil, textHits: [], suggestions: [])
                .contains { if case .action(let action) = $0.kind { action.id == id } else { false } }
        }
        let media = await SettingsSearch.shared.search("picture in picture").prefix(5)
        record(
            "shortcuts: the Mini-Player is still found as picture in picture, in Shortcuts, Settings and the command bar",
            found("picture in picture", near: false) == ["Mini-Player"] && barFinds("picture in picture", "pip")
                && media.contains { $0.entry.section == "Mini-Player" },
            "shortcuts \(found("picture in picture", near: false)), settings \(media)")
        record(
            "shortcuts: Clear Unpinned Tabs is still found as today, in Shortcuts and the command bar",
            found("today", near: false) == ["Clear Unpinned Tabs"] && barFinds("today", "clear-today"),
            "shortcuts \(found("today", near: false))")
    }
}
#endif
