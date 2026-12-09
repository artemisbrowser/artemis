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
    /// Moving in from Arc. The sidebar file is parsed from bytes the test writes
    /// itself; this Mac's real Arc folder is read too, when it has one.
    static func testArcImport(manager: TabManager) async {
        let json = """
            {"sidebar": {"containers": [{"global": {}}, {
              "spaces": ["S1", {
                "title": "Work",
                "profile": {"default": true},
                "newContainerIDs": [{"pinned": {}}, "P1", {"unpinned": {"_0": {"shared": {}}}}, "U1"],
                "customInfo": {
                  "iconType": {"icon": "terminal"},
                  "windowTheme": {"background": {"single": {"_0": {"style": {"color": {"_0":
                    {"blendedGradient": {"_0": {
                      "baseColors": [
                        {"red": 0.2, "green": 0.4, "blue": 0.9, "alpha": 1},
                        {"red": 0.9, "green": 0.2, "blue": 0.3, "alpha": 1}],
                      "modifiers": {"noiseFactor": 0.5}}}}}}}}}}}
              }, "S2", {
                "title": "Side",
                "profile": {"custom": {"_0": {"directoryBasename": "Profile 1", "machineID": "M1"}}},
                "newContainerIDs": [{"pinned": {}}, "P2", {"unpinned": {"_0": {"shared": {}}}}, "U2"]
              }],
              "items": [
                "P1", {"id": "P1", "childrenIds": ["T1", "F1", "SV1"], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"spaceItems": {"_0": "S1"}}}}},
                "U1", {"id": "U1", "childrenIds": ["T5"], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"spaceItems": {"_0": "S1"}}}}},
                "P2", {"id": "P2", "childrenIds": ["T7"], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"spaceItems": {"_0": "S2"}}}}},
                "U2", {"id": "U2", "childrenIds": [], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"spaceItems": {"_0": "S2"}}}}},
                "TA", {"id": "TA", "childrenIds": ["T6"], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"topApps": {"_0": {"default": true}}}}}},
                "TB", {"id": "TB", "childrenIds": ["T8"], "parentID": null,
                       "data": {"itemContainer": {"containerType": {"topApps": {"_0":
                         {"custom": {"_0": {"directoryBasename": "Profile 1", "machineID": "M1"}}}}}}}},
                "T1", {"id": "T1", "title": "Renamed", "childrenIds": [],
                       "data": {"tab": {"savedURL": "https://one.example/", "savedTitle": "One"}}},
                "F1", {"id": "F1", "title": "Reading", "childrenIds": ["T2"],
                       "data": {"list": {}}},
                "T2", {"id": "T2", "title": null, "childrenIds": [],
                       "data": {"tab": {"savedURL": "https://two.example/", "savedTitle": "Two"}}},
                "SV1", {"id": "SV1", "title": null, "childrenIds": ["T3", "T4"],
                        "data": {"splitView": {"layoutOrientation": "vertical"}}},
                "T3", {"id": "T3", "childrenIds": [], "data": {"tab": {"savedURL": "https://three.example/"}}},
                "T4", {"id": "T4", "childrenIds": [], "data": {"tab": {"savedURL": "https://four.example/"}}},
                "T5", {"id": "T5", "childrenIds": [], "data": {"tab": {"savedURL": "https://five.example/"}}},
                "T6", {"id": "T6", "title": "Six Named", "childrenIds": [],
                       "data": {"tab": {"savedURL": "https://six.example/"}}},
                "T7", {"id": "T7", "childrenIds": [], "data": {"tab": {"savedURL": "https://seven.example/"}}},
                "T8", {"id": "T8", "childrenIds": [], "data": {"tab": {"savedURL": "https://eight.example/"}}},
                "X1", {"id": "X1", "childrenIds": [], "data": {"tab": {"savedURL": "javascript:alert(1)"}}}
              ]}]}}
            """
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "arcimport-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        /// a folder holding this sidebar, read the way the import sheet reads Arc's own
        func arc(_ sidebar: String, archive: String? = nil) -> ImportedBrowser? {
            let folder = root.appending(path: UUID().uuidString)
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(sidebar.utf8).write(to: folder.appending(path: "StorableSidebar.json"))
            if let archive { try? Data(archive.utf8).write(to: folder.appending(path: "StorableArchiveItems.json")) }
            return ArcImport.read(root: folder)
        }
        /// everything, with Arc's default profile into this one and the rest into their own
        func haul(_ browser: ImportedBrowser) -> ImportHaul {
            ImportBuilder.haul(
                browser,
                into: Dictionary(
                    uniqueKeysWithValues: browser.profiles.map { ($0.id, $0.isDefault ? Profile.defaultID : $0.id) }),
                taking: Set(ImportCategory.allCases), names: Set(manager.profiles.map(\.name)))
        }
        // an archived tab names its space by Arc id, and goes to that space's profile
        let archive = """
            {"items": ["A1", {"sidebarItem": {"title": "Old", "data": {"tab": {"savedURL": "https://archived.example/"}}},
                              "archivedAt": 700000000, "source": {"space": {"_0": "S2"}}}]}
            """
        guard let parsed = arc(json, archive: archive), let space = haul(parsed).spaces.first else {
            record("arc: a sidebar file parses", false, "reader returned nothing")
            return
        }
        let built = haul(parsed)
        record("arc: a sidebar file parses", true)
        record(
            "arc: a space keeps its name and icon",
            space.name == "Work" && space.icon == "terminal.fill",
            "\(space.name) / \(space.icon)")
        record(
            "arc: a space keeps its gradient",
            space.appearance.fill == .gradient && space.appearance.colors.count == 2
                && space.appearance.grain == 0.5,
            "\(space.appearance.fill) \(space.appearance.colors.count) colours")
        record(
            "arc: pinned and unpinned land in their own sections",
            space.tabs.filter(\.isPinned).count == 4 && space.tabs.filter { !$0.isPinned }.count == 1,
            "\(space.tabs.count) tabs")
        record(
            "arc: a list becomes a folder holding its tabs",
            space.pinnedEntries.contains {
                $0.kind == "folder" && $0.name == "Reading" && $0.children?.count == 1
            },
            space.pinnedEntries.map(\.kind).joined(separator: ","))
        record(
            "arc: a split view comes across as one group",
            space.splitGroups.count == 1 && space.splitGroups.first?.tabIDs.count == 2
                && space.splitGroups.first?.orientation == .rows,
            "\(space.splitGroups.count) groups")
        let favourites = parsed.profiles.flatMap { profile in profile.favourites.map { "\(profile.key) \($0.url)" } }
        record(
            "arc: each Arc profile's top apps become that profile's favourites, in order",
            favourites == ["Default https://six.example/", "Profile 1 https://eight.example/"],
            favourites.joined(separator: ", "))
        let renamedRecord = space.tabs.first { $0.url == "https://one.example/" }
        let plainRecord = space.tabs.first { $0.url == "https://two.example/" }
        record(
            "arc: a renamed tab keeps its name on its record, a plain one keeps its title",
            renamedRecord?.name == "Renamed" && plainRecord != nil && plainRecord?.name == nil
                && built.titles["https://two.example/"] == "Two"
                && parsed.profiles.first?.favourites.first?.name == "Six Named",
            "\(renamedRecord?.name ?? "nil") / \(plainRecord?.name ?? "nil"), \(built.titles.count) titles")
        record(
            "arc: non-page urls are left behind",
            !built.spaces.contains { $0.tabs.contains { $0.url.hasPrefix("javascript:") } })
        // a damaged file: a folder listed under itself and its parent, an emoji code no scalar has
        let looped = arc(
            """
            {"sidebar": {"containers": [{
              "spaces": ["S1", {"title": "Loop", "customInfo": {"iconType": {"emoji": -1}},
                                "newContainerIDs": [{"pinned": {}}, "P1"]}],
              "items": [
                "P1", {"id": "P1", "childrenIds": ["F1"], "data": {"itemContainer": {}}},
                "F1", {"id": "F1", "childrenIds": ["T1", "F1", "P1"], "data": {"list": {}}},
                "T1", {"id": "T1", "childrenIds": [], "data": {"tab": {"savedURL": "https://one.example/"}}}
              ]}]}}
            """).map(haul)?.spaces.first
        let loopedRows = looped?.pinnedEntries ?? []
        record(
            "arc: a sidebar that loops back on itself still parses, each tab and folder once",
            looped?.tabs.count == 1 && looped?.icon == "square.stack"
                && loopedRows.count == 1 && loopedRows.first?.kind == "folder"
                && loopedRows.first?.children?.count == 1,
            "\(looped?.tabs.count ?? -1) tabs, \(loopedRows.first?.children?.count ?? -1) rows in the folder")
        let again = arc(json).map(haul)
        record(
            "arc: reading the same sidebar again names the same spaces and profiles",
            built.profiles.count == 1 && again?.spaces.map(\.id) == built.spaces.map(\.id)
                && again?.profiles.map(\.id) == built.profiles.map(\.id),
            "\(built.profiles.count) profiles")

        // and the move itself: spaces in, nothing loaded
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let spacesBefore = manager.spaces.count
        let moved = manager.importBrowser(built)
        let landed = moved.spaces.first
        let side = built.profiles.first.flatMap { manager.core.profile($0.id) }
        defer {
            for space in manager.spaces where built.spaces.contains(where: { $0.id == space.id }) {
                manager.deleteSpace(space)
            }
            if let side { manager.deleteProfile(side) }
            for tab in manager.essentials
            where (tab.url ?? tab.pendingURL)?.host() == "six.example" {
                manager.removeEssential(tab)
            }
            manager.core.defaultProfile.archive.forget { $0.url.host() == "archived.example" }
        }
        record("arc: it lands you in the space it moved", landed?.name == "Work")
        record(
            "arc: the spaces arrive beside the ones already here",
            manager.spaces.count == spacesBefore + 2,
            "\(manager.spaces.count) vs \(spacesBefore + 2)")
        record(
            "arc: a space on another Arc profile lands in that profile",
            side != nil && manager.spaces.first { $0.id == built.spaces.last?.id }?.profileID == side?.id)
        func hosts(_ profile: Profile?) -> [String?] {
            profile?.essentials.map { ($0.url ?? $0.pendingURL)?.host() } ?? []
        }
        record(
            "arc: a favourite lands in its own profile",
            hosts(side) == ["eight.example"] && !hosts(manager.core.defaultProfile).contains("eight.example"),
            hosts(side).map { $0 ?? "nil" }.joined(separator: ","))
        record(
            "arc: an archived tab goes to the profile of the space it left",
            side?.archive.entries.contains { $0.url.host() == "archived.example" && $0.spaceName == "Side" } == true
                && !manager.core.defaultProfile.archive.entries.contains { $0.url.host() == "archived.example" })
        let profilesBefore = manager.profiles.count
        let remade = manager.importBrowser(built)
        record(
            "arc: importing again adds no space, profile or favourite",
            remade.spaces.isEmpty && manager.spaces.count == spacesBefore + 2 && manager.profiles.count == profilesBefore
                && hosts(side).count == 1
                && hosts(manager.core.defaultProfile).filter { $0 == "six.example" }.count == 1,
            "\(manager.spaces.count - spacesBefore) spaces, \(manager.profiles.count - profilesBefore) profiles")
        record(
            "arc: the summary counts the archived tabs that landed, none on a re-run",
            moved.archived == 1 && remade.archived == 0, "\(moved.archived), then \(remade.archived)")
        record(
            "arc: the folder survives the move",
            landed?.folders.first?.name == "Reading" && landed?.folders.first?.children.count == 1,
            landed?.folders.map(\.name).joined(separator: ",") ?? "none")
        record(
            "arc: the split rebuilds with both panes",
            landed?.splitGroups.first?.leafCount == 2,
            "\(landed?.splitGroups.count ?? 0) groups")
        record(
            "arc: the favourite arrives",
            manager.essentials.contains { ($0.url ?? $0.pendingURL)?.host() == "six.example" })
        // everything but the page you land on stays lazy
        let dormant: [BrowserTab] = (landed?.tabs ?? []).filter { $0.id != landed?.selectedTabID }
        record(
            "arc: nothing loads but the page you land on",
            !dormant.isEmpty && dormant.allSatisfy { $0.pendingURL != nil },
            "\(dormant.filter { $0.pendingURL != nil }.count)/\(dormant.count) still lazy")
        let renamed = landed?.tabs.first { $0.pinnedURL?.host() == "one.example" }
        let favourite = manager.essentials.first { ($0.url ?? $0.pendingURL)?.host() == "six.example" }
        record(
            "arc: a renamed tab and favourite keep the names you gave them, as their own",
            renamed?.customName == "Renamed" && renamed?.displayTitle == "Renamed"
                && favourite?.customName == "Six Named",
            "\(renamed?.displayTitle ?? "nothing") / \(favourite?.customName ?? "nothing")")
        let titled = landed?.tabs.first { ($0.url ?? $0.pendingURL)?.host() == "two.example" }
        record(
            "arc: a tab shows the title Arc had until it loads", titled?.title == "Two",
            titled?.title ?? "nothing")
        // last: the page you land on starts loading while this waits
        if let favourite { await navigate(favourite, to: URL(string: "https://six.example/thread")!) }
        _ = manager.importBrowser(built)
        let sixes = manager.core.defaultProfile.essentials.filter { $0.pinnedURL?.host() == "six.example" }
        record(
            "arc: importing again while a favourite is off its home adds no second copy",
            favourite?.isOffPinnedURL == true && sixes.count == 1,
            "\(sixes.count) copies, at \(favourite?.url?.absoluteString ?? "nil")")
        favourite?.pinnedURL = URL(string: "https://six.example/thread")
        if let favourite { await navigate(favourite, to: URL(string: "https://six.example/")!) }
        _ = manager.importBrowser(built)
        let homedElsewhere = manager.core.defaultProfile.essentials.filter { $0.pinnedURL?.host() == "six.example" }
        record(
            "arc: importing again while a favourite sits on Arc's page, its home elsewhere, adds no second copy",
            favourite?.isOffPinnedURL == true && homedElsewhere.count == 1,
            "\(homedElsewhere.count) copies, home \(favourite?.pinnedURL?.absoluteString ?? "nil")")

        // the real thing, when this Mac has it
        guard ArcImport.isReadable() else { return }
        guard let real = ArcImport.read(root: ArcImport.dataDirectory) else {
            record("arc: this Mac's own Arc data reads", false, "nothing came back")
            return
        }
        let spaces = real.profiles.flatMap(\.spaces)
        record(
            "arc: this Mac's own Arc data reads", !spaces.isEmpty,
            "\(real.profiles.count) profiles, \(spaces.count) spaces, "
                + "\(real.profiles.reduce(0) { $0 + $1.archive.count }) archived")
    }
}
#endif
