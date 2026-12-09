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
    /// a locked space's visits, through every reader that lists history
    static func testLockedSpaceHistory(manager: TabManager) async {
        let vault = Space(name: "SelfTest Locked History", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        let secret = manager.newTab(url: nil, select: false, in: vault)
        let open = manager.newTab(url: nil, select: false)
        let only = URL(string: "https://vaultonly.selftest.example/ledger")!
        let both = URL(string: "https://vaultboth.selftest.example/shared")!
        let old = URL(string: "https://vaultold.selftest.example/before")!
        for _ in 0..<3 {
            secret.onDidNavigate?(only, "Vault Ledger")
            secret.onDidNavigate?(both, "Vault Shared")
            open.onDidNavigate?(both, "Vault Shared")
            manager.history.record(url: old, title: "Vault Old")
        }
        let engine = CommandBarEngine(manager: manager)
        let search = SearchHistoryIntent()
        search.text = "vault"

        /// which readers list `url`: History scope, typed query, autofill, page text, library and launcher, intent
        func readers(_ url: URL) async -> [Bool] {
            let host = String((url.host() ?? "").prefix(9))
            let text = PageTextHit(url: url, title: "Indexed", visited: Date(), snippet: "quarterly totals")
            let found = (try? await search.perform()).flatMap {
                ($0 as Any as? IntentResultContainer<[HistoryEntryEntity], Never, Never, Never>)?.value
            }
            return [
                engine.items(input: "", scope: .history, textHits: [], suggestions: []).contains { $0.url == url },
                engine.items(input: "vault", scope: nil, textHits: [], suggestions: []).contains { $0.url == url },
                engine.autofill(for: host) != nil,
                engine.items(input: "quarterly", scope: nil, textHits: [text], suggestions: []).contains { $0.url == url },
                manager.history.entries(hiding: SpaceLock.shared.lockedIDs).contains { $0.url == url },
                found?.contains { $0.url == url } == true,
            ]
        }

        let before = await readers(only)
        vault.requiresUnlock = true
        let locked = await readers(only)
        record(
            "locked space: its visits leave the History scope, typed matches, autofill, page text, the library and Search History",
            !before.contains(false) && !locked.contains(true), "open \(before), locked \(locked)")
        let shared = await readers(both)
        let untagged = await readers(old)
        record(
            "locked space: a page also visited in an open space stays listed, and so does one recorded with no space",
            !shared.contains(false) && !untagged.contains(false), "both \(shared), no space \(untagged)")
        await recordLockedHistoryAPI(manager: manager, vault: vault, only: only, both: both)
        SpaceLock.shared.requireUnlock(for: vault)
        let back = await readers(only)
        record("locked space: unlocked, its visits are back", !back.contains(false), "\(back)")

        let entry = manager.history.entries.first { $0.url == only }
        let saved = entry.flatMap { try? JSONEncoder().encode($0) }
        let reread = saved.flatMap { try? JSONDecoder().decode(HistoryEntry.self, from: $0) }
        let earlier = try? JSONDecoder().decode(HistoryEntry.self, from: Data(#"{"url":"https://vaultold.selftest.example/"}"#.utf8))
        record(
            "locked space: an entry keeps its spaces through a save, and one saved before them reads as having none",
            reread?.spaces == [vault.id] && earlier?.spaces.isEmpty == true)

        manager.history.forget { $0.url.host()?.hasPrefix("vault") == true }
        manager.close(secret)
        manager.close(open)
        manager.spaces.removeAll { $0 === vault }
    }

    /// chrome.history, topSites and browsingData while the space that visited `only` is locked
    private static func recordLockedHistoryAPI(manager: TabManager, vault: Space, only: URL, both: URL) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lockedhistory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Locked History Probe", "version": "1.0",
            "permissions": ["history", "topSites", "browsingData"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        guard let ext = try? await ExtensionManager.shared.installFromDisk(root) else {
            record("locked space: the history probe installs", false)
            return
        }
        defer { ExtensionManager.shared.remove(ext) }
        let wasOn = ExtensionManager.shared.isMasterEnabled
        ExtensionManager.shared.isMasterEnabled = true
        defer { ExtensionManager.shared.isMasterEnabled = wasOn }
        ExtensionManager.shared.setEnabled(ext, true)
        let context = ext.context(in: manager.currentProfile.id)
        await settle { context.isLoaded }
        let ask = { (type: String, message: [String: Any]) in
            await ExtensionAPIBridge.shared.handleBrowserData(type, message, for: context) ?? [:]
        }
        /// whether history.search by url, by text, and topSites each list `url`
        let lists = { (url: URL) async -> [Bool] in
            let exact = await ask("history.search", ["url": url.absoluteString])["items"] as? [[String: Any]] ?? []
            let text = await ask("history.search", ["text": "vault", "startTime": 0.0])["items"] as? [[String: Any]] ?? []
            let top = await ask("topSites.get", [:])["sites"] as? [[String: Any]] ?? []
            return [exact, text, top].map { $0.contains { $0["url"] as? String == url.absoluteString } }
        }
        let kept = { manager.history.entries.contains { $0.url == only } }

        let hidden = await lists(only), shared = await lists(both)
        record(
            "locked space: an extension's history.search, getVisits and topSites leave its visits out, and keep a page an open space shares",
            !hidden.contains(true) && !shared.contains(false), "locked-only \(hidden), shared \(shared)")

        let named = await ask("history.delete", ["url": only.absoluteString])["urls"] as? [String] ?? ["?"]
        let afterURL = kept()
        let ranged = await ask("history.delete", ["start": 0.0, "end": Date().addingTimeInterval(60).timeIntervalSince1970 * 1000])
        let confirmed = (ranged["urls"] as? [String] ?? []).contains(only.absoluteString)
        let afterRange = kept()
        manager.history.record(url: both, title: "Vault Shared")
        _ = await ask("history.delete", ["all": true])
        let afterAll = kept()
        manager.history.record(url: both, title: "Vault Shared")
        _ = await ask("browsingData.remove", ["types": ["history"], "since": 0.0])
        let afterData = kept(), sharedGone = !manager.history.entries.contains { $0.url == both }
        record(
            "locked space: an extension's deleteUrl, deleteRange, deleteAll and browsingData leave its visits alone and name none",
            named.isEmpty && !confirmed && afterURL && afterRange && afterAll && afterData && sharedGone,
            "named \(named), range named \(confirmed), kept \([afterURL, afterRange, afterAll, afterData]), shown gone \(sharedGone)")

        /// what the extension's history.search names for `url`: visit count and title
        let seen = { (url: URL) async -> [String] in
            let items = await ask("history.search", ["url": url.absoluteString])["items"] as? [[String: Any]] ?? []
            return items.map { "\($0["visitCount"] ?? "?") \($0["title"] ?? "?")" }
        }
        let fresh = URL(string: "https://neverseen.selftest.example/vault")!
        let count = { manager.history.entries.first { $0.url == only }?.visitCount ?? -1 }
        let before = count()
        _ = await ask("history.add", ["url": only.absoluteString, "title": "Added"])
        _ = await ask("history.add", ["url": fresh.absoluteString, "title": "Added"])
        let addedHidden = await seen(only), addedFresh = await seen(fresh), after = count()
        record(
            "locked space: an extension's history.add on its page looks as on a page never visited, and its visits stay as they were",
            addedHidden == ["1 Added"] && addedFresh == addedHidden && after == before,
            "locked \(addedHidden), never visited \(addedFresh), visits \(before) → \(after)")
        let dropped = await ask("history.delete", ["url": only.absoluteString])["urls"] as? [String] ?? []
        let left = await seen(only)
        record(
            "locked space: an extension deleting the page it added names it, and the locked space's visits stay",
            dropped == [only.absoluteString] && kept() && count() == before && left.isEmpty,
            "named \(dropped), kept \(kept()), visits \(count()), listed \(left)")
        manager.history.forget { $0.url == fresh }

        SpaceLock.shared.requireUnlock(for: vault)
        let open = await lists(only)
        record("locked space: unlocked, an extension's history.search and topSites list its visits", !open.contains(false), "\(open)")
    }

    // MARK: - Live sources

    static func describe(_ outcome: LiveOutcome) -> String {
        switch outcome {
        case .rows(let rows, let total): "\(rows.count) rows, total \(total.map(String.init) ?? "none")"
        case .needsSignIn: "needs sign-in"
        case .unavailable(let failure): "unavailable \(failure)"
        }
    }

    static func liveRows(_ outcome: LiveOutcome) -> [LiveRow]? {
        if case .rows(let rows, _) = outcome { rows } else { nil }
    }

    static func liveFailure(_ outcome: LiveOutcome) -> LiveFailure? {
        if case .unavailable(let failure) = outcome { failure } else { nil }
    }

    static func needsSignIn(_ outcome: LiveOutcome) -> Bool {
        if case .needsSignIn = outcome { true } else { false }
    }
}
#endif
