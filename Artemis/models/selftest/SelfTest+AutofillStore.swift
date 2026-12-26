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
    static func testAutofillStore(manager: TabManager) async {
        let (store, restore) = scratchAutofill()
        defer { restore() }
        record(
            "autofill: card numbers pass Luhn and name their brand",
            CardBrand.isValid("4242 4242 4242 4242") && !CardBrand.isValid("4242424242424241") && !CardBrand.isValid("4242")
                && CardBrand(number: "4242424242424242") == .visa && CardBrand(number: "2223003122003222") == .mastercard
                && CardBrand(number: "378282246310005") == .amex)
        record(
            "autofill: a card number must be a length its network issues",
            !CardBrand.isValid("555555555555442") && !CardBrand.isValid("3782822463100052")
                && !CardBrand.isValid("42424242424242") && CardBrand.isValid("378282246310005"))
        record(
            "autofill: card numbers are spaced as printed",
            CardBrand.grouped("4242424242424242") == "4242 4242 4242 4242"
                && CardBrand.grouped("3782-822463-10005") == "3782 822463 10005"
                && CardBrand.grouped("36227206271667") == "3622 720627 1667"
                && CardBrand.grouped("42424242424242424242") == "4242 4242 4242 4242 424")
        let year = Calendar.current.component(.year, from: Date())
        record(
            "autofill: a card past its expiry month reads as expired",
            SavedCard(expiryMonth: 12, expiryYear: year - 1, brand: .visa, last4: "4242").isExpired
                && !SavedCard(expiryMonth: 1, expiryYear: year + 1, brand: .visa, last4: "4242").isExpired)
        record(
            "autofill: countries resolve from codes and names",
            AutofillStore.countryCode("de") == "DE" && AutofillStore.countryCode("Germany") == "DE"
                && AutofillStore.countryCode("United Kingdom") == "GB" && AutofillStore.countryCode("Nowhere") == nil)

        let other = manager.createProfile(name: "SelfTest Autofill", icon: "star")
        let elsewhere = other.id
        let address = SavedAddress(givenName: "Ada", street: "12 Byron Road", city: "London", postalCode: "N1 1AA", country: "GB")
        store.save(address)
        let card = SavedCard(holder: "Ada", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "", profileID: elsewhere)
        let kept = store.save(card, number: "4242424242424242")
        let saved = store.cards(in: elsewhere).first
        record(
            "autofill: a saved card keeps its brand and last four, its number in the vault",
            kept && saved?.brand == .visa && saved?.last4 == "4242" && saved.flatMap { store.number(for: $0) } == "4242424242424242")
        record("autofill: a card is found again by its number", store.card(numbered: "4242 4242 4242 4242", in: elsewhere)?.id == card.id)
        store.save(SavedAddress(givenName: "Other", street: "1 Elsewhere", profileID: elsewhere))
        record(
            "autofill: each profile keeps its own addresses and cards",
            store.addresses(in: Profile.defaultID).map(\.id) == [address.id] && store.cards(in: Profile.defaultID).isEmpty
                && store.addresses(in: elsewhere).count == 1)
        record(
            "autofill: the same street and postcode is the same place, and a resubmit merges into it",
            address.isSamePlace(as: SavedAddress(street: "12 byron road", postalCode: "n11aa"))
                && address.merging(SavedAddress(city: "Islington")).city == "Islington"
                && address.merging(SavedAddress(city: "Islington")).givenName == "Ada")

        let quitFile = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-quit-\(UUID().uuidString).json")
        let noNumbers = CardVault(put: { _, _ in true }, read: { _ in nil }, delete: { _ in })
        let quitting = AutofillStore(file: quitFile, vault: noNumbers)
        let late = SavedAddress(givenName: "Late", street: "9 Quit Street")
        quitting.save(late)
        quitting.saveNow()
        record(
            "autofill: a change flushed by the quit save is on disk when it returns",
            AutofillStore(file: quitFile, vault: noNumbers).addresses.contains { $0.id == late.id })
        for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: quitFile.path + suffix) }

        let deletedKeys = OSAllocatedUnfairLock(initialState: Set<String>())
        let slowDeletes = CardVault(
            put: { _, _ in true }, read: { _ in nil },
            delete: { key in
                Thread.sleep(forTimeInterval: 0.05)
                deletedKeys.withLock { _ = $0.insert(key) }
            })
        let deleting = AutofillStore(file: quitFile, vault: slowDeletes)
        let doomed = SavedCard(holder: "Late", expiryMonth: 4, expiryYear: 2029, brand: .visa, last4: "4242")
        deleting.save(doomed, number: "4242424242424242")
        deleting.delete(doomed)
        deleting.saveNow()
        record(
            "autofill: a deleted card's number is gone from the Keychain when the quit save returns",
            deletedKeys.withLock { $0.contains(doomed.id.uuidString) })
        for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: quitFile.path + suffix) }

        try? await Task.sleep(for: .milliseconds(300))
        let file = FileManager.default.temporaryDirectory
        let written = (try? FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("autofill-selftest-") && $0.pathExtension == "json" }
            .compactMap { try? Data(contentsOf: $0) }.compactMap { String(data: $0, encoding: .utf8) } ?? []
        record(
            "autofill: the saved file names the card's last four but never its number",
            written.contains { $0.contains("\"last4\":\"4242\"") } && !written.contains { $0.contains("4242424242424242") })

        store.deleteAll(in: elsewhere)
        record(
            "autofill: deleting a profile deletes its addresses, cards and card numbers",
            store.cards(in: elsewhere).isEmpty && store.addresses(in: elsewhere).isEmpty && store.number(for: card) == nil)
        manager.deleteProfile(other)

        let body: [String: Any] = [
            "type": "submit",
            "address": ["given": "Grace", "family": "Hopper", "street": "1 Navy Way", "city": "Arlington", "postal": "22201", "country": ["US", "United States"]],
            "card": ["number": "5555555555554444", "name": "Grace Hopper", "month": 7, "year": 2030],
        ]
        let burner = makeIncognito(from: manager)
        if let page = burner.currentSpace.tabs.first {
            Autofill.shared.learn(body, origin: "https://shop.autofill.example", in: page)
            record("autofill: an incognito submit never offers to save", page.autofillOffer == nil && page.isPrivate)
        }
        burner.windowWillClose()
        let tab = manager.newTab(url: nil, select: false)
        await loadAutofill(tab, "<html></html>", at: "https://shop.autofill.example/")
        Autofill.shared.learn(body, origin: "https://shop.autofill.example", in: tab)
        let offer = tab.autofillOffer
        record(
            "autofill: a normal submit offers the new address and card, holding no security code",
            offer?.address?.name == "Grace Hopper" && offer?.address?.country == "US" && offer?.card?.brand == .mastercard
                && offer?.card?.last4 == "4444" && offer?.number == "5555555555554444" && offer?.updatesCard == false)
        Autofill.shared.learn(body, origin: "http://shop.autofill.example", in: tab)
        record("autofill: an http submit never offers its card", tab.autofillOffer?.card == nil)
        manager.close(tab)

        let legacy = Data("""
            {"id":"\(UUID().uuidString)","holder":"Ada","expiryMonth":5,"expiryYear":2030,"brand":"visa","last4":"4242","created":0,"updated":0}
            """.utf8)
        let old = try? JSONDecoder().decode(SavedCard.self, from: legacy)
        record(
            "autofill: a card saved before nicknames and codes decodes with neither",
            old?.holder == "Ada" && old?.nickname == "" && old?.hasSecurityCode == false)

        final class Items: @unchecked Sendable { var items: [String: Data] = [:] }
        final class Refusing: @unchecked Sendable {
            var items: [String: Data] = [:]
            var refusesNumbers = false
        }
        let refusing = Refusing()
        let refusingFile = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-refusing-\(UUID().uuidString).json")
        defer { for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: refusingFile.path + suffix) } }
        let refused = AutofillStore(
            file: refusingFile,
            vault: CardVault(
                put: { key, data in
                    guard key.hasSuffix(".cvc") || !refusing.refusesNumbers else { return false }
                    refusing.items[key] = data
                    return true
                },
                read: { refusing.items[$0] }, delete: { refusing.items[$0] = nil }))
        let codedCard = SavedCard(holder: "Kept Code", expiryMonth: 1, expiryYear: 2030, brand: .other, last4: "")
        refused.save(codedCard, number: "4111 1111 1111 1111", code: "123")
        refusing.refusesNumbers = true
        let clearedFailed = !refused.save(codedCard, number: "5555 5555 5555 4444", code: "")
        let stillCoded = refused.cards.first { $0.id == codedCard.id }?.hasSecurityCode == true && refused.securityCode(for: codedCard) == "123"
        let fresh = SavedCard(holder: "New Card", expiryMonth: 2, expiryYear: 2031, brand: .other, last4: "")
        let freshFailed = !refused.save(fresh, number: "4242 4242 4242 4242", code: "999")
        let orphans = refusing.items.keys.filter { $0.hasPrefix(fresh.id.uuidString) }
        record(
            "autofill: a card whose number fails to save keeps its security code as it was, and a new one leaves none behind",
            clearedFailed && stillCoded && freshFailed && orphans.isEmpty, "\(clearedFailed) \(stillCoded) \(freshFailed) \(orphans)")

        // the save prompt while the Keychain refuses, then while the file can't be read
        AutofillStore.shared = refused
        let asking = manager.newTab(url: nil, select: false)
        await loadAutofill(asking, "<html></html>", at: "https://shop.autofill.example/")
        Autofill.shared.learn(body, origin: "https://shop.autofill.example", in: asking)
        let asked = asking.autofillOffer?.card != nil && asking.autofillOffer?.address != nil
        await Autofill.shared.accept(in: asking)
        let stillAsking = asking.autofillOffer?.card != nil && asking.autofillOffer?.number == "5555555555554444"
        let addressOnce = asking.autofillOffer?.address == nil && refused.addresses.count == 1
        refusing.refusesNumbers = false
        await Autofill.shared.accept(in: asking)
        record(
            "autofill: Save keeps asking about a card the Keychain refused, and saves it once it is taken",
            asked && stillAsking && addressOnce && asking.autofillOffer == nil
                && refused.card(numbered: "5555555555554444", in: asking.loginProfile) != nil && refused.addresses.count == 1,
            "asked \(asked), still \(stillAsking), addresses \(refused.addresses.count)")
        let moved = refused.addresses.first.map { old in
            var new = old
            new.city = "Alexandria"
            return new
        }
        asking.autofillOffer = AutofillOffer()
        asking.autofillOffer?.address = moved
        asking.autofillOffer?.updatesAddress = true
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = { $0 == refusingFile ? CocoaError(.fileWriteOutOfSpace) : nil }
        }
        await Autofill.shared.accept(in: asking)
        let unsaved = asking.autofillOffer?.address == moved && refused.addresses.map(\.city) == ["Arlington"]
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.writeFailure = nil }
        await Autofill.shared.accept(in: asking)
        let reread = AutofillStore(file: refusingFile, vault: CardVault(put: { _, _ in true }, read: { _ in nil }, delete: { _ in }))
        record(
            "autofill: Save keeps asking about an address the disk refused, changes nothing until then, and saves it once it lands",
            moved != nil && unsaved && asking.autofillOffer == nil && reread.addresses.map(\.city) == ["Alexandria"],
            "unsaved \(unsaved), on disk \(reread.addresses.map(\.city))")
        let brokenFile = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-broken-\(UUID().uuidString).json")
        defer { AppStorageLocation.discardUnreadable(of: brokenFile) }
        try? Data("not json".utf8).write(to: brokenFile)
        AutofillStore.shared = AutofillStore(file: brokenFile, vault: CardVault(put: { _, _ in true }, read: { _ in nil }, delete: { _ in }))
        Autofill.shared.learn(body, origin: "https://shop.autofill.example", in: asking)
        record(
            "autofill: nothing offers to save while the saved addresses and cards can't be read",
            AutofillStore.shared.isUnreadable && asking.autofillOffer == nil)
        AutofillStore.shared = store
        manager.close(asking)

        let items = Items()
        let codesFile = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-codes-\(UUID().uuidString).json")
        defer { for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: codesFile.path + suffix) } }
        let vault = AutofillStore(
            file: codesFile,
            vault: CardVault(
                put: { items.items[$0] = $1; return true }, read: { items.items[$0] }, delete: { items.items[$0] = nil }))
        let coded = SavedCard(nickname: "Personal", holder: "Grace Hopper", expiryMonth: 8, expiryYear: 2030, brand: .other, last4: "")
        vault.save(coded, number: "4242 4242 4242 4242", code: "7391")
        vault.saveNow(keepsBackup: false)
        let json = (try? String(contentsOf: codesFile, encoding: .utf8)) ?? ""
        let first = vault.cards.first { $0.id == coded.id }
        record(
            "autofill: a nickname and code flag sit in autofill.json, the number and code only in the keychain",
            first?.label == "Personal •••• 4242" && first?.hasSecurityCode == true && vault.securityCode(for: coded) == "7391"
                && json.contains("\"nickname\":\"Personal\"") && !json.contains("4242424242424242") && !json.contains("7391"))

        // what sync draws: the card's synced fields only, saved with its number
        let synced = SavedCard(id: coded.id, holder: "Grace B. Hopper", expiryMonth: 9, expiryYear: 2031, brand: .visa, last4: "4242")
        vault.save(synced, number: "4242424242424242")
        let merged = vault.cards.first { $0.id == coded.id }
        record(
            "autofill: a synced-in card keeps its local nickname and security code",
            merged?.holder == "Grace B. Hopper" && merged?.nickname == "Personal" && merged?.hasSecurityCode == true
                && vault.securityCode(for: coded) == "7391")

        if let merged {
            vault.save(merged, number: nil, code: "")
            record(
                "autofill: clearing a card's security code removes it from the keychain",
                vault.cards.first { $0.id == coded.id }?.hasSecurityCode == false && items.items[coded.id.uuidString + ".cvc"] == nil)
            vault.save(merged, number: nil, code: "123")
            vault.delete(merged)
            // the keychain's serial queue, drained
            _ = vault.number(for: merged)
            record(
                "autofill: deleting a card removes its number and security code from the keychain",
                items.items.isEmpty, "\(items.items.keys.sorted())")
        }
    }

    /// `sheetfit`: Settings' two editors open as tall as their rows right after the Settings window changes height, which
    /// is when AppKit offers a sheet 32 pt more, and their rows still scroll in a sheet with less room
    static func testSheetFit(manager: TabManager) async {
        let (store, restore) = scratchAutofill()
        OwnerUnlock.check = { _ in true }
        var settings: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        defer {
            settings?.attachedSheet.map { settings?.endSheet($0) }
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settings?.close()
            restore()
        }
        func scroll(in view: NSView?) -> NSScrollView? {
            (view as? NSScrollView) ?? view?.subviews.lazy.compactMap { scroll(in: $0) }.first
        }
        /// the form's height past its rows
        func gap(_ sheet: NSWindow?) -> CGFloat? {
            scroll(in: sheet?.contentView).flatMap { form in form.documentView.map { form.contentView.bounds.height - $0.frame.height } }
        }
        func check(_ name: String) async {
            ProfilesNavigator.show(.autofill, for: manager.currentProfile.id)
            await settle(.seconds(10)) { labelled("Edit", in: settings) != nil }
            guard let pane = settings else { return record("sheet fit: \(name) opens", false, "no Settings") }
            let frame = pane.frame
            var gaps: [CGFloat] = [], squeezed: CGFloat?, resizes = 0
            // no step is 0: SwiftUI may put the window back to its own height between openings
            for step in [40.0, 80, 60] {
                let height = pane.frame.height
                pane.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + step), display: true)
                if pane.frame.height != height { resizes += 1 }
                _ = await tapLabelled("Edit", in: pane)
                await settle(.seconds(5)) { gap(pane.attachedSheet) != nil }
                // the sheet takes its last size as it finishes sliding in
                try? await Task.sleep(for: .seconds(1))
                gap(pane.attachedSheet).map { gaps.append($0) }
                if gaps.count == 3, let sheet = pane.attachedSheet {
                    sheet.setContentSize(NSSize(width: sheet.frame.width, height: sheet.frame.height - 120))
                    try? await Task.sleep(for: .milliseconds(300))
                    squeezed = gap(sheet)
                }
                _ = await tapLabelled("Cancel", in: pane.attachedSheet)
                await settle(.seconds(5)) { pane.attachedSheet == nil }
            }
            record(
                "sheet fit: \(name) opens as tall as its rows after Settings changes height",
                resizes == 3 && gaps.count == 3 && gaps.allSatisfy { abs($0) <= 2 }, "resizes \(resizes), pt past the rows \(gaps)")
            record(
                "sheet fit: \(name) scrolls its rows in a sheet with less room", squeezed.map { $0 < -60 } == true,
                "pt past the rows \(squeezed.map { "\($0)" } ?? "none")")
        }
        var address = SavedAddress()
        (address.givenName, address.street, address.city, address.country) = ("Ada", "1 Example Street", "London", "GB")
        store.save(address)
        await check("an address")
        store.delete(address)
        let card = SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .visa, last4: "4242")
        _ = store.save(card, number: "4242424242424242", code: "123")
        await check("a card")
    }

    /// a vault in memory whose every access can be slowed, held or refused
    final class SlowVault: @unchecked Sendable {
        private struct State {
            var items: [String: Data] = [:]
            var delay = 0.0, isHeld = false, refuses = false, started = 0, onMain = 0
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        var delay: Double { get { state.withLock { $0.delay } } set { state.withLock { $0.delay = newValue } } }
        /// while true, an access that has begun waits, for 10 s at most; never save or read on the main thread meanwhile
        var isHeld: Bool { get { state.withLock { $0.isHeld } } set { state.withLock { ($0.isHeld, $0.started) = (newValue, 0) } } }
        var refuses: Bool { get { state.withLock { $0.refuses } } set { state.withLock { $0.refuses = newValue } } }
        /// accesses begun since `isHeld` was last set
        var started: Int { state.withLock { $0.started } }
        /// accesses that ran on the main thread
        var onMain: Int { get { state.withLock { $0.onMain } } set { state.withLock { $0.onMain = newValue } } }
        var items: [String: Data] { state.withLock { $0.items } }

        private func access<T: Sendable>(_ body: @Sendable (inout [String: Data], _ refuses: Bool) -> T) -> T {
            let isMain = Thread.isMainThread
            state.withLock {
                $0.started += 1
                if isMain { $0.onMain += 1 }
            }
            let limit = ContinuousClock.now + .seconds(10)
            while isHeld, ContinuousClock.now < limit { usleep(2000) }
            Thread.sleep(forTimeInterval: delay)
            return state.withLock { body(&$0.items, $0.refuses) }
        }

        var vault: CardVault {
            CardVault(
                put: { key, data in self.access { items, refuses in if !refuses { items[key] = data }; return !refuses } },
                read: { key in self.access { items, _ in items[key] } },
                delete: { key in self.access { items, _ in items[key] = nil } },
                putAll: { new in
                    self.access { items, refuses in
                        if !refuses { for (key, data) in new { items[key] = data } }
                        return !refuses
                    }
                })
        }
    }

    /// card saves and reads off the main thread: their order, and what changes while one is under way
    static func testCardSaves(manager: TabManager) async {
        let (_, restore) = scratchAutofill()
        let vault = SlowVault()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("card-saves-\(UUID().uuidString).json")
        let store = AutofillStore(file: file, vault: vault.vault)
        AutofillStore.shared = store
        let tab = manager.newTab(url: nil, select: false)
        defer {
            vault.isHeld = false
            manager.close(tab)
            restore()
            store.saveNow(keepsBackup: false)
            for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let card = SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "")
        func row(_ card: SavedCard) -> SavedCard? { store.cards.first { $0.id == card.id } }

        vault.isHeld = true
        var renamed = card
        renamed.holder = "Ada King"
        let first = Task { await store.saveInBackground(card, number: "4242 4242 4242 4242", code: "737") }
        let second = Task { await store.saveInBackground(renamed, number: "5555 5555 5555 4444", code: "111") }
        await settle { vault.started > 0 }
        let early = row(card) != nil
        vault.isHeld = false
        let (firstKept, secondKept) = (await first.value, await second.value)
        let last = await store.secrets(for: card, withCode: true)
        record(
            "card saves: two saves of one card land in order, and no row shows before the Keychain kept it",
            !early && firstKept && secondKept && store.cards.count == 1 && row(card)?.holder == "Ada King" && row(card)?.last4 == "4444"
                && last == ("5555555555554444", "111"), "early \(early) \(firstKept) \(secondKept) \(last)")

        vault.refuses = true
        let refused = await store.saveInBackground(card, number: "4242 4242 4242 4242", code: "")
        vault.refuses = false
        let after = await store.secrets(for: card, withCode: true)
        record(
            "card saves: a refused save says so and leaves the card, its number and its code as they were",
            !refused && row(card)?.holder == "Ada King" && row(card)?.last4 == "4444" && after == ("5555555555554444", "111"),
            "\(refused) \(after)")

        vault.isHeld = true
        let doomed = SavedCard(holder: "Doomed", expiryMonth: 5, expiryYear: 2030, brand: .other, last4: "")
        let saving = Task { await store.saveInBackground(doomed, number: "4111 1111 1111 1111", code: "222") }
        await settle { vault.started > 0 }
        store.delete(doomed)
        vault.isHeld = false
        let revived = await saving.value
        store.saveNow()
        record(
            "card saves: a card deleted while it was being saved stays deleted, its number and code with it",
            !revived && row(doomed) == nil && !vault.items.keys.contains { $0.hasPrefix(doomed.id.uuidString) }, "\(revived)")

        vault.isHeld = true
        let late = SavedCard(holder: "Late", expiryMonth: 6, expiryYear: 2031, brand: .other, last4: "")
        let quitting = Task { await store.saveInBackground(late, number: "4111 1111 1111 1111") }
        await settle { vault.started > 0 }
        vault.delay = 0.1
        vault.isHeld = false
        store.saveNow()
        vault.delay = 0
        let onDisk = AutofillStore(file: file, vault: vault.vault).cards.first { $0.id == late.id }?.last4
        _ = await quitting.value
        record("card saves: a save under way at quit is on disk before the quit goes on", onDisk == "1111", onDisk ?? "none")

        func offer(_ number: String) -> AutofillOffer {
            var offer = AutofillOffer(shown: true)
            offer.card = SavedCard(holder: "Grace Hopper", expiryMonth: 7, expiryYear: 2030, brand: CardBrand(number: number), last4: String(number.suffix(4)))
            offer.number = number
            return offer
        }
        /// answers Save on a new prompt and runs `meanwhile` while the Keychain is still busy
        func accept(refusing: Bool, _ meanwhile: () -> Void) async -> (asked: AutofillOffer, refusal: Autofill.Refusal?) {
            let asked = offer("5555555555554444")
            tab.autofillOffer = asked
            vault.isHeld = true
            vault.refuses = refusing
            let answer = Task { await Autofill.shared.accept(in: tab) }
            await settle { vault.started > 0 }
            meanwhile()
            vault.isHeld = false
            let refusal = await answer.value
            vault.refuses = false
            return (asked, refusal)
        }
        var wasSaving = false, wasEarly = false
        let kept = await accept(refusing: false) {
            wasSaving = tab.autofillOffer?.isSaving == true
            wasEarly = tab.autofillOffer?.card.flatMap(row) != nil
        }
        record(
            "card saves: the prompt stays open until the Keychain has kept the card, then goes",
            wasSaving && !wasEarly && kept.refusal == nil && tab.autofillOffer == nil && kept.asked.card.flatMap(row) != nil,
            "saving \(wasSaving) early \(wasEarly)")
        let failed = await accept(refusing: true) {}
        record(
            "card saves: a refused card leaves the prompt up, saying so, with the number to try again",
            failed.refusal == .card && tab.autofillOffer?.id == failed.asked.id && tab.autofillOffer?.refused == .card
                && tab.autofillOffer?.isSaving == false && tab.autofillOffer?.number == "5555555555554444"
                && failed.asked.card.flatMap(row) == nil)
        let closed = await accept(refusing: true) { tab.autofillOffer = nil }
        record(
            "card saves: a card refused after its prompt was gone brings the prompt back to say so",
            closed.refusal == .card && tab.autofillOffer?.id == closed.asked.id && tab.autofillOffer?.refused == .card
                && tab.autofillOffer?.shown == false && closed.asked.card.flatMap(row) == nil)
        let quiet = await accept(refusing: false) { tab.autofillOffer = nil }
        record(
            "card saves: a card kept after its prompt was gone is saved and asks nothing more",
            quiet.refusal == nil && tab.autofillOffer == nil && quiet.asked.card.flatMap(row) != nil)
        let newer = offer("4242424242424242")
        _ = await accept(refusing: false) { tab.autofillOffer = newer }
        record(
            "card saves: a newer prompt outlasts the save of the one before it",
            tab.autofillOffer?.id == newer.id && tab.autofillOffer?.isSaving == false)
        tab.autofillOffer = nil

        /// the longest the main thread went without running a 1 ms tick while `work` ran
        func stall(_ work: () async -> Void) async -> Int {
            var longest = Duration.zero, last = ContinuousClock.now
            let ticks = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1))
                    longest = max(longest, last.duration(to: .now))
                    last = .now
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
            longest = .zero
            await work()
            try? await Task.sleep(for: .milliseconds(5))
            ticks.cancel()
            return Int(longest / .milliseconds(1))
        }
        vault.delay = 0.05
        let saveBefore = await stall { _ = store.save(card, number: "4242424242424242", code: "737") }
        let readBefore = await stall { _ = (store.number(for: card), store.securityCode(for: card)) }
        vault.onMain = 0
        let saveAfter = await stall { _ = await store.saveInBackground(card, number: "4242424242424242", code: "737") }
        let readAfter = await stall { _ = await store.secrets(for: card, withCode: true) }
        vault.delay = 0
        record(
            "card saves: neither a save nor a read touches the Keychain on the main thread", vault.onMain == 0,
            "at 50 ms an access, longest main-thread stall: save \(saveBefore) → \(saveAfter) ms, number and code \(readBefore) → \(readAfter) ms")
    }
}
#endif
