// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
    import AppKit
    import Foundation
    import Security

    extension SelfTest {
        /// what the test run's Keychain refuses to add, and how many writes it was asked for
        final class KeychainRefuser: @unchecked Sendable {
            private let lock = NSLock()
            private var refuses: (String) -> Bool = { _ in false }
            private var counted = (adds: 0, deletes: 0)

            init() {
                Keychain.onWrite = { [self] _, account, adds in
                    lock.withLock {
                        if adds { counted.adds += 1 } else { counted.deletes += 1 }
                        return adds && refuses(account) ? errSecAuthFailed : errSecSuccess
                    }
                }
            }

            /// refuses adding the accounts `which` picks, until the next call
            func refuse(_ which: @escaping (String) -> Bool = { _ in false }) { lock.withLock { refuses = which } }

            func writes(during work: () async -> Void) async -> (adds: Int, deletes: Int) {
                lock.withLock { counted = (0, 0) }
                await work()
                return lock.withLock { counted }
            }
        }

        /// every queued Keychain write is over, and the lists know how it went
        static func keychainSettled() async {
            PasswordStore.saveNow()
            try? await Task.sleep(for: .milliseconds(100))
        }

        static func testKeychainRefusals() async {
            let store = PasswordStore.shared, home = Profile.defaultID
            let refuser = KeychainRefuser()
            defer { Keychain.onWrite = nil }
            let origin = "https://refused.selftest.example"
            let link = "otpauth://totp/Lab:ada?secret=JBSWY3DPEHPK3PXP", otherLink = "otpauth://totp/Lab:ada?secret=GEZDGNBVGY3TQOJQ"

            // a refused replacement
            let login = store.save(origin: origin, username: "ada", password: "old", in: home)
            store.setOneTimeCode(OneTimeCode(link), for: login)
            await keychainSettled()
            let codeBefore = store.oneTimeCode(for: login)?.setup
            refuser.refuse { $0.hasPrefix(login.id.uuidString) }
            store.edit(login, username: "ada", password: "new")
            await keychainSettled()
            let kept = store.password(for: login)
            store.setOneTimeCode(OneTimeCode(otherLink), for: login)
            await keychainSettled()
            let keptCode = Keychain.secret(Keychain.passwords, Keychain.code(login.id)).map { String(decoding: $0, as: UTF8.self) }
            refuser.refuse()
            record(
                "keychain: a refused change leaves the password and the code setup it would have replaced",
                kept == "old" && codeBefore != nil && keptCode == codeBefore,
                "password \(kept ?? "gone"), code \(keptCode == nil ? "gone" : keptCode == codeBefore ? "kept" : "changed")")

            // the last add refused: the staged value is the one kept
            refuser.refuse { $0 == login.id.uuidString }
            store.edit(login, username: "ada", password: "newer")
            await keychainSettled()
            let staged = store.password(for: login)
            let names = Keychain.accounts(Keychain.passwords)
            refuser.refuse()
            store.edit(login, username: "ada", password: "newest")
            await keychainSettled()
            let replaced = store.password(for: login)
            store.delete(login)
            await keychainSettled()
            let leftovers = ["", ".next", ".code", ".code.next"].filter { Keychain.secret(Keychain.passwords, login.id.uuidString + $0) != nil }
            record(
                "keychain: a value whose last step is refused is read from its staged copy, the next change takes its place, and a delete removes both",
                staged == "newer" && names.count { $0 == login.id.uuidString } == 1 && !names.contains { $0.hasSuffix(".next") }
                    && replaced == "newest" && leftovers.isEmpty,
                "read \(staged ?? "gone"), then \(replaced ?? "gone"), left \(leftovers)")

            let cardService = "\(Keychain.owner) SelfTest Cards"
            let cardFile = FileManager.default.temporaryDirectory.appending(path: "artemis-refused-cards-\(UUID().uuidString).json")
            let cards = AutofillStore(file: cardFile, vault: .keychain(cardService))
            let card = SavedCard(holder: "Refused", expiryMonth: 1, expiryYear: 2031, brand: .other, last4: "")
            let savedCard = cards.save(card, number: "4111 1111 1111 1111", code: "123")
            var intact: [Bool] = []
            for part in [card.id.uuidString, card.id.uuidString + ".cvc"] {
                refuser.refuse { $0 == part || $0 == part + ".next" }
                let refused = !cards.save(card, number: "5555 5555 5555 4444", code: "999")
                refuser.refuse()
                let now = cards.cards.first { $0.id == card.id }
                intact.append(
                    refused && now?.last4 == "1111" && now.flatMap(cards.number(for:)) == "4111111111111111"
                        && now.flatMap(cards.securityCode(for:)) == "123")
            }
            cards.delete(card)
            cards.saveNow(keepsBackup: false)
            for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: cardFile.path + suffix) }
            record(
                "keychain: a card whose number or code is refused keeps both as they were",
                savedCard && intact == [true, true] && Keychain.accounts(cardService).isEmpty, "\(intact)")
        }
    }
#endif
