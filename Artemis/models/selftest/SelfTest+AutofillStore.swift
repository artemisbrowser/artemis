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
}
#endif
