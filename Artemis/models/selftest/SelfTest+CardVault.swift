// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// the card popover as assistive apps and the screen see it; `shots` also images it, Dark then Light, into
    /// `ARTEMIS_BENCH_DIR/cardshots`
    static func testCardVault(manager: TabManager, shots: Bool) async {
        guard let window = mainWindow() else { return record("card vault: a main window is up", false) }
        let (store, restore) = scratchAutofill()
        let previous = manager.selectedTabID, collapsed = manager.isSidebarCollapsed, appearance = NSApp.appearance
        let revealFor = CardVaultPanel.revealFor
        let tab = manager.newTab(url: nil, select: true)
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        defer {
            manager.isCardVaultOpen = false
            manager.close(tab)
            manager.selectedTabID = previous
            manager.isSidebarCollapsed = collapsed
            NSApp.appearance = appearance
            CardVaultPanel.revealFor = revealFor
            if NSApp.responds(to: enhanced) { NSApp.perform(enhanced, with: NSNumber(value: false)) }
            restore()
        }
        let profile = PasswordStore.stored(tab.loginProfile)
        store.save(
            SavedCard(nickname: "Personal", holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "",
                profileID: profile),
            number: "4242 4242 4242 4242", code: "737")
        store.save(
            SavedCard(holder: "Ada Lovelace", expiryMonth: 11, expiryYear: 2031, brand: .other, last4: "", profileID: profile),
            number: "5555 5555 5555 4444")
        OwnerUnlock.check = { _ in true }
        manager.isSidebarCollapsed = false
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        await loadAutofill(tab, autofillCardForm, at: "https://shop.autofill.example/")
        if NSApp.responds(to: enhanced) { NSApp.perform(enhanced, with: NSNumber(value: true)) }

        func popover() -> NSWindow? { NSApp.windows.first { $0.isVisible && "\(type(of: $0))".contains("Popover") } }
        func ax(_ element: NSObject, _ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
        func elements(_ element: NSObject, depth: Int = 0) -> [NSObject] {
            guard depth < 40 else { return [] }
            return [element] + (ax(element, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
                .flatMap { elements($0, depth: depth + 1) }
        }
        func said() -> [String] {
            guard let popover = popover() else { return [] }
            return elements(popover).flatMap { e in
                ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { ax(e, $0) as? String }
            }
        }
        func press(_ label: String) {
            let pressable = Selector(("accessibilityPerformPress"))
            let found = popover().map { elements($0) }?.filter {
                (ax($0, "accessibilityLabel") as? String)?.hasPrefix(label) == true && $0.responds(to: pressable)
            }
            _ = (found?.first { ax($0, "accessibilityRole") as? String == "AXButton" } ?? found?.first)?.perform(pressable)
        }
        func open() async -> Bool {
            manager.isCardVaultOpen = false
            manager.isCommandBarVisible = false
            await settle(.seconds(2)) { popover() == nil }
            manager.toggleCardVault()
            await settle(.seconds(5)) { said().contains { $0.contains("Personal •••• 4242") } }
            return said().contains { $0.contains("Personal •••• 4242") }
        }
        func unlocked() async -> Bool {
            press("Personal •••• 4242")
            await settle(.seconds(3)) { said().contains("Card number, hidden") }
            return said().contains("Card number, hidden")
        }
        func revealed() async -> Bool {
            press("Reveal")
            await settle(.seconds(2)) { said().contains("Card number, revealed") }
            return said().contains("Card number, revealed")
        }
        let digits = ["4242424242424242", "4242 4242 4242 4242", "737"]

        let opened = await open()
        record(
            "card vault: its toggle opens the popover from the address bar, listing the profile's cards", opened,
            "\(manager.isCardVaultOpen) \(manager.isSidebarSettled) \(manager.isCommandBarVisible) \(said().prefix(6))")
        guard opened else { return }
        let wasUnlocked = await unlocked()
        let wasRevealed = await revealed()
        let shown = wasUnlocked && wasRevealed
        let heard = said()
        record(
            "card vault: a revealed number and code are never read out, only named as revealed",
            shown && heard.contains("Security code, revealed") && !heard.contains { line in digits.contains { line.contains($0) } },
            heard.filter { $0.contains("Card") || $0.contains("code") }.joined(separator: " | "))
        popover().map { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: $0) }
        await settle(.seconds(2)) { popover() == nil || said().contains("Card number, hidden") }
        record(
            "card vault: a revealed number hides again once its popover is no longer key",
            shown && (popover() == nil || said().contains("Card number, hidden")), said().joined(separator: " | "))
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)

        CardVaultPanel.revealFor = .milliseconds(300)
        let reopened = await open()
        let reunlocked = await unlocked()
        let rerevealed = await revealed()
        let timed = reopened && reunlocked && rerevealed
        await settle(.seconds(2)) { said().contains("Card number, hidden") }
        record("card vault: a revealed number hides itself again after a moment", timed && said().contains("Card number, hidden"))
        CardVaultPanel.revealFor = revealFor

        let openToAdd = await open()
        var isAsked = false, mayAnswer = false
        OwnerUnlock.check = { _ in
            isAsked = true
            await settle(.seconds(10)) { mayAnswer }
            return true
        }
        press("Personal •••• 4242")
        await settle(.seconds(3)) { isAsked }
        press("Add Card")
        await settle(.seconds(3)) { said().contains("Cancel") }
        let adding = said().contains("Cancel")
        mayAnswer = true
        try? await Task.sleep(for: .milliseconds(500))
        press("Cancel")
        await settle(.seconds(3)) { said().contains("Add Card") }
        let listed = said()
        record(
            "card vault: an unlock that ends after Add Card was pressed opens no card",
            openToAdd && isAsked && adding && listed.contains("Add Card") && !listed.contains("Card number, hidden"),
            "\(openToAdd) \(isAsked) \(adding) \(listed.joined(separator: " | "))")
        OwnerUnlock.check = { _ in true }

        final class Items: @unchecked Sendable {
            var held: [String: Data] = [:]
            var hidesCodes = false
        }
        let items = Items()
        let codesFile = FileManager.default.temporaryDirectory.appendingPathComponent("card-vault-\(UUID().uuidString).json")
        let codes = AutofillStore(
            file: codesFile,
            vault: CardVault(
                put: { items.held[$0] = $1; return true },
                read: { items.hidesCodes && $0.hasSuffix(".cvc") ? nil : items.held[$0] }, delete: { items.held[$0] = nil }))
        let coded = SavedCard(
            nickname: "Personal", holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .visa, last4: "4242", profileID: profile)
        codes.save(coded, number: "4242 4242 4242 4242", code: "737")
        AutofillStore.shared = codes
        items.hidesCodes = true
        let openToEdit = await open()
        let unlockedToEdit = await unlocked()
        press("Edit…")
        await settle(.seconds(3)) { said().contains("Save") }
        let before = codes.cards.first?.updated
        // off until the stored number and code have been read
        await settle(.seconds(3)) {
            press("Save")
            return codes.cards.first?.updated != before
        }
        let saved = codes.cards.first?.updated != before
        items.hidesCodes = false
        let keptCode = codes.securityCode(for: coded)
        record(
            "card vault: saving a card whose security code couldn't be read keeps that code",
            openToEdit && unlockedToEdit && saved && keptCode == "737", "\(openToEdit) \(unlockedToEdit) \(saved) \(keptCode ?? "none")")
        AutofillStore.shared = store
        codes.saveNow(keepsBackup: false)
        try? FileManager.default.removeItem(at: codesFile)

        let openWithPage = await open()
        manager.selectedTabID = nil
        await settle(.seconds(2)) { !manager.isCardVaultOpen }
        let closedWithPage = !manager.isCardVaultOpen
        manager.toggleCardVault()
        let openedBlank = manager.isCardVaultOpen
        manager.selectedTabID = tab.id
        await settle(.seconds(2)) { popover() != nil }
        record(
            "card vault: it closes with its page, and with no page its key leaves nothing to pop open later",
            openWithPage && closedWithPage && !openedBlank && popover() == nil,
            "\(openWithPage) \(closedWithPage) \(openedBlank) \(popover() != nil)")

        guard shots else { return }
        typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray").map {
            unsafeBitCast($0, to: CreateFromArray.self)
        }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "cardshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var missing: [String] = []
        func shoot(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(500))
            // the shield keeps secrets out of captures; these cards are fakes
            guard let popover = popover() else { return missing.append(name) }
            popover.sharingType = .readOnly
            try? await Task.sleep(for: .milliseconds(300))
            // over the browser window, which the popover's material blends with; only Artemis's own windows
            var ids = [popover.windowNumber, window.windowNumber].map { UnsafeRawPointer(bitPattern: $0) }
            let top = (NSScreen.screens.first?.frame.maxY ?? 0) - popover.frame.maxY
            let bounds = CGRect(x: popover.frame.minX, y: top, width: popover.frame.width, height: popover.frame.height)
            let image = CFArrayCreate(nil, &ids, ids.count, nil).flatMap { createImage?(bounds, $0, 1 << 3)?.takeRetainedValue() }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil { missing.append(name) }
        }
        for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            NSApp.appearance = NSAppearance(named: look)
            guard await open() else {
                missing.append(name)
                continue
            }
            await shoot("\(name)-list")
            _ = await unlocked()
            await shoot("\(name)-open")
            _ = await revealed()
            await shoot("\(name)-revealed")
        }
        record("card shots: the list, an open card and a revealed one, Dark and Light", missing.isEmpty, missing.joined(separator: ", "))
    }
}
#endif
