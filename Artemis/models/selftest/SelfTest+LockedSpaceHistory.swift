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
                engine.items(input: host, scope: nil, textHits: [], suggestions: []).contains { $0.url == url },
                engine.autofill(for: host) != nil,
                engine.items(input: "quarterly", scope: nil, textHits: [text], suggestions: []).contains { $0.url == url },
                LibrarySidebar.history(in: manager.history, matching: "", recalled: nil, hiding: SpaceLock.shared.lockedIDs)
                    .contains { $0.url == url },
                LibrarySidebar.history(in: manager.history, matching: host, recalled: nil, hiding: SpaceLock.shared.lockedIDs)
                    .contains { $0.url == url },
                HistoryStore.search(host, in: [manager.history], hiding: SpaceLock.shared.lockedIDs).contains { $0.url == url },
                found?.contains { $0.url == url } == true,
            ]
        }

        let before = await readers(only)
        vault.requiresUnlock = true
        let locked = await readers(only)
        record(
            "locked space: its visits leave the History scope, typed matches, autofill, page text, the library, Quick Launch and Search History",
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
        await recordLockedActivation(manager: manager, vault: vault)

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

    /// tabs.onActivated while `vault` is locked, then once it opens and its window settles; leaves it unlocked
    private static func recordLockedActivation(manager: TabManager, vault: Space) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lockedactivation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // persistent: WebKit unloads an idle worker 30 s after its last event, dropping an event a
        // starved background process has yet to run
        let manifest: [String: Any] = [
            "manifest_version": 2, "name": "Artemis Locked Activation Probe", "version": "1.0",
            "permissions": ["tabs", "nativeMessaging"], "background": ["scripts": ["background.js"], "persistent": true],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? """
            const api = globalThis.browser ?? globalThis.chrome;
            const report = (fields) => api.runtime.sendNativeMessage("app.artemis.compat",
              Object.assign({ artemisCompat: "probe.report" }, fields));
            api.tabs.onActivated.addListener(async (info) => {
              report({ named: String(info.tabId) });
              const tab = await api.tabs.get(info.tabId).catch(() => null);
              report({ activated: (tab && tab.url) || "", previous: String(info.previousTabId) });
            });
            api.tabs.onCreated.addListener(() => report({ created: "1" }));
            report({ activated: "ready", previous: "" });
            """.write(to: root.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        guard let ext = try? await ExtensionManager.shared.installFromDisk(root) else {
            return record("locked space: the activation probe installs", false)
        }
        defer { ExtensionManager.shared.remove(ext) }
        let wasOn = ExtensionManager.shared.isMasterEnabled
        ExtensionManager.shared.isMasterEnabled = true
        defer { ExtensionManager.shared.isMasterEnabled = wasOn }
        ExtensionManager.shared.setEnabled(ext, true)
        /// (url, previousTabId) of each tabs.onActivated since report `from`
        let heard = { (from: Int) in
            ExtensionProxyBridge.shared.probeReports.dropFirst(from).compactMap { report in
                (report["activated"] as? String).map { ($0, report["previous"] as? String ?? "") }
            }.filter { $0.0 != "ready" }
        }
        // the probe's background can run an event over a minute after WebKit sent it, so each wait ends on the
        // report itself; the bound only stops a missing one hanging the suite
        func waited(for arrived: () -> Bool) async -> Int {
            let start = ContinuousClock.now
            await settle(.seconds(180)) { arrived() }
            return Int((ContinuousClock.now - start) / .milliseconds(1))
        }
        _ = await waited { ExtensionProxyBridge.shared.probeReports.contains { $0["activated"] as? String == "ready" } }

        let home = manager.currentSpace
        let hidden = URL(string: "https://vaultactive.selftest.example/")!
        let plain = URL(string: "https://vaultplain.selftest.example/")!
        let shown = manager.newTab(url: hidden, select: false, in: vault)
        let other = manager.newTab(url: plain, select: false)
        var mark = ExtensionProxyBridge.shared.probeReports.count
        manager.focus(shown)
        let openMs = await waited { heard(mark).contains { $0.0 == hidden.absoluteString } }
        let opened = heard(mark).contains { $0.0 == hidden.absoluteString }

        SpaceLock.shared.relock()
        mark = ExtensionProxyBridge.shared.probeReports.count
        manager.focus(other)
        let leftMs = await waited { heard(mark).contains { $0.0 == plain.absoluteString } }
        let left = heard(mark)
        mark = ExtensionProxyBridge.shared.probeReports.count
        manager.selectSpace(vault)
        try? await Task.sleep(for: .seconds(3))
        // the probe hears onCreated for a tab outside the vault only after every onActivated sent before it
        let sentinel = manager.newTab(url: URL(string: "https://vaultsentinel.selftest.example/")!, select: false, in: home)
        let fenceMs = await waited { ExtensionProxyBridge.shared.probeReports.dropFirst(mark).contains { $0["created"] != nil } }
        let fenced = ExtensionProxyBridge.shared.probeReports.dropFirst(mark).contains { $0["created"] != nil }
        let whileLocked = ExtensionProxyBridge.shared.probeReports.dropFirst(mark).compactMap { $0["named"] as? String }

        SpaceLock.shared.requireUnlock(for: vault)
        manager.prepareCurrentSpace()
        let unlockMs = await waited { heard(mark).contains { $0.0 == hidden.absoluteString } }
        let unlocked = heard(mark)
        manager.selectSpace(home)
        manager.close(shown)
        manager.close(other)
        manager.close(sentinel)
        record(
            "locked space: selecting it tells no extension its page became active; opening it does, and leaving it names no previous tab",
            opened && fenced && whileLocked.isEmpty && unlocked.contains { $0.0 == hidden.absoluteString }
                && left.contains { $0.0 == plain.absoluteString && ["undefined", "-1"].contains($0.1) },
            "open \(opened), left \(left), while locked \(fenced ? "" : "unfenced ")\(whileLocked), unlocked \(unlocked); "
                + "heard in \(openMs), \(leftMs), \(fenceMs), \(unlockMs) ms")
    }

    /// chrome.sessions, tabs and search while `vault` is locked, then once it opens; leaves it unlocked
    private static func recordLockedTabsAPI(manager: TabManager, vault: Space, context: WKWebExtensionContext) async {
        let bridge = ExtensionAPIBridge.shared
        let home = manager.currentSpace
        let gone = manager.newTab(url: URL(string: "https://vaultclosed.selftest.example/")!, select: false, in: vault)
        manager.close(gone)
        let kept = manager.closedTabs.contains { $0.id == gone.id }
        let recent = { () async -> Bool in
            let sessions = await bridge.handleBrowserData("sessions.recent", [:], for: context)?["sessions"] as? [[String: Any]]
            return (sessions ?? []).contains { ($0["tab"] as? [String: Any])?["sessionId"] as? String == gone.id.uuidString }
        }
        guard let secret = vault.tabs.first, let window = ExtensionManager.shared.browserWindow else {
            return record("locked space: the vault has a tab and the extension a window", false)
        }
        manager.focus(secret)
        let listed = { (window.tabs?(for: context) ?? []).contains { ($0 as? BrowserTab)?.id == secret.id } }

        let lockedRecent = await recent()
        let restored = await bridge.handleBrowserData("sessions.restore", ["sessionId": gone.id.uuidString], for: context)
        let stillClosed = manager.closedTabs.contains { $0.id == gone.id }
        let lockedListed = listed(), lockedSelected = secret.isSelected(for: context)
        var refused = false
        do { try await secret.loadURL(URL(string: "https://vaultupdate.selftest.example/")!, for: context) } catch { refused = true }
        let before = Set(manager.allTabs.map(\.id)), searchedFrom = secret.lastAttemptedURL
        let searched = await bridge.handle(
            ["artemisCompat": "search.query", "text": "artemis selftest", "disposition": "CURRENT_TAB"], for: context)
        let searchedInto = secret.lastAttemptedURL != searchedFrom
        manager.allTabs.filter { !before.contains($0.id) }.forEach { manager.close($0) }
        manager.selectSpace(vault)

        SpaceLock.shared.requireUnlock(for: vault)
        let openRecent = await recent(), openListed = listed()
        manager.selectSpace(home)
        record(
            "locked space: an extension's sessions.getRecentlyClosed leaves out a tab closed there and restore can't reopen it, until it opens",
            kept && !lockedRecent && restored?["session"] == nil && stillClosed && openRecent,
            "closed \(kept), listed \(lockedRecent) → \(openRecent), restored \(restored?["session"] != nil)")
        record(
            "locked space: an extension's tabs.query leaves its tabs out, none reads as active, and tabs.update on one fails, until it opens",
            !lockedListed && !lockedSelected && refused && openListed,
            "listed \(lockedListed) → \(openListed), active \(lockedSelected), update refused \(refused)")
        record(
            "locked space: chrome.search into the current tab never loads the locked space's page",
            searched?["ok"] as? Bool == true && !searchedInto, "\(String(describing: searched)), loaded into it \(searchedInto)")
    }

    /// chrome.history, topSites and browsingData while the space that visited `only` is locked
    private static func recordLockedHistoryAPI(manager: TabManager, vault: Space, only: URL, both: URL) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lockedhistory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Locked History Probe", "version": "1.0",
            "permissions": ["history", "topSites", "browsingData", "sessions", "search"],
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
        await recordLockedTabsAPI(manager: manager, vault: vault, context: context)

        // a pin ⌘W only slept, unpinned since, keeps its record for ⌘Z but is no closed session
        do {
            let pin = manager.newTab(url: nil, select: true)
            await load(pin, html: "<html><title>Sessions pin</title><body>p</body></html>")
            manager.togglePin(pin)
            manager.selectedTabID = pin.id
            manager.closeSelectedTab()
            await settle(.seconds(2)) { pin.pendingURL != nil }
            let listed = { () async -> Bool in
                (await ask("sessions.recent", [:])["sessions"] as? [[String: Any]] ?? [])
                    .contains { ($0["tab"] as? [String: Any])?["sessionId"] as? String == pin.id.uuidString }
            }
            let slept = await listed()
            manager.togglePin(pin)
            let unpinned = await listed()
            let restored = await ask("sessions.restore", ["sessionId": pin.id.uuidString])["session"] != nil
            manager.close(pin)
            while manager.closedTabs.first?.id == pin.id { manager.removeFirstForTesting() }
            record(
                "chrome.sessions: a pin ⌘W slept is listed, and once unpinned is neither listed nor restored",
                slept && !unpinned && !restored, "slept \(slept), unpinned \(unpinned), restored \(restored)")
        }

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
