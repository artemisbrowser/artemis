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
    static func testBackupArchive(manager: TabManager) {
        // a fresh lab copy holds no preference until a test sets one
        let defaults = UserDefaults.standard
        let swipe = defaults.object(forKey: TabManager.swipeNavigationKey)
        defaults.set(true, forKey: TabManager.swipeNavigationKey)
        defer { defaults.set(swipe, forKey: TabManager.swipeNavigationKey) }
        let archive = BackupArchive.make(from: manager)
        record("backup: captures spaces", !archive.session.spaces.isEmpty)
        record("backup: captures preferences", !archive.preferences.isEmpty, "\(archive.preferences.count) keys")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? encoder.encode(archive),
            let restored = try? decoder.decode(BackupArchive.self, from: data)
        else {
            record("backup: round-trips through JSON", false, "encode/decode threw")
            return
        }
        record(
            "backup: round-trips through JSON",
            restored.session.spaces.count == archive.session.spaces.count
                && restored.preferences.count == archive.preferences.count)
        record(
            "backup: file is human-readable JSON",
            String(data: data, encoding: .utf8)?.contains("\"session\"") == true)

        // the retired chrome style setting restores as nothing: glass is all there is
        let styleKey = "chromeStyle"
        let storedStyle = UserDefaults.standard.object(forKey: styleKey)
        UserDefaults.standard.removeObject(forKey: styleKey)
        var legacy = restored
        legacy.preferences = [styleKey: .string("classic")]
        legacy.boosts = []
        legacy.zoomLevels = [:]
        BackupIO.restore(legacy, options: .init(spaces: false, boosts: false), into: manager)
        record(
            "backup: a stored Classic chrome style is dropped on restore",
            UserDefaults.standard.object(forKey: styleKey) == nil)
        UserDefaults.standard.set(storedStyle, forKey: styleKey)

        // merging is additive and idempotent — restoring the same backup twice
        let boostsBefore = BoostStore.shared.boosts.count
        BoostStore.shared.merge(archive.boosts)
        record("backup: re-merging Boosts adds nothing", BoostStore.shared.boosts.count == boostsBefore)
        let sited = Boost(host: "github.com", js: "1")
        let merged = BoostStore.shared.merge([Boost(host: "com", js: "1"), Boost(host: "co.uk", js: "1"), sited])
        record("backup: a Boost for a whole public suffix is not merged, one for a site is",
            merged == 1 && BoostStore.shared.boosts.contains { $0.id == sited.id }, "\(merged) merged")
        BoostStore.shared.remove(sited)
        let typed = Boost(host: " https://GitLab.com/", js: "1")
        let cleaned = BoostStore.shared.merge([Boost(host: "", js: "1"), Boost(host: "https://com/", js: "1"), typed])
        let landed = BoostStore.shared.boosts.first { $0.id == typed.id }
        record("backup: a Boost's host is cleaned before it is checked, and an empty one is not merged",
            cleaned == 1 && landed?.host == "gitlab.com", "\(cleaned) merged, host \(landed?.host ?? "none")")
        if let landed { BoostStore.shared.remove(landed) }

        let styled = Boost(host: "styled-backup.selftest.example", css: "body { margin: 0 }")
        let scripted = Boost(host: "scripted-backup.selftest.example", js: "document.title = 'planted'")
        var planted = restored
        planted.boosts = [styled, scripted]
        planted.session.spaces = Array(planted.session.spaces.prefix(1))
        let asked = BackupIO.restoreAlert(for: planted)
        record(
            "backup: the restore dialog says nothing of Boosts, scripted or not, and only asks to restore",
            asked.accessoryView == nil && !asked.informativeText.contains("Boost") && !asked.informativeText.contains("script")
                && asked.informativeText.contains("1 space will REPLACE your current spaces and tabs, and saved")
                && asked.buttons.map(\.title) == ["Restore", "Cancel"],
            asked.informativeText)
        var drawn = planted
        drawn.session.spaces[0].tabs = [TabRecord(url: "https://example.com/")]
        drawn.session.profiles = []
        let plain = BackupIO.restoreAlert(for: drawn).informativeText
        drawn.session.spaces[0].tabs.append(TabRecord(url: EaselPages.url(UUID().uuidString.lowercased()).absoluteString))
        let easels = BackupIO.restoreAlert(for: drawn).informativeText
        record(
            "backup: the restore dialog says easels aren't in it only when it holds an easel's tab",
            !plain.contains("Easels") && easels == plain + "\n\nEasels aren't in backups. Their tabs open only if the easel is on this Mac.", easels)
        func arrived(_ boost: Boost) -> Bool { BoostStore.shared.boosts.contains { $0.id == boost.id } }
        BackupIO.restore(planted, options: .init(spaces: false, preferences: false), into: manager)
        record(
            "backup: a restore keeps every Boost in the file, scripted ones too, for when Boosts return",
            arrived(styled) && arrived(scripted), "styled \(arrived(styled)), scripted \(arrived(scripted))")
        BoostStore.shared.remove(styled)
        BoostStore.shared.remove(scripted)

        let home = manager.core.defaultProfile
        home.suggestsSearches.toggle()
        record(
            "backup: carries the default profile's search suggestion choice",
            BackupArchive.make(from: manager).preferences[SearchSuggest.enabledKey] == .bool(home.suggestsSearches))
        home.suggestsSearches.toggle()

        // a second profile restored onto a machine that never had it, beside one only this machine has
        let before = manager.sessionSnapshot()
        let work = manager.createProfile(name: "SelfTest Backup", icon: "briefcase.fill")
        let local = manager.createProfile(name: "SelfTest Machine", icon: "desktopcomputer")
        defer {
            for id in [work.id, local.id] {
                if let profile = manager.core.profile(id) { manager.deleteProfile(profile) }
            }
            SessionStore.save(before)
            manager.reloadFromDisk()
        }
        work.searchEngine = SearchEngine.stored == .kagi ? .ecosia : .kagi
        work.suggestsSearches = true
        work.archiveAfterHours = 0
        let favourite = BrowserTab(
            restoring: URL(string: "https://backup-favourite.selftest.example/")!, pinned: false,
            dataStore: work.dataStore)
        favourite.isEssential = true
        favourite.customName = "Named Favourite"
        work.essentials = [favourite]
        let pin = BrowserTab(
            restoring: URL(string: "https://backup-space.selftest.example/")!, pinned: true,
            dataStore: work.dataStore)
        pin.customName = "Named Pin"
        let space = Space(name: "SelfTest Backup", icon: "briefcase.fill", tabs: [pin], profileID: work.id)
        manager.spaces.append(space)
        manager.profiles.removeAll { $0.id == local.id }
        guard let saved = try? encoder.encode(BackupArchive.make(from: manager)),
            let backup = try? decoder.decode(BackupArchive.self, from: saved)
        else {
            record("backup: a second profile round-trips through JSON", false, "encode/decode threw")
            return
        }
        manager.profiles.removeAll { $0.id == work.id }
        manager.spaces.removeAll { $0.id == space.id }
        manager.profiles.append(local)
        let onlySpaces = BackupIO.RestoreOptions(boosts: false, preferences: false)
        BackupIO.restore(backup, options: onlySpaces, into: manager)
        let profileCount = manager.profiles.count
        BackupIO.restore(backup, options: onlySpaces, into: manager)
        let restoredWork = manager.sessionSnapshot().profiles.first { $0.id == work.id }
        record(
            "backup: a second profile's favourites and settings restore onto a machine without it",
            restoredWork?.name == "SelfTest Backup" && restoredWork?.icon == "briefcase.fill"
                && restoredWork?.favourites.map(\.url) == ["https://backup-favourite.selftest.example/"]
                && restoredWork?.searchEngine == work.searchEngine.rawValue
                && restoredWork?.searchSuggestions == true && restoredWork?.archiveAfterHours == 0,
            "\(String(describing: restoredWork))")
        record(
            "backup: a second profile's spaces restore into it",
            manager.spaces.first { $0.id == space.id }?.profileID == work.id)
        let restoredPin = manager.spaces.first { $0.id == space.id }?.tabs.first
        let restoredFavourite = manager.core.profile(work.id)?.essentials.first
        record(
            "backup: a pinned tab and a favourite come back through the launch path with their names",
            restoredPin?.id == pin.id && restoredPin?.customName == "Named Pin"
                && restoredFavourite?.customName == "Named Favourite",
            "\(restoredPin?.customName ?? "nil") / \(restoredFavourite?.customName ?? "nil")")
        record(
            "backup: a profile the backup doesn't name survives the restore",
            manager.core.profile(local.id) != nil)
        record("backup: restoring a second time adds no profile", manager.profiles.count == profileCount)
        if let kept = manager.core.profile(local.id) {
            let moved = BrowserTab(
                id: pin.id, restoring: URL(string: "https://backup-moved.selftest.example/")!, pinned: false,
                dataStore: kept.dataStore)
            moved.isEssential = true
            kept.essentials = [moved]
        }
        BackupIO.restore(backup, options: onlySpaces, into: manager)
        let ids = manager.spaces.flatMap(\.tabs).map(\.id) + manager.core.allEssentials.map(\.id)
        let keptFavourite = manager.core.profile(local.id)?.essentials.first
        record(
            "backup: a kept profile's favourite that shares a tab's id with the backup comes back under its own",
            Set(ids).count == ids.count && manager.spaces.first { $0.id == space.id }?.tabs.first?.id == pin.id
                && (keptFavourite?.url ?? keptFavourite?.pendingURL)?.host() == "backup-moved.selftest.example"
                && keptFavourite?.id != pin.id,
            "\(ids.count) ids, \(Set(ids).count) distinct")

        // a disk that refuses the session file: the live tabs stay, and the backup can't land later
        let live = manager.spaces.map(\.id), engine = UserDefaults.standard.object(forKey: SearchSuggest.enabledKey) as? Bool
        var other = backup
        other.session.spaces = [SpaceData(id: UUID(), name: "SelfTest Refused", icon: "xmark", appearance: SpaceAppearance())]
        other.preferences = [SearchSuggest.enabledKey: .bool(!(engine ?? false))]
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = { $0.lastPathComponent == "session.json" ? CocoaError(.fileWriteOutOfSpace) : nil }
        }
        let took = BackupIO.restore(other, options: .init(boosts: false), into: manager)
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = nil
            AppStorageLocation.retryUnsaved()
        }
        let landedLater = SessionStore.load()?.spaces.contains { $0.name == "SelfTest Refused" }
        record(
            "backup: one that can't be written changes nothing, then or later",
            !took && manager.spaces.map(\.id) == live && landedLater == false
                && UserDefaults.standard.object(forKey: SearchSuggest.enabledKey) as? Bool == engine,
            "restored \(took), spaces kept \(manager.spaces.map(\.id) == live), landed later \(String(describing: landedLater))")

        // a file from before profiles: no profile section, spaces with container modes
        let oldSpace = UUID()
        let old = """
            {"formatVersion":1,"createdAt":"2026-10-01T09:00:00Z","appVersion":"0.9.0","boosts":[],
            "zoomLevels":{},"preferences":{},"session":{"version":1,
            "essentialURLs":["https://old-favourite.selftest.example/"],"selectedSpaceID":"\(oldSpace)",
            "spaces":[{"id":"\(oldSpace)","name":"SelfTest Old","containerMode":"shared",
            "tabs":[{"url":"https://old-tab.selftest.example/","isPinned":true}]}]}}
            """
        guard let oldArchive = try? decoder.decode(BackupArchive.self, from: Data(old.utf8)) else {
            record("backup: a backup from before profiles still restores", false, "decode threw")
            return
        }
        BackupIO.restore(oldArchive, options: onlySpaces, into: manager)
        let afterOld = manager.sessionSnapshot()
        record(
            "backup: a backup from before profiles still restores",
            afterOld.spaces.map(\.name) == ["SelfTest Old"]
                && afterOld.spaces.first?.profileID == Profile.defaultID
                && afterOld.spaces.first?.tabs.map(\.url) == ["https://old-tab.selftest.example/"]
                && afterOld.essentialURLs == ["https://old-favourite.selftest.example/"],
            "\(afterOld.spaces.map(\.name)) \(afterOld.essentialURLs)")
        record(
            "backup: a backup from before profiles keeps this machine's profiles",
            manager.core.profile(work.id) != nil && manager.core.profile(local.id) != nil)
    }

    // MARK: - Sidebar folders
}
#endif
