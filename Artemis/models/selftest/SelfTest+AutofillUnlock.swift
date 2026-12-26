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
    /// the unlock policies through the real gate, with the owner check stubbed
    static func testAutofillUnlock(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let kinds = OwnerUnlock.Kind.allCases
        let legacy = "autofillCardsNeedAuth"
        let saved = (kinds.map(\.key) + [legacy]).map { ($0, defaults.object(forKey: $0)) }
        let (check, unlockedAt) = (OwnerUnlock.check, OwnerUnlock.unlockedAt)
        let tab = manager.newTab(url: nil, select: false)
        defer {
            manager.close(tab)
            for (key, value) in saved { defaults.set(value, forKey: key) }
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
        }
        var asked = 0
        var answer = true
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }
        func use(_ kind: OwnerUnlock.Kind, _ policy: UnlockPolicy) { defaults.set(policy.rawValue, forKey: kind.key) }
        /// checks `kind` asks for, from a forgotten unlock: twice in a row, then after `ago` seconds
        func asks(_ kind: OwnerUnlock.Kind, after ago: TimeInterval) async -> [Int] {
            OwnerUnlock.unlockedAt = nil
            asked = 0
            var counts: [Int] = []
            for _ in 0..<2 {
                _ = await OwnerUnlock.authenticate(kind, "selftest")
                counts.append(asked)
            }
            OwnerUnlock.unlockedAt = OwnerUnlock.unlockedAt?.addingTimeInterval(-ago)
            _ = await OwnerUnlock.authenticate(kind, "selftest")
            return counts + [asked]
        }

        for key in kinds.map(\.key) + [legacy] { defaults.removeObject(forKey: key) }
        record(
            "unlock: defaults are passwords after 5 minutes, cards every time, addresses never",
            kinds.map(\.policy) == [.fiveMinutes, .everyTime, .never], "\(kinds.map(\.policy))")
        defaults.set(false, forKey: legacy)
        record("unlock: a card toggle turned off before the policy existed reads as never", OwnerUnlock.Kind.cards.policy == .never)
        defaults.removeObject(forKey: legacy)

        for kind in kinds {
            var wrong: [String] = []
            for policy in UnlockPolicy.allCases {
                use(kind, policy)
                let window = policy.window
                // [after the first, after the second at once, after aging past the window]
                let expected: [Int] =
                    switch window {
                    case nil: [0, 0, 0]
                    case 0: [1, 2, 3]
                    case .infinity: [1, 1, 1]
                    default: [1, 1, 2]
                    }
                let got = await asks(kind, after: window.map { $0.isFinite ? $0 + 1 : 86_400 * 30 } ?? 0)
                if got != expected { wrong.append("\(policy.rawValue) \(got)") }
                if let window, window.isFinite, window > 0 {
                    OwnerUnlock.unlockedAt = Date().addingTimeInterval(-(window - 5))
                    if !OwnerUnlock.isUnlocked(kind) { wrong.append("\(policy.rawValue) lapsed early") }
                }
            }
            record(
                "unlock: every \(kind.rawValue) option asks when it should, and windows lapse once they've passed",
                wrong.isEmpty, wrong.joined(separator: ", "))
        }

        answer = false
        use(.cards, .fiveMinutes)
        OwnerUnlock.unlockedAt = nil
        let refused = await OwnerUnlock.authenticate(.cards, "selftest")
        record("unlock: a refused check unlocks nothing", !refused && OwnerUnlock.unlockedAt == nil)
        answer = true

        use(.passwords, .untilQuit)
        var gone: [String] = []
        // each followed by its wake, so WebKit doesn't stay prepared for a sleep that never came
        let wakes = [
            NSWorkspace.willSleepNotification: NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification: NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification: NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for (center, name) in OwnerUnlock.forgetOn {
            guard let wake = wakes[name] else { continue }
            _ = await OwnerUnlock.authenticate(.passwords, "selftest")
            center.post(name: name, object: NSWorkspace.shared)
            if OwnerUnlock.isUnlocked(.passwords) { gone.append(name.rawValue) }
            center.post(name: wake, object: NSWorkspace.shared)
        }
        record("unlock: sleep, display sleep and switching user end even an until-quit unlock", gone.isEmpty, gone.joined(separator: ", "))
        // posting the lock signal would reach every app on the Mac, so only its registration is checked
        record(
            "unlock: screen lock ends unlocks",
            OwnerUnlock.forgetOn.contains { $0.0 is DistributedNotificationCenter && $0.1.rawValue == "com.apple.screenIsLocked" })

        use(.passwords, .fiveMinutes)
        use(.cards, .everyTime)
        use(.addresses, .never)
        OwnerUnlock.unlockedAt = nil
        asked = 0
        _ = await OwnerUnlock.authenticate(.passwords, "selftest")
        _ = await OwnerUnlock.authenticate(.cards, "selftest")
        _ = await OwnerUnlock.authenticate(.addresses, "selftest")
        record("unlock: a passwords unlock never covers cards that ask every time", asked == 2, "\(asked)")
        use(.cards, .minute)
        OwnerUnlock.unlockedAt = Date().addingTimeInterval(-120)
        asked = 0
        let passwords = OwnerUnlock.isUnlocked(.passwords)
        _ = await OwnerUnlock.authenticate(.cards, "selftest")
        record("unlock: an unlock older than a stricter kind's window asks again there", passwords && asked == 1, "\(asked)")

        use(.passwords, .everyTime)
        let origin = "https://unlock.selftest.example"
        let login = PasswordStore.shared.save(origin: origin, username: "selftest-unlock", password: "x", in: tab.loginProfile)
        defer { PasswordStore.shared.delete(login) }
        let target = LoginTarget(frame: nil, origin: origin, focused: true)
        await loadAutofill(tab, "<html></html>", at: origin + "/")
        answer = false
        asked = 0
        let filled = await PasswordAutofill.shared.fill(login, into: target, in: tab)
        record("unlock: a password fill asks first and stops when refused", !filled && asked == 1, "\(asked)")
        answer = true
        use(.passwords, .never)
        asked = 0
        _ = await PasswordAutofill.shared.fill(login, into: target, in: tab)
        record("unlock: passwords set to never fill without asking", asked == 0, "\(asked)")

        var exports: [String] = []
        for policy in [UnlockPolicy.fiveMinutes, .untilQuit, .never] {
            use(.passwords, policy)
            OwnerUnlock.unlockedAt = Date()
            asked = 0
            let csv = await PasswordStore.shared.exportCSV([login])
            if asked != 1 || csv?.text.contains("selftest-unlock") != true { exports.append("\(policy.rawValue) asked \(asked)") }
        }
        answer = false
        if await PasswordStore.shared.exportCSV([login]) != nil { exports.append("refused still exported") }
        answer = true
        record("unlock: a password export asks every time, inside an open window and under Never alike", exports.isEmpty, exports.joined(separator: ", "))
    }
}
#endif
