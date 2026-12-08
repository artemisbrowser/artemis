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
    static func testLiveFolders(manager: TabManager) async {
        let space = manager.currentSpace
        let tabsBefore = Set(space.tabs.map(\.id))
        let foldersBefore = Set(space.folders.map(\.id))
        let selectedBefore = manager.selectedTabID
        guard
            let server = LiveLoopback(reply: { path, port in
                func http(_ status: String, _ type: String, _ body: String) -> Data {
                    Data(
                        ["HTTP/1.1 \(status)", "Content-Type: \(type)", "Content-Length: \(body.utf8.count)",
                         "Connection: close", "", body].joined(separator: "\r\n").utf8)
                }
                switch path {
                case "/feed.xml":
                    return http(
                        "200 OK", "application/rss+xml",
                        """
                        <rss version="2.0"><channel><title>Loopback Live</title>
                        <item><title>Served one</title><link>http://127.0.0.1:\(port)/item/1</link>
                        <pubDate>Wed, 04 Nov 2026 10:30:00 +0000</pubDate></item>
                        <item><title>Served two</title><link>http://127.0.0.1:\(port)/item/2</link>
                        <pubDate>Wed, 04 Nov 2026 09:30:00 +0000</pubDate></item>
                        </channel></rss>
                        """)
                case "/slow.xml":
                    Thread.sleep(forTimeInterval: 0.6)
                    return http("200 OK", "application/rss+xml", "<rss version=\"2.0\"><channel></channel></rss>")
                case "/page.html":
                    return http(
                        "200 OK", "text/html",
                        #"<html><link rel="alternate" type="application/rss+xml" href="/feed.xml"></html>"#)
                case let item where item.hasPrefix("/item/"):
                    return http("200 OK", "text/html", "<html><title>Item</title><body>item</body></html>")
                default: return http("500 Internal Server Error", "text/plain", "down")
                }
            })
        else { return record("live folders: a loopback server starts", false) }
        let base = "http://127.0.0.1:\(server.port)"
        defer {
            server.close()
            space.tabs.removeAll { !tabsBefore.contains($0.id) }
            space.folders.removeAll { !foldersBefore.contains($0.id) }
            space.normalizeTree()
            manager.selectedTabID = selectedBefore
            for profile in manager.profiles { profile.history.forget { $0.url.host() == "127.0.0.1" } }
            LiveRefresh.shared.reschedule()
        }

        func row(_ n: Int, title: String? = nil) -> LiveRow {
            LiveRow(id: "item-\(n)", title: title ?? "Item \(n)", link: URL(string: "\(base)/item/\(n)"))!
        }
        func pull(_ n: Int) -> LiveRow {
            LiveRow(
                id: "github:selftest/live#\(n)", title: "Pull \(n)", subtitle: "selftest/live #\(n)",
                link: URL(string: "https://github.com/selftest/live/pull/\(n)"), state: .open)!
        }
        // the fixture folder's source is the loopback feed, and it was just tried, so no tick refreshes it
        guard let folder = manager.newFolder(named: "Live Fixture") else {
            return record("live folders: a folder can be made", false)
        }
        let live = LiveFolder(sources: [.feed(URL(string: "\(base)/feed.xml")!)])
        live.attempted = Date()
        folder.live = live
        func apply(_ rows: [LiveRow], states: [String: LiveState] = [:]) async {
            await manager.applyLive(.rows(rows, total: nil), to: folder, in: space) { states[$0.absoluteString] }
        }
        func filed() -> [BrowserTab] {
            space.tabIDs(under: .folder(folder.id)).compactMap { id in space.tabs.first { $0.id == id } }
        }
        func ids() -> [String] { filed().compactMap { live.items[$0.id]?.id } }
        func tab(_ id: String) -> BrowserTab? { filed().first { live.items[$0.id]?.id == id } }

        await apply([row(1), row(2), pull(3)])
        record(
            "live folders: the first fill files a lazy tab per row, in order and titled, none of them unread",
            ids() == ["item-1", "item-2", "github:selftest/live#3"] && filed().allSatisfy { $0.pendingURL != nil }
                && filed().map(\.title) == ["Item 1", "Item 2", "Pull 3"]
                && live.unreadCount(of: folder, in: space) == 0 && live.fetched != nil,
            "\(ids()) \(filed().map(\.title))")

        await apply([row(4), row(1, title: "Item 1 renamed"), row(2), pull(3)])
        let fresh = tab("item-4")
        record(
            "live folders: a new row arrives unread at the top, and a retitled row's tab follows",
            ids().first == "item-4" && fresh.map(live.isUnread) == true
                && live.unreadCount(of: folder, in: space) == 1 && tab("item-1")?.title == "Item 1 renamed",
            "\(ids())")
        manager.setExpanded(folder, false)
        let folded = live.foldedUnread(of: folder, in: space)
        let tried = Date()
        live.attempted = tried
        live.fetched = tried.addingTimeInterval(-600)
        manager.setExpanded(folder, true)
        await settle(.milliseconds(500)) { live.attempted != tried }
        record(
            "live folders: only a folded folder shows its unread count",
            folded == 1 && live.foldedUnread(of: folder, in: space) == 0, "folded \(folded)")
        record(
            "live folders: opening a folder tried a moment ago refreshes nothing, though that try failed",
            live.attempted == tried && !live.isRefreshing)

        let kept = ids()
        await manager.applyLive(.unavailable(.network), to: folder, in: space) { _ in nil }
        let network = live.problem
        await manager.applyLive(.needsSignIn, to: folder, in: space) { _ in nil }
        record(
            "live folders: a failed or signed-out fetch keeps every item and says why on the row",
            ids() == kept && network == .unavailable(.network) && live.problem == .needsSignIn
                && live.problemText?.contains("Sign in") == true)
        await manager.applyLive(.unavailable(.refused), to: folder, in: space) { _ in nil }
        record("live folders: a refusal changes nothing", ids() == kept && live.problem == .needsSignIn)

        if let fresh {
            manager.selectedTabID = fresh.id
            record(
                "live folders: looking at an item reads it",
                !live.isUnread(fresh) && live.items[fresh.id]?.opened == true
                    && live.unreadCount(of: folder, in: space) == 0)
        }

        if let second = tab("item-2") { manager.close(second) }
        await apply([row(4), row(1), row(2), pull(3)])
        record(
            "live folders: a closed item stays dismissed while its source still lists it, and the error clears",
            !ids().contains("item-2") && live.dismissed.contains("item-2") && live.problem == nil, "\(ids())")

        let untouched = tab("item-1")
        let closedBefore = manager.closedTabs.count
        await apply([row(4), pull(3)])
        record(
            "live folders: an untouched item that left goes quietly, and its dismissal is forgotten",
            untouched.map { gone in !space.tabs.contains { $0 === gone } } == true
                && manager.closedTabs.count == closedBefore && !live.dismissed.contains("item-2"),
            "\(ids())")
        await apply([pull(3)])
        record(
            "live folders: an opened item that left stays as a plain tab",
            fresh.map { kept in filed().contains { $0 === kept } && live.items[kept.id] == nil } == true)

        var looked = 0
        await manager.applyLive(.rows([], total: nil), to: folder, in: space) { _ in
            looked += 1
            return .open
        }
        record(
            "live folders: a feed's pull-request link leaves like any row, with no state lookup",
            ids().isEmpty && looked == 0, "\(ids()) looked \(looked)")
        // a GitHub list until the repository check, never refreshed: `attempted` is fresh
        live.sources = [.github(.created)]
        await apply([pull(3)])

        let link = "https://github.com/selftest/live/pull/3"
        await apply([], states: [link: .open])
        let afterApproval = ids()
        await apply([])
        record(
            "live folders: a pull request that left its query stays while open, approved, or unknown",
            afterApproval == ["github:selftest/live#3"] && ids() == ["github:selftest/live#3"], "\(ids())")
        await apply([], states: [link: .merged])
        record("live folders: a merged pull request leaves", ids().isEmpty, "\(ids())")
        await apply([pull(5), pull(6)])
        let five = tab("github:selftest/live#5")
        let six = tab("github:selftest/live#6")
        if let five { live.items[five.id]?.opened = true }
        await apply(
            [],
            states: [
                "https://github.com/selftest/live/pull/5": .closed, "https://github.com/selftest/live/pull/6": .closed,
            ])
        record(
            "live folders: a closed pull request takes an untouched tab along and leaves an opened one",
            ids().isEmpty && five.map { kept in filed().contains { $0 === kept } } == true
                && six.map { gone in !space.tabs.contains { $0 === gone } } == true,
            "\(filed().map(\.title))")

        live.sources = [.feed(URL(string: "\(base)/feed.xml")!)]

        let scoped = LiveFolder(sources: [.github(.reviewRequested, repo: "Selftest/Live"), .github(.created)])
        let unscoped = LiveFolder(
            LiveFolderData(sources: [#"{"github":{"_0":"created"}}"#], items: [], dismissed: [], fetched: nil))
        record(
            "live folders: a repository filter goes into the GitHub search itself, and survives a relaunch",
            GitHubQuery.reviewRequested.terms(in: "Selftest/Live")
                == GitHubQuery.reviewRequested.terms + " repo:Selftest/Live"
                && GitHubQuery.created.terms(in: nil) == GitHubQuery.created.terms
                && LiveFolder(scoped.data(for: folder, in: space))?.sources == scoped.sources
                && unscoped?.sources == [.github(.created)])

        // persistence
        await apply([row(9), pull(7)])
        live.dismissed.insert("item-10")
        func find(_ id: UUID, in list: [EntryData]) -> EntryData? {
            for node in list {
                if node.id == id { return node }
                if let hit = find(id, in: node.children ?? []) { return hit }
            }
            return nil
        }
        guard let blob = try? JSONEncoder().encode(manager.sessionSnapshot()),
            let back = try? JSONDecoder().decode(BrowsingSession.self, from: blob),
            let saved = back.spaces.first(where: { $0.id == space.id }),
            let entry = find(folder.id, in: saved.todayEntries), let data = entry.live
        else { return record("live folders: the session round-trips", false) }
        let rebuilt = TabManager.makeSpace(from: saved)
        let restored = rebuilt.folder(folder.id)?.live
        let titles = rebuilt.tabIDs(under: .folder(folder.id)).compactMap { id in rebuilt.tabs.first { $0.id == id } }
            .filter { restored?.items[$0.id] != nil }.map(\.title)
        record(
            "live folders: the source, items, dismissals and last fetch survive a relaunch, titles and laziness too",
            restored?.sources == live.sources && Set(restored?.items.values.map(\.id) ?? []) == Set(ids())
                && restored?.dismissed.contains("item-10") == true && restored?.fetched != nil
                && titles == ["Item 9", "Pull 7"] && restored?.items.values.allSatisfy { !$0.opened } == true,
            "\(titles)")

        struct OlderEntry: Decodable {
            var kind: String
            var id: UUID
            var name: String?
            var children: [OlderEntry]?
        }
        let older = (try? JSONEncoder().encode(saved.todayEntries))
            .flatMap { try? JSONDecoder().decode([OlderEntry].self, from: $0) }?.first { $0.id == folder.id }
        record(
            "live folders: an older build reads a plain folder holding the item tabs",
            older?.kind == "folder" && older?.name == "Live Fixture"
                && Set(data.items.map(\.tab)).isSubset(of: older?.children?.map(\.id) ?? [])
                && data.items.allSatisfy { item in saved.tabs.contains { $0.id == item.tab } })
        var newer = data
        newer.sources = [#"{"calendar":{"_0":"x"}}"#]
        let garbled = Data(#"{"kind":"folder","id":"\#(folder.id)","name":"F","live":{"sources":7}}"#.utf8)
        let salvaged = try? JSONDecoder().decode(EntryData.self, from: garbled)
        record(
            "live folders: a source from a later build, or a garbled one, leaves a plain folder",
            LiveFolder(newer) == nil && salvaged?.kind == "folder" && salvaged?.live == nil)

        guard let shut = manager.newFolder(named: "Live Closed") else {
            return record("live folders: a folder to close can be made", false)
        }
        let shutLive = LiveFolder(sources: [.feed(URL(string: "\(base)/feed.xml")!)])
        shutLive.attempted = Date()
        shut.live = shutLive
        await manager.applyLive(.rows([row(12)], total: nil), to: shut, in: space) { _ in nil }
        manager.closeFolder(shut)
        manager.reopenLastClosedTab()
        let undone = space.folder(shut.id)
        let reopened = space.tabIDs(under: .folder(shut.id))
        if let undone { await manager.applyLive(.rows([row(12)], total: nil), to: undone, in: space) { _ in nil } }
        record(
            "live folders: undoing Close Folder brings the source back, and the reopened tab is its row's item again",
            undone?.live === shutLive && reopened.count == 1 && space.tabIDs(under: .folder(shut.id)) == reopened
                && reopened.first.flatMap { shutLive.items[$0]?.id } == "item-12" && !shutLive.dismissed.contains("item-12"),
            "\(reopened.count) reopened, now \(space.tabIDs(under: .folder(shut.id)).count), "
                + "live \(undone?.live === shutLive), item \(reopened.first.flatMap { shutLive.items[$0]?.id } ?? "none"), "
                + "dismissed \(shutLive.dismissed.sorted())")

        // scheduling. no await until the dates are put back, so no tick sees them
        let now = Date()
        let feed = URL(string: "\(base)/feed.xml")!
        let other = TabFolder(name: "Live Other")
        other.live = LiveFolder(sources: [.feed(feed)])
        space.folders.append(other)
        space.todayEntries.append(.folder(other.id))
        let vault = Space(name: "Live Vault", icon: "lock.fill")
        let locked = TabFolder(name: "Live Locked")
        locked.live = LiveFolder(sources: [.feed(feed)])
        vault.folders = [locked]
        vault.todayEntries = [.folder(locked.id)]
        vault.requiresUnlock = true
        manager.spaces.append(vault)
        live.attempted = now
        other.live?.attempted = now.addingTimeInterval(-7200)
        let dueSoon = LiveRefresh.due(in: manager.spaces, at: now.addingTimeInterval(60)).map(\.folder)
        let dueLater = LiveRefresh.due(in: manager.spaces, at: now.addingTimeInterval(LiveRefresh.interval + 60))
            .map(\.folder)
        other.live?.attempted = now
        record(
            "live folders: refreshes come every half hour, longest waiting first, and never in a locked space",
            dueSoon.count == 1 && dueSoon.first === other && dueLater.first === other
                && dueLater.contains { $0 === folder } && !dueLater.contains { $0 === locked },
            "\(dueSoon.map(\.name)) \(dueLater.map(\.name))")
        await manager.refreshLive(locked, in: vault)
        record(
            "live folders: a locked space fetches nothing",
            locked.live?.attempted == nil && locked.live?.fetched == nil)
        await manager.applyLive(.rows([row(11)], total: nil), to: locked, in: vault) { _ in nil }
        record(
            "live folders: rows that arrive once the space has locked file nothing",
            locked.live?.items.isEmpty == true && vault.tabs.isEmpty && locked.live?.fetched == nil)

        let burner = makeIncognito(from: manager)
        let hidden = TabFolder(name: "Hidden")
        hidden.live = LiveFolder(sources: [.feed(URL(string: "\(base)/feed.xml")!)])
        burner.currentSpace.folders.append(hidden)
        record(
            "live folders: an incognito window makes none, and its space is never due",
            burner.newLiveFolder(named: "Nope", sources: [.feed(URL(string: "\(base)/feed.xml")!)]) == nil
                && LiveRefresh.due(in: [burner.currentSpace], at: now.addingTimeInterval(86400)).isEmpty)
        burner.windowWillClose()

        LiveRefresh.shared.reschedule()
        let running = LiveRefresh.shared.isRunning
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        let asleep = LiveRefresh.shared.isRunning
        center.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        let awake = LiveRefresh.shared.isRunning
        let held = manager.spaces.flatMap(\.folders).compactMap { held in held.live.map { (held, $0) } }
        for (held, _) in held { held.live = nil }
        LiveRefresh.shared.reschedule()
        let stopped = !LiveRefresh.shared.isRunning
        locked.live = LiveFolder(sources: [.feed(feed)])
        LiveRefresh.shared.reschedule()
        let lockedOnly = !LiveRefresh.shared.isRunning
        for (held, state) in held { held.live = state }
        manager.deleteSpace(vault)
        record(
            "live folders: the timer runs while an unlocked space has a live folder, and pauses asleep",
            running && !asleep && awake && stopped && lockedOnly,
            "running \(running) asleep \(asleep) awake \(awake) stopped \(stopped) locked only \(lockedOnly)")
        space.folders.removeAll { $0 === other }
        space.normalizeTree()

        // end to end over the loopback feed, and the page's own feed
        guard let fed = manager.newLiveFolder(named: "Loopback", sources: [.feed(URL(string: "\(base)/feed.xml")!)])
        else { return record("live folders: a live folder can be made", false) }
        await settle(.seconds(10)) { fed.live?.fetched != nil }
        let fedTitles = space.tabIDs(under: .folder(fed.id))
            .compactMap { id in space.tabs.first { $0.id == id }?.title }
        record(
            "live folders: a new live folder fills from its feed at once", fedTitles == ["Served one", "Served two"],
            "\(fedTitles)")
        fed.live?.sources = [.feed(URL(string: "\(base)/gone.xml")!)]
        await manager.refreshLive(fed, in: space)
        record(
            "live folders: a feed that fails keeps the folder's tabs",
            space.tabIDs(under: .folder(fed.id)).count == 2 && fed.live?.problem == .unavailable(.network))

        let page = manager.newTab(url: nil, select: false)
        page.webView.loadHTMLString(
            #"<html><head><link rel="alternate" type="application/atom+xml" href="/blog/feed.xml"></head></html>"#,
            baseURL: URL(string: base + "/item/blog"))
        await settle { page.url != nil && !page.webView.isLoading }
        let declared = await page.declaredFeeds()
        manager.selectedTabID = page.id
        let offered = CommandBarEngine(manager: manager, pageFeeds: declared)
            .items(input: "live folder", scope: .actions, textHits: [], suggestions: []).map(\.title)
        let incognito = makeIncognito(from: manager)
        let hiddenAction = CommandBarEngine(manager: incognito, pageFeeds: declared)
            .items(input: "live folder", scope: .actions, textHits: [], suggestions: []).map(\.title)
        incognito.windowWillClose()
        record(
            "live folders: ⌘T offers a new live folder, and one from the page's declared feed, outside incognito",
            declared == [URL(string: base + "/blog/feed.xml")!] && offered.contains("New Live Folder…")
                && offered.contains("Live Folder from This Page’s Feed")
                && !hiddenAction.contains { $0.contains("Live Folder") },
            "\(declared) \(offered) \(hiddenAction)")

        manager.newLiveFolder(fromFeed: URL(string: base + "/page.html")!, page: page)
        await settle(.seconds(10)) { space.folders.contains { $0.name == "Loopback Live" } }
        manager.newLiveFolder(fromFeed: URL(string: base + "/blog/feed.xml")!, page: page)
        await settle(.seconds(10)) { manager.liveFolderDraft != nil }
        let unconfirmed = manager.liveFolderDraft
        manager.liveFolderDraft = nil
        record(
            "live folders: a page's feed is followed where discovery confirms it, else New Live Folder opens on it",
            space.folders.first { $0.name == "Loopback Live" }?.live?.sources == [.feed(feed)]
                && unconfirmed?.kind == .feed && unconfirmed?.found?.isEmpty == true
                && unconfirmed?.address == base + "/blog/feed.xml"
                && !space.folders.contains { $0.live?.sources == [.feed(URL(string: base + "/blog/feed.xml")!)] })
        manager.close(page)

        let draft = LiveFolderDraft(page: URL(string: base + "/slow.xml"))
        draft.kind = .feed
        let search = Task { await draft.find(in: space) }
        await settle { draft.isSearching }
        draft.address = base + "/page.html"
        await draft.find(in: space)
        await search.value
        let stale = draft.found
        await draft.find(in: space)
        let confirmed = draft.chosen
        draft.address += "?again"
        record(
            "live folders: New Live Folder searches once at a time, for the address the field still shows",
            stale == nil && confirmed == feed && draft.found == nil && draft.chosen == nil
                && !draft.canCreate,
            "stale \(stale?.map(\.url) ?? []) confirmed \(confirmed?.absoluteString ?? "nil")")
    }
}
#endif
