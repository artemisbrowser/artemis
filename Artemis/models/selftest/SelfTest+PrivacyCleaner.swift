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
    static func testPrivacyCleaner(manager: TabManager) async {
        await PrivacyCleaner.clear([.cache], range: .hour, in: manager.currentProfile, manager: manager)
        record("privacy: cache clear completes", true)
        let count = await PrivacyCleaner.siteRecordCount(in: manager.currentProfile)
        record("privacy: can count stored sites", count >= 0, "\(count) sites")

        // a profile's clear reaches its own history and no other's
        let other = manager.createProfile(name: "SelfTest Clear", icon: "trash")
        let mine = URL(string: "https://clear-mine.selftest.example/")!
        let theirs = URL(string: "https://clear-theirs.selftest.example/")!
        manager.currentProfile.history.record(url: mine, title: "Mine")
        other.history.record(url: theirs, title: "Theirs")
        func closed(_ url: URL, in space: UUID, at date: Date) -> ClosedTab {
            ClosedTab(
                id: UUID(), url: url, title: "Closed", spaceID: space, folderID: nil, folderName: nil, index: 0,
                isPinned: false, pinnedURL: nil, customName: nil, interactionState: nil, closedAt: date,
                act: ClosedAct(name: "Close Tab"))
        }
        let closedMine = closed(mine, in: manager.currentSpace.id, at: .now)
        let closedGone = closed(theirs, in: UUID(), at: .now)
        let closedOld = closed(theirs, in: UUID(), at: .now - 7200)
        manager.closedTabs.insert(contentsOf: [closedMine, closedGone, closedOld], at: 0)
        other.inputHistory.recordSearch("selftest symptoms")
        await PrivacyCleaner.clear([.history], range: .hour, in: other, manager: manager)
        record(
            "privacy: clearing the last hour takes the recent searches the empty command bar lists",
            other.inputHistory.searches.isEmpty, other.inputHistory.searches.joined(separator: ", "))
        record(
            "privacy: clearing one profile leaves the others' history",
            HistoryStore.search("clear-theirs", in: [other.history]).isEmpty
                && !HistoryStore.search("clear-mine", in: [manager.currentProfile.history]).isEmpty)
        let stillClosed = Set(manager.closedTabs.map(\.id))
        record(
            "privacy: a history clear takes recently closed tabs in its range, and no other profile's",
            !stillClosed.contains(closedGone.id) && stillClosed.contains(closedMine.id)
                && stillClosed.contains(closedOld.id))
        manager.closedTabs.removeAll { $0.id == closedMine.id || $0.id == closedOld.id }
        manager.currentProfile.history.forget { $0.url == mine }

        // a full clear empties the back list each of the profile's tabs holds in memory too, or the
        // next save writes it back (two file loads: an HTML-string load or a pushState leaves no back item)
        let pages = ["first", "later"].map { AppStorageLocation.file("selftest-cleared-\($0).html") }
        for page in pages { try? "<html><body>page</body></html>".write(to: page, atomically: true, encoding: .utf8) }
        defer { for page in pages { try? FileManager.default.removeItem(at: page) } }
        let browsed = BrowserTab()
        for page in pages {
            browsed.load(page)
            await settle(.seconds(6)) { browsed.webView.url?.lastPathComponent == page.lastPathComponent && !browsed.webView.isLoading }
        }
        let hadHistory = browsed.canGoBack
        let lazy = BrowserTab(restoring: URL(string: "https://lazy.selftest.example/")!, pinned: false)
        lazy.adopt(interactionState: Data([1, 2, 3]))
        let home = manager.currentSpace
        let scratch = manager.createSpace(
            name: "SelfTest Clear", icon: "trash", appearance: SpacePreset.all[1].appearance, profileID: other.id)
        manager.selectSpace(home)
        scratch.tabs += [browsed, lazy]
        scratch.normalizeTree()

        let (autofill, restore) = scratchAutofill()
        autofill.save(SavedAddress(givenName: "Mine", street: "1 Mine Street", profileID: PasswordStore.stored(manager.currentProfile.id)))
        autofill.save(SavedAddress(givenName: "Theirs", street: "2 Their Street", profileID: other.id))
        let card = SavedCard(holder: "Theirs", expiryMonth: 1, expiryYear: 2030, brand: .other, last4: "", profileID: other.id)
        autofill.save(card, number: "4242424242424242")
        await PrivacyCleaner.clear([.history, .cache], range: .all, in: other, manager: manager)
        let kept = autofill.cards(in: other.id).count == 1 && autofill.addresses(in: other.id).count == 1
        await settle { !browsed.canGoBack }
        record(
            "privacy: a full history clear empties a live tab's back list and keeps its page",
            hadHistory && !browsed.canGoBack && browsed.webView.url?.lastPathComponent == pages[1].lastPathComponent,
            "had=\(hadHistory) back=\(browsed.canGoBack) \(browsed.webView.url?.lastPathComponent ?? "nil")")
        record(
            "privacy: and a lazy tab's held session, so it wakes with no history",
            lazy.persistableInteractionState == nil)
        await PrivacyCleaner.clear([.autofill], range: .all, in: other, manager: manager)
        record(
            "privacy: autofill goes only when chosen, taking that profile's addresses, cards and card numbers",
            kept && autofill.cards(in: other.id).isEmpty && autofill.addresses(in: other.id).isEmpty
                && autofill.number(for: card) == nil && autofill.addresses(in: manager.currentProfile.id).count == 1)
        manager.deleteSpace(scratch)
        manager.deleteProfile(other)
        restore()
    }
}
#endif
