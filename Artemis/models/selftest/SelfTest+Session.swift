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
    static func testSession(manager: TabManager) async {
        // a fixture of its own: these assertions are about the file's shape, and
        // must not depend on how many tabs the developer happens to have open
        let fixture = manager.newTab(
            url: URL(string: "https://session.selftest.example/")!, select: false)
        defer { manager.close(fixture) }
        let snapshot = manager.sessionSnapshot()
        record("session: snapshot has spaces", !snapshot.spaces.isEmpty, "\(snapshot.spaces.count) spaces")
        let persisted = manager.core.persistedSpaceID
        manager.core.persistedSpaceID = UUID()
        record(
            "session: the space saved is the last one any window chose, not the saver's",
            manager.sessionSnapshot().selectedSpaceID == manager.core.persistedSpaceID)
        manager.core.persistedSpaceID = persisted

        guard let encoded = try? JSONEncoder().encode(snapshot),
            let decoded = try? JSONDecoder().decode(BrowsingSession.self, from: encoded)
        else {
            record("session: codable round-trip", false, "encode/decode threw")
            return
        }
        record(
            "session: codable round-trip",
            decoded.spaces.count == snapshot.spaces.count
                && decoded.selectedSpaceID == snapshot.selectedSpaceID)

        // a folded pinned section is part of the space the session keeps
        let folded = manager.currentSpace
        let wasFolded = folded.pinnedCollapsed
        folded.pinnedCollapsed = true
        let foldedData = manager.sessionSnapshot().spaces.first { $0.id == folded.id }
        folded.pinnedCollapsed = wasFolded
        let refolded = foldedData.flatMap { try? JSONEncoder().encode($0) }
            .flatMap { try? JSONDecoder().decode(SpaceData.self, from: $0) }
        record("session: a folded pinned section survives the round trip", refolded?.pinnedCollapsed == true)

        // tolerant decoding — a future/older file missing keys must still load
        let sparse = Data(#"{"spaces":[]}"#.utf8)
        let tolerant = try? JSONDecoder().decode(BrowsingSession.self, from: sparse)
        record("session: tolerates missing keys", tolerant != nil)

        // a newer build's fill, split axis and node kind, and a space that won't decode at all,
        // cost only themselves
        let future = Data(
            """
            {"spaces":[{"id":"\(UUID().uuidString)","name":"Future","appearance":{"fill":"hologram","angle":42},\
            "splitGroups":[{"tree":{"split":{"axis":"diagonal","children":[{"node":{"portal":{}},"ratio":1}]}}}],\
            "tabs":[{"url":"https://future.selftest.example/"},{"title":"no url"}]},{"name":"No id"}]}
            """.utf8)
        let newer = try? JSONDecoder().decode(BrowsingSession.self, from: future)
        let kept = newer?.spaces.first
        record(
            "session: a newer build's values, or one bad space or tab, cost only themselves",
            newer?.spaces.count == 1 && kept?.appearance.fill == .gradient && kept?.appearance.angle == 42
                && kept?.splitGroups.count == 1
                && kept?.tabs.map(\.url) == ["https://future.selftest.example/"],
            "\(newer?.spaces.count ?? -1) spaces, \(kept?.tabs.count ?? -1) tabs")

        // a profile's field in a newer shape costs that field, and one with no id takes the id only its space still names
        let work = UUID()
        let reshaped = Data(
            """
            {"profiles":[{"id":"\(work.uuidString)","name":"Work","essentialURLs":{"newer":true},\
            "archiveAfterHours":"never"}],"spaces":[{"id":"\(UUID().uuidString)","name":"Work","profileID":"\(work.uuidString)"}]}
            """.utf8)
        let profiled = try? JSONDecoder().decode(BrowsingSession.self, from: reshaped)
        func idless(_ count: Int) -> BrowsingSession? {
            let lost = (0..<count).map { #"{"name":"Lost \#($0)","favourites":[{"url":"https://lost.selftest.example/"},{"title":"no url"}]}"# }
            return try? JSONDecoder().decode(BrowsingSession.self, from: Data("""
                {"profiles":[{"id":"\(Profile.defaultID.uuidString)","name":"Default"},\(lost.joined(separator: ","))],"selectedSpaceID":7,\
                "spaces":[{"id":"\(UUID().uuidString)","name":"Work","profileID":"\(work.uuidString)"}]}
                """.utf8))
        }
        let (one, two) = (idless(1), idless(2))
        record(
            "session: a profile that lost its id keeps its favourites, and its space never joins another profile",
            one?.profiles.count == 2 && one?.profiles.last?.id == work && one?.profiles.last?.favourites.count == 1
                && one?.spaces.first?.profileID == work && two?.profiles.count == 4 && two?.spaces.first?.profileID == work,
            "\(one?.profiles.map(\.name) ?? []), then \(two?.profiles.map(\.name) ?? [])")
        record(
            "session: dropped tabs, favourites and ids are counted, so the file is kept aside",
            newer?.droppedRecords == 2 && one?.droppedRecords == 2 && profiled?.droppedRecords == 0,
            "\(newer?.droppedRecords ?? -1) \(one?.droppedRecords ?? -1) \(profiled?.droppedRecords ?? -1)")
        record(
            "session: a profile keeps its spaces through a newer field",
            profiled?.profiles.contains { $0.id == work && $0.name == "Work" && $0.favourites.isEmpty } == true
                && profiled?.spaces.first?.profileID == work,
            "\(profiled?.profiles.count ?? -1) profiles, space in \(profiled?.spaces.first?.profileID?.uuidString ?? "nil")")

        manager.saveNow()
        record("session: file exists on disk", FileManager.default.fileExists(atPath: SessionStore.fileURL.path))

        // schema v2: tabs are records whose ids survive a round trip
        let fixtureSpace = snapshot.spaces.first { space in
            space.tabs.contains { $0.id == fixture.id }
        }
        record(
            "session v2: tabs are records with ids",
            fixtureSpace.map { !$0.tabs.isEmpty && $0.tabs.allSatisfy { !$0.url.isEmpty } } ?? false,
            "\(fixtureSpace?.tabs.count ?? 0) records")
        record(
            "session v2: the ids are the live tabs' ids",
            zip(decoded.spaces, snapshot.spaces).allSatisfy { $0.tabs.map(\.id) == $1.tabs.map(\.id) })
        record(
            "session v2: the selection is stored by id",
            decoded.spaces.first?.selectedTabID == snapshot.spaces.first?.selectedTabID)

        // and the same file still reads on a build that only knows v1
        guard let object = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any],
            let spaceBlobs = object["spaces"] as? [[String: Any]], let blob = spaceBlobs.first
        else {
            record("session v2: v1 mirror is written", false, "session json wasn't an object")
            return
        }
        let pinnedCount = (blob["pinnedURLs"] as? [String])?.count ?? -1
        let todayCount = (blob["todayURLs"] as? [String])?.count ?? -1
        let recordPinned = snapshot.spaces.first?.tabs.filter(\.isPinned).count ?? -2
        let recordToday = snapshot.spaces.first?.tabs.filter { !$0.isPinned }.count ?? -2
        record(
            "session v2: the v1 mirror matches the records",
            pinnedCount == recordPinned && todayCount == recordToday,
            "v1 \(pinnedCount)+\(todayCount) vs v2 \(recordPinned)+\(recordToday)")
        record(
            "session v2: the v1 index still points at the selected tab",
            (blob["selectedIndex"] as? Int).map { index in
                let tabs = snapshot.spaces.first?.tabs ?? []
                // v1 has no empty selection; the mirror writes 0 for one
                guard let selected = snapshot.spaces.first?.selectedTabID else { return index == 0 }
                return tabs.indices.contains(index) && tabs[index].id == selected
            } ?? false)

        // a v1-only file (no `tabs` key) still loads, minting ids as it goes
        let legacy = Data(
            """
            {"version":1,"spaces":[{"id":"\(UUID().uuidString)","name":"Legacy",\
            "icon":"circle.fill","pinnedURLs":["https://a.example/"],\
            "pinnedAnchorURLs":["https://a.example/"],\
            "todayURLs":["https://b.example/","https://c.example/"],\
            "selectedIndex":2}]}
            """.utf8)
        let migrated = try? JSONDecoder().decode(BrowsingSession.self, from: legacy)
        let legacySpace = migrated?.spaces.first
        record(
            "session v2: a v1 file becomes records",
            legacySpace?.tabs.count == 3 && legacySpace?.tabs.first?.isPinned == true,
            "\(legacySpace?.tabs.count ?? -1) records")
        record(
            "session v2: a v1 selectedIndex becomes a selected id",
            legacySpace?.selectedTabID != nil
                && legacySpace?.selectedTabID == legacySpace?.tabs.last?.id)
        record(
            "session v2: migrated ids are distinct",
            Set(legacySpace?.tabs.map(\.id) ?? []).count == (legacySpace?.tabs.count ?? 0))

        await testTabStateStore(manager: manager)
        await testWindows(manager: manager)
        await testScoutWindow(manager: manager)
        await testLinkClicks(manager: manager)
        await testMenuBar(manager: manager)
    }
}
#endif
