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
    /// a relaunch puts a favourite back where it was, back list and all
    static func testFavouriteState(manager: TabManager) async {
        guard let served = serveLoopback("<html><title>Served</title><body>s</body></html>") else {
            return record("favourite state: the page is served", false)
        }
        let before = manager.sessionSnapshot()
        defer {
            SessionStore.save(before)
            manager.reloadFromDisk()
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
        }
        let profileID = manager.currentProfile.id
        let home = URL(string: "http://127.0.0.1:\(served.port)/")!
        let deep = home.appendingPathComponent("deep")
        let tab = manager.newTab(url: home, select: false)
        await settle { tab.url == home && !tab.isLoading }
        manager.toggleEssential(tab)
        manager.focus(tab)
        await settle { manager.selectedTab === tab && tab.pendingURL == nil && !tab.isLoading }
        tab.load(deep)
        await settle { tab.url == deep && !tab.isLoading }
        let wentDeep = tab.canGoBack

        manager.saveNow()
        manager.reloadFromDisk()
        let restored = manager.core.profile(profileID)?.essentials.first { $0.id == tab.id }
        let kept = TabStateStore.read(tab.id) != nil
        record(
            "restored titles: a relaunched favourite shows its page's title before it loads",
            restored?.url == nil && restored?.title == "Served", restored?.title ?? "not restored")
        if let restored { manager.focus(restored) }
        await settle(.seconds(5)) { restored?.url == deep && restored?.isLoading == false && restored?.canGoBack == true }
        record(
            "favourite state: a relaunch brings a favourite back on its page with Back to where it came from",
            wentDeep && kept && restored?.url == deep && restored?.canGoBack == true,
            "went deep \(wentDeep), file kept \(kept), restored on \(restored?.url?.absoluteString ?? "nil"), back \(restored?.canGoBack == true)")
        if let restored { manager.removeEssential(restored) }
    }

    /// a relaunch shows each tab under its page's title before the tab loads
    static func testRestoredTitles(manager: TabManager) async {
        let page = URL(string: "https://restored-titles.selftest.example/issue/1")!
        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        tab.webView.loadHTMLString("<html><title>Distinct Restored Title</title><body>t</body></html>", baseURL: page)
        await settle { tab.url == page && tab.title == "Distinct Restored Title" }
        let saved = (try? JSONEncoder().encode(manager.sessionSnapshot()))
            .flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }?
            .spaces.first { $0.id == manager.currentSpace.id }
        let rebuilt = saved.map { TabManager.makeSpace(from: $0) }?.tabs.first { $0.id == tab.id }
        record(
            "restored titles: a relaunched tab shows its page's title before it loads",
            rebuilt?.title == "Distinct Restored Title" && rebuilt?.pendingURL == page, rebuilt?.title ?? "not rebuilt")
    }

    /// a launch restoring a page asks for a spare web process, and that page's first web view takes it
    static func testLaunchPageTakesSpare(manager: TabManager) async {
        let drained = BrowserTab.holdsSpareProcess ? WKWebView(frame: .zero, configuration: BrowserTab.defaultConfiguration()) : nil
        drained?.loadHTMLString("", baseURL: nil)
        let none = !BrowserTab.holdsSpareProcess
        let tab = manager.newTab(url: nil, select: false)
        defer { manager.close(tab) }
        manager.asksSpareProcessForLaunchPage()
        let asked = BrowserTab.holdsSpareProcess
        tab.webView.loadHTMLString("<p>t</p>", baseURL: URL(string: "https://launch-spare.selftest.example/")!)
        let taken = !BrowserTab.holdsSpareProcess
        withExtendedLifetime(drained) {}
        record(
            "restored titles: a launch page's first web view takes the spare process launch asked for",
            none && asked && taken, "none before \(none), asked \(asked), taken \(taken)")
    }

    /// only when named, twice: the first launch leaves two windows on two spaces and quits keeping them, the
    /// second checks each restored window shows its own
    static func testWindowSpaces(manager: TabManager) async {
        let defaults = UserDefaults.standard, key = "selftestWindowSpaces"
        guard let saved = defaults.dictionary(forKey: key) else {
            let home = manager.currentSpace
            let made = ["Restore SelfTest", "Restore SelfTest Gap", "Restore SelfTest Saved"].map {
                manager.createSpace(
                    name: $0, icon: "star.fill", appearance: SpacePreset.all[1].appearance,
                    profileID: manager.currentProfile.id)
            }
            let away = made[0]
            // a page in the saved space, which no window shows or neighbours, to stay asleep through the relaunch
            made[2].tabs.append(BrowserTab(restoring: URL(string: "http://127.0.0.1:9/")!, pinned: false))
            manager.selectSpace(home)
            guard let other = await Scripting.openWindow(incognito: false, on: away.id) else {
                made.forEach(manager.deleteSpace)
                return record("window spaces: a second window opens on the other space", false)
            }
            try? await Task.sleep(for: .seconds(1))
            // the session saves a space neither window shows, so whichever restores first must leave it
            manager.core.persistedSpaceID = made[2].id
            other.saveNow()
            let spaces = ([home] + made).map(\.id.uuidString)
            defaults.set(["spaces": spaces, "windows": BrowserWindows.shared.spacesByWindow], forKey: key)
            emit("window spaces: \(home.name) and \(away.name) left open for the relaunch")
            // the quit keeps the windows only with NSQuitAlwaysKeepsWindows set before this launch, as the script does
            NSApp.terminate(nil)
            while true { try? await Task.sleep(for: .seconds(1)) }
        }
        defaults.removeObject(forKey: key)
        let ids = (saved["spaces"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        let byWindow = saved["windows"] as? [String: String] ?? [:]
        let windows = BrowserWindows.shared
        var shown: [TabManager] = []
        for _ in 0..<50 where shown.count < 2 {
            shown = windows.mainManagers
            try? await Task.sleep(for: .milliseconds(100))
        }
        // each window, found by its identifier, on its own space with the carousel and backdrop on that slot
        let each = shown.map { browser -> (ok: Bool, line: String) in
            let id = windows.window(of: browser)?.identifier?.rawValue ?? "-"
            let slot = browser.spaces.firstIndex { $0.id == browser.selectedSpaceID }.map { Double($0) }
            let ok = byWindow[id] == browser.selectedSpaceID.uuidString
                && browser.spacePagePosition == slot && browser.backdropPosition == slot
            return (ok, "\(id) \(browser.currentSpace.name)\(ok ? "" : " (wrong)")")
        }
        let pick = manager.spaces.first { $0.id == manager.core.persistedSpaceID }?.name ?? "-"
        record(
            "window spaces: after a relaunch each restored window shows the space it showed",
            shown.count == 2 && byWindow.count == 2 && each.allSatisfy(\.ok),
            each.map(\.line).joined(separator: ", ") + ", saved pick \(pick)")
        record(
            "window spaces: the saved pick stays what it was at the quit, not a restored window's space",
            manager.core.persistedSpaceID == ids.last, pick)
        let asleep = manager.spaces.first { $0.id == ids.last }?.tabs.first
        record(
            "window spaces: no restored window wakes the saved space's page on its way to its own",
            asleep != nil && asleep?.pendingURL != nil, asleep.map { $0.pendingURL == nil ? "woken" : "asleep" } ?? "no page")
        if let home = manager.spaces.first(where: { $0.id == ids.first }) { manager.selectSpace(home) }
        for window in shown where window !== manager { windows.window(of: window)?.close() }
        for space in manager.spaces where ids.dropFirst().contains(space.id) { manager.deleteSpace(space) }
    }
}
#endif
