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
    /// what each automatic sleep takes: background tabs idle 10 minutes and 1 minute, a pin and a
    /// favourite idle 10 minutes, all loaded and off screen
    static func testTabSleep(manager: TabManager) async {
        let previous = manager.selectedTabID
        func fixture() async -> [(name: String, tab: BrowserTab)] {
            let old = manager.newTab(url: nil, select: false)
            let recent = manager.newTab(url: nil, select: false)
            let pin = manager.newTab(url: nil, select: false)
            manager.togglePin(pin)
            let favourite = BrowserTab()
            favourite.isEssential = true
            manager.essentials.append(favourite)
            let tabs = [("background", old), ("recent", recent), ("pin", pin), ("favourite", favourite)]
            for (_, tab) in tabs { await load(tab, html: "<title>Sleeper</title>") }
            for (name, tab) in tabs { tab.lastAccessed = Date(timeIntervalSinceNow: name == "recent" ? -60 : -600) }
            manager.selectedTabID = previous
            return tabs
        }
        func slept(_ tabs: [(name: String, tab: BrowserTab)]) -> String {
            let names = tabs.filter { $0.tab.isHibernated }.map(\.name)
            for (_, tab) in tabs { tab.isEssential ? manager.removeEssential(tab) : manager.close(tab) }
            return names.isEmpty ? "none" : names.joined(separator: " ")
        }

        var tabs = await fixture()
        await manager.relieveMemoryPressure()
        let critical = slept(tabs)
        record("tabsleep: critical pressure sleeps background tabs and favourites, never a shown space's pin",
            critical == "background recent favourite", "slept \(critical)")

        tabs = await fixture()
        for (_, tab) in tabs { tab.lastAccessed = .distantPast }
        await manager.hibernateIdleTabs()
        let idle = slept(tabs)
        record("tabsleep: the idle sweep never sleeps a shown space's pin",
            idle == "background recent favourite", "slept \(idle)")
        manager.selectedTabID = previous

        // past the newest few, a third of the wait; a warning sleeps everything past them
        let wait = (UserDefaults.standard.object(forKey: TabManager.hibernateAfterMinutesKey) as? Double
            ?? TabManager.defaultHibernateAfterMinutes) * 60
        func ranked() async -> [BrowserTab] {
            var made: [BrowserTab] = []
            for index in 0..<(TabManager.awakeTabCount + 2) {
                let tab = manager.newTab(url: nil, select: false)
                await load(tab, html: "<title>Ranked</title>")
                tab.lastAccessed = Date(timeIntervalSinceNow: -wait / 3 - 60 - Double(index))
                made.append(tab)
            }
            manager.selectedTabID = previous
            return made
        }
        func verdict(_ made: [BrowserTab], sleeps: (Int, BrowserTab) -> Bool) -> (Bool, String) {
            let order = manager.sleepCandidates().map(\.id)
            let wrong = made.filter { tab in
                let rank = order.firstIndex(of: tab.id) ?? -1
                return tab.isHibernated != sleeps(rank, tab)
            }
            let detail = made.map { "\(order.firstIndex(of: $0.id) ?? -1):\($0.isHibernated ? "z" : "a")" }
            return (wrong.isEmpty && made.contains(where: \.isHibernated), detail.joined(separator: " "))
        }
        var made = await ranked()
        await manager.hibernateIdleTabs()
        var (right, detail) = verdict(made) { rank, _ in rank >= TabManager.awakeTabCount }
        for tab in made { manager.close(tab) }
        record("tabsleep: past the newest \(TabManager.awakeTabCount), a third of the idle wait sleeps a tab", right, detail)

        made = await ranked()
        for tab in made { tab.lastAccessed = Date(timeIntervalSinceNow: -Double(made.firstIndex { $0 === tab } ?? 0)) }
        await manager.relieveMemoryPressure(critical: false)
        (right, detail) = verdict(made) { rank, _ in rank >= TabManager.awakeTabCount }
        for tab in made { manager.close(tab) }
        record("tabsleep: a memory warning sleeps the tabs past the newest few", right, detail)

        // a pin in a space no window shows, and a far space's own page, sleep like any other
        let far = (0..<3).map { Space(name: "SelfTest Far \($0)", icon: "circle.fill") }
        manager.spaces.append(contentsOf: far)
        let pin = BrowserTab()
        pin.isPinned = true
        let own = BrowserTab()
        far[2].tabs = [pin, own]
        far[2].selectedTabID = own.id
        for tab in [pin, own] {
            await load(tab, html: "<title>Far</title>")
            tab.lastAccessed = Date(timeIntervalSinceNow: -60)
        }
        let shownAt = manager.spaces.firstIndex { $0.id == manager.selectedSpaceID } ?? 0
        await manager.relieveMemoryPressure()
        let farAway = (manager.spaces.firstIndex { $0 === far[2] } ?? 0) - shownAt >= 2
        record(
            "tabsleep: a pin and the own page of a space far from any shown one sleep",
            !farAway || (pin.isHibernated && own.isHibernated),
            "pin \(pin.isHibernated) own \(own.isHibernated) far \(farAway)")
        manager.spaces.removeAll { space in far.contains { $0 === space } }

        // unsent text keeps a page awake; a sleeping page keeps a still for its wake
        let typed = manager.newTab(url: nil, select: false)
        let plain = manager.newTab(url: nil, select: false)
        manager.selectedTabID = previous
        for tab in [typed, plain] {
            tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            await load(tab, html: "<title>Form</title><form><textarea id=t></textarea></form>")
        }
        _ = try? await typed.webView.evaluateJavaScript("document.getElementById('t').value = 'half a reply'")
        let notifier = manager.newTab(url: nil, select: false)
        manager.selectedTabID = previous
        let notifierSite = "https://notify.selftest.example"
        notifier.webView.loadHTMLString("<title>Chat</title>", baseURL: URL(string: notifierSite + "/"))
        await settle { !notifier.webView.isLoading && notifier.url?.host() == "notify.selftest.example" }
        manager.currentProfile.sitePermissions.set(.allow, for: notifierSite, .notifications, ephemeral: false)
        defer { manager.currentProfile.sitePermissions.forget(notifierSite) }
        await manager.relieveMemoryPressure()
        record(
            "tabsleep: a page holding unsent text stays awake, a plain one sleeps with a still",
            !typed.isHibernated && plain.isHibernated && plain.sleepImage != nil,
            "typed \(typed.isHibernated) plain \(plain.isHibernated) still \(plain.sleepImage != nil)")
        record(
            "tabsleep: a page whose site may send notifications stays awake",
            notifier.mayNotify && !notifier.isHibernated, "may notify \(notifier.mayNotify), asleep \(notifier.isHibernated)")
        manager.close(notifier)
        plain.activateIfNeeded()
        let covered = plain.wakeStill != nil
        plain.webView.stopLoading()
        let start = Date()
        await settle(.seconds(8)) { plain.wakeStill == nil }
        let gone = Date().timeIntervalSince(start)
        record(
            "tabsleep: a woken page shows its still until the load ends, and a stopped load drops it within 5 s",
            covered && plain.wakeStill == nil && plain.sleepFrame == nil && gone < 5.5,
            String(format: "covered %@, gone after %.1f s", "\(covered)", gone))
        for tab in [typed, plain] { manager.close(tab) }
        manager.selectedTabID = previous

        // window-sized background pages, so each still is as large as a real one
        let pages = (0..<8).map { _ in manager.newTab(url: nil, select: false) }
        manager.selectedTabID = previous
        for (i, tab) in pages.enumerated() {
            tab.webView.frame = CGRect(x: 0, y: 0, width: 1440, height: 860)
            let text = String(repeating: "<p>A page of ordinary prose, set in paragraphs, with a link or two and a heading above it.</p>", count: 40)
            await load(tab, html: "<body style='margin:0;padding:40px;font:16px Georgia;background:linear-gradient(135deg,hsl(\(i * 40),70%,75%),hsl(\(i * 40 + 120),60%,45%))'><h1>Page \(i)</h1>\(text)</body>")
            tab.lastAccessed = Date(timeIntervalSinceNow: -600)
        }
        BrowserTab.sleepStills = []
        BrowserTab.encodesOnMain = 0
        await manager.relieveMemoryPressure()
        let main = BrowserTab.sleepStills.sorted(), size = pages.first?.sleepImage?.representations.first.map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "none"
        func ms(_ d: Duration?) -> String { String(format: "%.1f", (d ?? .zero) / .milliseconds(1)) }
        record(
            "tabsleep perf: the main thread's time per still of a page put to sleep",
            main.count >= pages.count && pages.allSatisfy(\.isHibernated) && BrowserTab.encodesOnMain == 0,
            "\(pages.count(where: \.isHibernated)) of \(pages.count) asleep, \(main.count) stills of \(size) px; main p50 \(ms(main.dropFirst(main.count / 2).first)), max \(ms(main.last)), total \(ms(main.reduce(.zero, +))) ms; \(BrowserTab.encodesOnMain) encodes on main")
        for tab in pages { manager.close(tab) }
        manager.selectedTabID = previous
    }
}
#endif
