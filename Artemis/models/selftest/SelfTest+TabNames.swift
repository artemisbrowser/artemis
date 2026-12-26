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
    /// a typed name belongs to its tab: it goes wherever the tab goes, and a second tab
    /// on the same page keeps its own
    static func testTabNames(manager: TabManager) async {
        let home = manager.currentSpace
        let previous = manager.selectedTabID
        let first = manager.newTab(url: nil, select: false)
        let second = manager.newTab(url: nil, select: false)
        let html = "<html><title>Chat</title><body>x</body></html>"
        await load(first, html: html)
        await load(second, html: html)
        let page = first.url
        defer {
            TabNameStore.shared.setGenerated(nil, for: page)
            for tab in [first, second] where manager.space(of: tab) != nil { manager.close(tab) }
            manager.selectedTabID = previous
        }

        manager.rename(first, to: "Direct Messages")
        manager.rename(second, to: "Server")
        record(
            "tab names: two tabs on one page keep names of their own",
            page != nil && first.url == second.url && first.displayTitle == "Direct Messages"
                && second.displayTitle == "Server",
            "\(first.displayTitle) / \(second.displayTitle)")

        TabNameStore.shared.setGenerated("Model Name", for: page)
        let unnamed = page.map { BrowserTab(restoring: $0, pinned: false) }
        record(
            "tab names: the model's name for a page shows on an unnamed tab, never over a typed one",
            unnamed?.displayTitle == "Model Name" && first.displayTitle == "Direct Messages",
            unnamed?.displayTitle ?? "no page")

        let elsewhere = URL(string: "https://names-elsewhere.selftest.example/")!
        first.webView.loadHTMLString("<html><title>Elsewhere</title><body>y</body></html>", baseURL: elsewhere)
        for _ in 0..<40 where first.url != elsewhere || first.isLoading {
            try? await Task.sleep(for: .milliseconds(100))
        }
        record(
            "tab names: a typed name stays through the tab's own navigation",
            first.url == elsewhere && first.displayTitle == "Direct Messages", first.displayTitle)

        let records = manager.sessionSnapshot().spaces.flatMap(\.tabs)
        let decoded = (try? JSONEncoder().encode(records))
            .flatMap { try? JSONDecoder().decode([TabRecord].self, from: $0) }
        record(
            "tab names: each tab's name is saved on its own record",
            decoded?.first { $0.id == first.id }?.name == "Direct Messages"
                && decoded?.first { $0.id == second.id }?.name == "Server",
            decoded?.first { $0.id == first.id }?.name ?? "no record")

        manager.togglePin(first)
        let whilePinned = first.isPinned ? first.displayTitle : "not pinned"
        manager.togglePin(first)
        record(
            "tab names: pinning and unpinning keep it",
            whilePinned == "Direct Messages" && !first.isPinned && first.displayTitle == "Direct Messages",
            whilePinned)

        manager.toggleEssential(first)
        let asFavourite = first.isEssential ? first.displayTitle : "not a favourite"
        let saved = manager.sessionSnapshot().profiles.first { $0.id == manager.currentProfile.id }
        let savedName = saved?.favourites.first { $0.id == first.id }?.name
        manager.toggleEssential(first)
        record(
            "tab names: a favourite keeps it, saved on its record, and keeps it back in the space",
            asFavourite == "Direct Messages" && savedName == "Direct Messages" && !first.isEssential
                && first.displayTitle == "Direct Messages",
            "\(asFavourite) / saved \(savedName ?? "nil")")

        second.hibernate()
        record(
            "tab names: a hibernated tab keeps it",
            second.isHibernated && second.displayTitle == "Server", "hibernated=\(second.isHibernated)")

        let profile = manager.createProfile(name: "SelfTest Names", icon: "person")
        let away = Space(name: "SelfTest Names", icon: "star.fill", profileID: profile.id)
        manager.spaces.append(away)
        manager.moveTab(first, toSpace: away)
        let moved = away.tabs.contains { $0.id == first.id } ? first.displayTitle : "didn't move"
        manager.moveTab(first, toSpace: home)
        manager.spaces.removeAll { $0.id == away.id }
        manager.deleteProfile(profile)
        record(
            "tab names: moving to a space in another profile keeps it",
            moved == "Direct Messages" && first.displayTitle == "Direct Messages", moved)

        manager.close(first)
        let remembered = manager.closedTabs.first?.customName
        let reopened = manager.reopenLastClosedTab()
        record(
            "tab names: ⇧⌘T brings a closed tab back with it",
            remembered == "Direct Messages" && reopened?.displayTitle == "Direct Messages",
            reopened?.displayTitle ?? "nothing reopened")
        if let reopened { manager.close(reopened) }

        let filed = manager.newTab(url: nil, select: false)
        await load(filed, html: html)
        manager.togglePin(filed)
        manager.rename(filed, to: "Filed Away")
        manager.close(filed)
        let entry = manager.archive.entries.first { $0.name == "Filed Away" }
        record("archive: a closed pinned tab is filed under the tab's own id", entry?.id == filed.id)
        if let entry { manager.restoreFromArchive(entry) }
        let unarchived = entry == nil ? nil : manager.currentSpace.tabs.first { $0.id == manager.selectedTabID }
        record(
            "tab names: an archived pinned tab is filed with it and comes back with it",
            unarchived?.customName == "Filed Away", unarchived?.displayTitle ?? "nothing restored")
        if let unarchived { manager.close(unarchived) }

        let written = (try? JSONEncoder().encode(manager.sessionSnapshot()))
            .flatMap { try? JSONDecoder().decode(BrowsingSession.self, from: $0) }
        let older = try? JSONDecoder().decode(BrowsingSession.self, from: Data(#"{"version":1,"spaces":[]}"#.utf8))
        record(
            "tab names: a session this build writes says its names are on its tabs, an older build's doesn't",
            written?.namesOnTabs == true && older?.namesOnTabs == false)

        testTabNameHandOver()
    }

    /// typed names in the url-keyed file reaching the tabs and archived tabs at those urls
    private static func testTabNameHandOver() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tabnames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "tabnames.json")
        let shared = URL(string: "https://handover.selftest.example/page?utm_source=x")!
        let pinned = URL(string: "https://handover.selftest.example/pinned")!
        let legacy: [String: TabNameStore.Names] = [
            TabNameStore.key(shared) ?? "": .init(custom: "Typed", generated: "Model", generatedFrom: "Title"),
            TabNameStore.key(pinned) ?? "": .init(custom: "Pin Typed"),
            "https://handover.selftest.example/nobody": .init(custom: "Orphan"),
        ]
        let original = try? JSONEncoder().encode(legacy)
        try? original?.write(to: file)

        let store = TabNameStore(file: file)
        let onPage = BrowserTab(restoring: shared, pinned: false)
        let samePage = BrowserTab(restoring: URL(string: "https://handover.selftest.example/page")!, pinned: false)
        let alreadyNamed = BrowserTab(restoring: shared, pinned: false)
        alreadyNamed.customName = "Mine"
        let offPin = BrowserTab(
            restoring: URL(string: "https://handover.selftest.example/elsewhere")!, pinned: true, pinnedURL: pinned)
        let archive = ArchiveStore(fileURL: folder.appending(path: "archive.json"))
        archive.add(id: UUID(), url: URL(string: "https://handover.selftest.example/nobody")!, title: "", spaceName: "", name: nil)
        archive.add(id: UUID(), url: shared, title: "", spaceName: "", name: "Filed")
        archive.add(id: UUID(), url: URL(string: "https://handover.selftest.example/untyped")!, title: "", spaceName: "", name: nil)
        store.handOverCustomNames(to: [onPage, samePage, alreadyNamed, offPin], archives: [archive])
        archive.saveNow()
        record(
            "tab names: at launch every tab on a page with a typed name takes it, a pin by its pinned page",
            onPage.customName == "Typed" && samePage.customName == "Typed"
                && alreadyNamed.customName == "Mine" && offPin.customName == "Pin Typed",
            [onPage, samePage, alreadyNamed, offPin].map { $0.customName ?? "nil" }.joined(separator: ", "))
        let archivedNames = archive.entries.map { $0.name ?? "nil" }
        record(
            "tab names: and so does an archived tab, even on a page no tab is on, never over its own",
            archivedNames == ["nil", "Filed", "Orphan"], archivedNames.joined(separator: ", "))
        store.saveNow()
        record(
            "tab names: the file keeps the typed names, for builds that read them by url",
            original != nil && (try? Data(contentsOf: file)) == original && store.generated(for: shared) == "Model")

        // an unreadable or empty file hands nothing over, and no save replaces its bytes
        for (label, bytes) in [("unreadable", Data("{ not json".utf8)), ("empty", Data())] {
            let odd = folder.appending(path: "\(label).json")
            try? bytes.write(to: odd)
            let oddStore = TabNameStore(file: odd)
            let tab = BrowserTab(restoring: shared, pinned: false)
            oddStore.handOverCustomNames(to: [tab], archives: [])
            oddStore.saveNow()
            record(
                "tab names: an \(label) file hands nothing over and keeps its bytes",
                tab.customName == nil && (try? Data(contentsOf: bytes.isEmpty ? odd : odd.appendingPathExtension("unreadable"))) == bytes)
        }
    }
}
#endif
