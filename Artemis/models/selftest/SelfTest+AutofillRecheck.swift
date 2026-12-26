// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// Settings' address and card editors when the display sleeps: the sheet closes, and Edit asks before it opens again
    static func testAutofillRecheck(manager: TabManager) async {
        let (store, restore) = scratchAutofill()
        var settings: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        var asked = 0
        var answer = true
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }
        defer {
            settings?.attachedSheet.map { settings?.endSheet($0) }
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settings?.close()
            restore()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        func check(_ name: String, _ kind: OwnerUnlock.Kind) async {
            UserDefaults.standard.set(UnlockPolicy.fiveMinutes.rawValue, forKey: kind.key)
            OwnerUnlock.unlockedAt = nil
            (asked, answer) = (0, true)
            ProfilesNavigator.show(.autofill, for: manager.currentProfile.id)
            await settle(.seconds(10)) { labelled("Edit", in: settings) != nil }
            guard let pane = settings else { return record("autofill recheck: \(name)'s editor opens", false, "no Settings") }
            _ = await tapLabelled("Edit", in: pane)
            await settle(.seconds(5)) { pane.attachedSheet != nil }
            let opened = pane.attachedSheet != nil && asked == 1
            workspace.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
            // the wake follows, so WebKit doesn't stay prepared for a sleep that never came
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
            await settle(.seconds(5)) { pane.attachedSheet == nil }
            let closed = pane.attachedSheet == nil
            answer = false
            _ = await tapLabelled("Edit", in: pane)
            await settle(.seconds(2)) { asked == 2 }
            try? await Task.sleep(for: .milliseconds(600))
            record(
                "autofill recheck: display sleep closes \(name)'s editor, and Edit asks before it opens again",
                opened && closed && asked == 2 && pane.attachedSheet == nil,
                "opened \(opened), closed \(closed), asked \(asked), sheet \(pane.attachedSheet != nil)")
            pane.attachedSheet.map { pane.endSheet($0) }
        }
        var address = SavedAddress()
        (address.givenName, address.street, address.city, address.country) = ("Ada", "1 Example Street", "London", "GB")
        store.save(address)
        await check("an address", .addresses)
        store.delete(address)
        let card = SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .visa, last4: "4242")
        _ = store.save(card, number: "4242424242424242", code: "123")
        await check("a card", .cards)
    }
}
#endif
