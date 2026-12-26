// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// the Scopes pictures in Settings by VoiceOver, by keyboard, through undo and from search
    static func testScopePicker() async {
        let defaults = UserDefaults.standard, stored = defaults.object(forKey: ScopeLayout.key), pane = defaults.object(forKey: SettingsView.paneKey)
        defaults.removeObject(forKey: ScopeLayout.key)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        defer {
            settings()?.close()
            SettingsSpotlight.shared.lit = nil
            defaults.set(stored, forKey: ScopeLayout.key)
            defaults.set(pane, forKey: SettingsView.paneKey)
        }
        SettingsSpotlight.shared.reveal(.scopeLayout)
        func ax(_ element: NSObject, _ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
        func label(_ element: NSObject) -> String { ax(element, "accessibilityLabel") as? String ?? "" }
        func elements(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 40 else { return [] }
            return [element] + (ax(element, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        /// the group named after the row, and the pictures in it
        func pictures() -> [NSObject] {
            guard let group = settings().flatMap({ elements($0).first { label($0) == "Scopes" && !elements($0).filter { label($0) == "Ring" }.isEmpty } })
            else { return [] }
            return elements(group).filter { ax($0, "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue }
        }
        /// the names read as selected
        func chosen() -> [String] { pictures().filter { ax($0, "isAccessibilitySelected") as? Bool == true }.map(label) }
        func layout() -> String { defaults.string(forKey: ScopeLayout.key) ?? ScopeLayout.ring.rawValue }
        await settle(.seconds(10)) { pictures().count == 2 }
        guard let window = settings(), pictures().count == 2 else {
            return record("scope picker: VoiceOver finds both pictures in a group named Scopes", false, "\(pictures().map(label))")
        }
        becomeKey(window)
        await settle { window.isKeyWindow }
        record(
            "scope picker: VoiceOver finds two buttons, Ring and Snug, in a group named Scopes, and Ring reads as selected",
            pictures().map(label) == ["Ring", "Snug"] && chosen() == ["Ring"], "\(pictures().map(label)), selected \(chosen())")

        _ = pictures().last?.perform(Selector(("accessibilityPerformPress")))
        await settle { chosen() == ["Snug"] }
        record(
            "scope picker: pressing Snug with VoiceOver picks it, and only it reads as selected", layout() == "hug" && chosen() == ["Snug"],
            "layout \(layout()), selected \(chosen())")
        let undo = window.undoManager, name = undo?.undoActionName ?? "none"
        undo?.undo()
        await settle { chosen() == ["Ring"] }
        let undone = layout()
        undo?.redo()
        await settle { chosen() == ["Snug"] }
        record(
            "scope picker: the pick undoes and redoes as Change Scopes", name == "Change Scopes" && undone == "ring" && layout() == "hug",
            "\(name), undone to \(undone), redone to \(layout()), window key \(window.isKeyWindow)")
        undo?.undo()
        await settle { chosen() == ["Ring"] }

        for words in ["snug", "command options", "hold command"] {
            let found = await SettingsSearch.shared.search(words)
            record("scope picker: searching Settings for \(words) finds Scopes", found.prefix(3).contains(.scopeLayout), "\(found.prefix(4))")
        }

        let was = NSApp.isFullKeyboardAccessEnabled
        guard let flags = keyboardNavigationFlags(), (flags[0] & 2 != 0) == was else {
            return note("scope picker: could not switch keyboard navigation on in the lab, keyboard records skipped")
        }
        let saved = (flags[0], flags[1])
        defer { (flags[0], flags[1]) = saved }
        (flags[0], flags[1]) = (flags[0] | 2, 1)
        guard NSApp.isFullKeyboardAccessEnabled else {
            return note("scope picker: could not switch keyboard navigation on in the lab, keyboard records skipped")
        }
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        NSApp.perform(enhanced, with: NSNumber(value: true))
        defer { NSApp.perform(enhanced, with: NSNumber(value: false)) }
        func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        func focused() -> String { (ax(NSApp, "accessibilityFocusedUIElement") as? NSObject).map(label) ?? "-" }
        func arrow(_ right: Bool) async {
            await key(String(UnicodeScalar(right ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)!), right ? 124 : 123, [.numericPad, .function])
        }
        _ = elements(window)
        window.makeFirstResponder(nil)
        var trail: [String] = []
        for _ in 0..<60 where focused() != "Ring" {
            await key("\t", 48)
            trail.append(focused())
        }
        record("scope picker: Tab reaches the pictures", focused() == "Ring", "\(trail)")
        guard focused() == "Ring" else { return }
        var steps: [String] = [], times: [Int] = []
        for right in [true, true, false, false] {
            let start = CACurrentMediaTime()
            await arrow(right)
            await settle { focused() == (right ? "Snug" : "Ring") }
            times.append(Int((CACurrentMediaTime() - start) * 1000))
            steps.append("\(layout()) \(focused())")
        }
        record(
            "scope picker: → picks Snug and ← picks Ring, the keyboard goes with the pick, and neither end wraps",
            steps == ["hug Snug", "hug Snug", "ring Ring", "ring Ring"], "\(steps), read after \(times) ms")
        await key("\t", 48)
        let next = focused()
        await key(" ", 49)
        await settle { layout() == "hug" }
        record("scope picker: Tab goes on to Snug and Space picks it", next == "Snug" && layout() == "hug", "focused \(next), layout \(layout())")
    }
}
#endif
