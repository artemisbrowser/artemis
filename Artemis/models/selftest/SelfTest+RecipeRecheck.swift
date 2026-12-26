// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a suggested password's editor when the display sleeps: untouched it closes, typed in it stays with its root hidden
    static func testRecipeRecheck(manager: TabManager) async {
        let store = PasswordStore.shared, defaults = UserDefaults.standard, profile = manager.currentProfile.id
        guard store.recipes(in: profile).isEmpty else {
            return record("recipe recheck: the lab profile starts with no suggested password", false)
        }
        let recipe = PasswordRecipe(name: "Recheck Recipe", root: "recheck-root-", profileID: PasswordStore.stored(profile))
        store.save(recipe)
        var settings: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        let key = OwnerUnlock.Kind.passwords.key
        let (pane, check, unlockedAt, policy) = (
            defaults.string(forKey: SettingsView.paneKey), OwnerUnlock.check, OwnerUnlock.unlockedAt, defaults.object(forKey: key))
        var asked = 0
        var answer = true
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }
        defaults.set(UnlockPolicy.fiveMinutes.rawValue, forKey: key)
        OwnerUnlock.unlockedAt = nil
        setAssistive(true)
        defer {
            setAssistive(false)
            settings?.attachedSheet.map { settings?.endSheet($0) }
            defaults.set(pane, forKey: SettingsView.paneKey)
            settings?.close()
            store.delete(recipe)
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
            defaults.set(policy, forKey: key)
        }
        ProfilesNavigator.show(.passwords, for: profile)
        await settle(.seconds(10)) { labelled("Edit", in: settings) != nil }
        guard let window = settings else { return record("recipe recheck: Settings shows the suggested password", false, "no Settings") }
        func sleepDisplay() async {
            let workspace = NSWorkspace.shared.notificationCenter
            workspace.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
            // the wake follows, so WebKit doesn't stay prepared for a sleep that never came
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
            try? await Task.sleep(for: .milliseconds(800))
        }
        func editor() async -> NSWindow? {
            _ = await tapLabelled("Edit", in: window)
            await settle(.seconds(5)) { window.attachedSheet != nil }
            return window.attachedSheet
        }
        func fields(_ view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap { $0 } + view.subviews.flatMap(fields) }

        let untouched = await editor() != nil && asked == 1
        await sleepDisplay()
        await settle(.seconds(5)) { window.attachedSheet == nil }
        record(
            "recipe recheck: display sleep closes an editor nothing was typed in",
            untouched && window.attachedSheet == nil, "opened behind one check \(untouched), sheet \(window.attachedSheet != nil)")
        window.attachedSheet.map { window.endSheet($0) }

        guard let sheet = await editor(), let content = sheet.contentView,
            let name = fields(content).first(where: { $0.stringValue == recipe.name }), sheet.makeFirstResponder(name),
            let typing = name.currentEditor() as? NSTextView
        else { return record("recipe recheck: the editor opens again and its name can be typed over", false, "asked \(asked)") }
        typing.insertText("Recheck Typed", replacementRange: NSRange(location: 0, length: (typing.string as NSString).length))
        func rootShows() -> Bool { fields(content).contains { !($0 is NSSecureTextField) && $0.stringValue == recipe.root } }
        _ = await tapLabelled("Show root", in: sheet)
        await settle(.seconds(3), until: rootShows)
        let shown = rootShows() && asked == 2
        await sleepDisplay()
        let kept = window.attachedSheet === sheet && fields(content).contains { $0.stringValue == "Recheck Typed" }
        let hidden = !rootShows() && labelled("Show root", in: sheet) != nil
        answer = false
        _ = await tapLabelled("Show root", in: sheet)
        await settle(.seconds(2)) { asked == 3 }
        try? await Task.sleep(for: .milliseconds(400))
        let refused = asked == 3 && !rootShows()
        answer = true
        _ = await tapLabelled("Show root", in: sheet)
        await settle(.seconds(3), until: rootShows)
        record(
            "recipe recheck: display sleep leaves a typed-in editor open with its root hidden, and showing it asks",
            shown && kept && hidden && refused && asked == 4 && rootShows(),
            "shown \(shown), kept with its typing \(kept), hidden \(hidden), refused \(refused), asked \(asked), root showing \(rootShows())")
    }
}
#endif
