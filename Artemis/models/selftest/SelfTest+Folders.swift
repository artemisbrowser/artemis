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
    static func testFolders(manager: TabManager) {
        let space = manager.currentSpace
        let before = space.tabs.map(\.id)
        func make(_ name: String) -> BrowserTab {
            let tab = BrowserTab(
                restoring: URL(string: "https://selftest.example.com/folder/\(name)")!, pinned: false)
            space.tabs.append(tab)
            space.normalizeTree()
            return tab
        }
        func cleanup() {
            space.tabs.removeAll { !before.contains($0.id) }
            space.folders.removeAll()
            space.pinnedEntries.removeAll { if case .folder = $0 { true } else { false } }
            space.todayEntries.removeAll { if case .folder = $0 { true } else { false } }
            space.normalizeTree()
        }
        defer { cleanup() }

        let a = make("a")
        let b = make("b")
        var c = make("c")

        // an empty folder is a place you made — it exists with nothing in it
        guard let folder = manager.newFolder(named: "Work") else {
            record("folders: a folder can be made", false)
            return
        }
        record("folders: an empty folder exists", space.folders.contains { $0.id == folder.id })
        record(
            "folders: an empty folder draws a row",
            space.rows(in: .today).contains { $0.id == "folder-\(folder.id)" })

        manager.moveTab(a, to: .folder(folder.id), at: 0)
        manager.moveTab(b, to: .folder(folder.id), at: 1)
        record("folders: tabs file inside", space.tabIDs(under: .folder(folder.id)) == [a.id, b.id])
        record("folders: a filed tab knows its parent", space.isFoldered(a.id))

        // the flat array is exactly the tree's flatten, which is what lets every
        // consumer that reads `space.tabs` in order keep working
        func flatten(_ list: [SidebarEntry], into out: inout [BrowserTab.ID]) {
            for entry in list {
                switch entry {
                case .tab(let id): out.append(id)
                case .folder(let id):
                    if let nested = space.folder(id) { flatten(nested.children, into: &out) }
                }
            }
        }
        var expected: [BrowserTab.ID] = []
        flatten(space.pinnedEntries, into: &expected)
        flatten(space.todayEntries, into: &expected)
        record("folders: tabs order follows the tree", space.tabs.map(\.id) == expected)
        record(
            "folders: an expanded folder shows its children",
            space.visibleRows.flatMap { $0.tabs.map(\.id) }.contains(a.id))

        // collapsing hides the rows without touching membership
        manager.setExpanded(folder, false)
        let collapsed = space.visibleRows.flatMap { $0.tabs.map(\.id) }
        record("folders: a collapsed folder hides its children", !collapsed.contains(a.id))
        record("folders: a collapsed folder keeps its tabs", space.tabs.contains { $0.id == a.id })
        record(
            "folders: shift-click can't reach into a folded folder",
            !space.visibleRows.flatMap(\.tabs).contains { $0.id == a.id })
        manager.setExpanded(folder, true)

        // a folded pinned section keeps the awake pins and hides the asleep ones
        let wasPinnedCollapsed = space.pinnedCollapsed
        let awakePin = BrowserTab()
        awakePin.isPinned = true
        awakePin.pinnedURL = URL(string: "https://selftest.example.com/folder/awake")!
        awakePin.load(awakePin.pinnedURL!)
        let dormantPin = BrowserTab(
            restoring: URL(string: "https://selftest.example.com/folder/dormant")!, pinned: true)
        space.tabs.append(awakePin)
        space.tabs.append(dormantPin)
        space.normalizeTree()
        manager.setPinnedCollapsed(space, true)
        let foldedPins = space.visibleRows.flatMap { $0.tabs.map(\.id) }
        record(
            "folders: a folded pinned section keeps awake pins and hides asleep ones",
            !awakePin.isAsleep && dormantPin.isAsleep
                && foldedPins.contains(awakePin.id) && !foldedPins.contains(dormantPin.id),
            "awake asleep=\(awakePin.isAsleep), dormant asleep=\(dormantPin.isAsleep)")
        manager.setPinnedCollapsed(space, false)
        let unfoldedPins = space.visibleRows.flatMap { $0.tabs.map(\.id) }
        record(
            "folders: unfolding the pinned section brings the asleep pins back",
            unfoldedPins.contains(awakePin.id) && unfoldedPins.contains(dormantPin.id))
        manager.setPinnedCollapsed(space, wasPinnedCollapsed)

        // nesting, and the one move that would make a cycle
        guard let inner = manager.newFolder(named: "Deep", in: .folder(folder.id), at: 0) else {
            record("folders: a folder nests in a folder", false)
            return
        }
        record("folders: a folder nests in a folder", space.parent(of: .folder(inner.id)) == .folder(folder.id))
        manager.moveFolder(folder, to: .folder(inner.id), at: 0)
        record(
            "folders: a folder can't be dropped inside itself",
            space.parent(of: .folder(folder.id)) == .section(.today))

        // nesting stops at the cap, and it stops by refusing rather than by
        // creating a folder the repair pass then deletes
        var deepest = inner
        for level in 0 ..< Space.maxFolderDepth + 2 {
            guard let next = manager.newFolder(named: "L\(level)", in: .folder(deepest.id), at: 0)
            else { break }
            deepest = next
        }
        record(
            "folders: nesting stops at the cap",
            space.depth(of: .folder(deepest.id)) <= Space.maxFolderDepth
                && manager.newFolder(named: "over", in: .folder(deepest.id), at: 0) == nil)
        record(
            "folders: nothing made at the cap is silently deleted",
            space.folders.allSatisfy { f in space.parent(of: .folder(f.id)) != nil })

        // the sweeps leave filed tabs alone
        manager.clearTodayTabs()
        record("folders: ⌘⇧K spares a filed tab", space.tabs.contains { $0.id == a.id })
        c = make("c")  // the sweep closed the loose one

        // repair: an entry naming a tab that has gone, and a tab the tree has
        // never heard of, both resolve without ever losing a tab
        space.todayEntries.append(.tab(UUID()))
        let orphan = BrowserTab(
            restoring: URL(string: "https://selftest.example.com/folder/orphan")!, pinned: false)
        space.tabs.append(orphan)
        space.normalizeTree()
        record(
            "folders: a dangling entry is dropped",
            space.todayEntries.allSatisfy { entry in
                if case .tab(let id) = entry { return space.tabs.contains { $0.id == id } }
                return true
            })
        record("folders: an unknown tab is adopted, never dropped", space.tabs.contains { $0.id == orphan.id })

        // a duplicated entry collapses rather than doubling the row
        space.todayEntries.append(.tab(orphan.id))
        space.normalizeTree()
        record(
            "folders: a duplicated entry collapses",
            space.tabs.filter { $0.id == orphan.id }.count == 1
                && space.visibleRows.filter { $0.id == "tab-\(orphan.id)" }.count == 1)

        // ungroup lifts the children into the folder's own slot
        guard let ungrouped = manager.newFolder(named: "Temp") else {
            record("folders: ungroup", false)
            return
        }
        manager.moveTab(c, to: .folder(ungrouped.id), at: 0)
        manager.ungroup(ungrouped)
        record("folders: ungroup removes the folder", !space.folders.contains { $0.id == ungrouped.id })
        record("folders: ungroup keeps the tabs", space.tabs.contains { $0.id == c.id })
        record("folders: ungrouped tabs come out loose", !space.isFoldered(c.id))

        // a split takes its members into the anchor's folder, so tabs merge
        // whether or not they are filed together
        let loose = make("loose")
        manager.createSplit([loose, a], anchor: a)
        record(
            "folders: a tab merges into a split across a folder boundary",
            space.parent(of: .tab(loose.id)) == .folder(folder.id))
        record(
            "folders: the merged split draws as one row inside the folder",
            space.rows(in: .today).contains { row in
                if case .group(_, let members) = row.kind {
                    return members.contains { $0.id == loose.id } && row.container == .folder(folder.id)
                }
                return false
            })
        if let split = space.splitGroup(containing: loose.id) { manager.dissolveSplit(split) }

        // closing a folder closes what's in it, and one undo brings back the
        // whole shape — the tabs, and the folders that held nothing
        guard let doomed = manager.newFolder(named: "Doomed"),
            let hollow = manager.newFolder(named: "Hollow", in: .folder(doomed.id), at: 0)
        else {
            record("folders: close folder", false)
            return
        }
        let inside = make("inside")
        manager.moveTab(inside, to: .folder(doomed.id), at: 1)
        manager.moveTab(make("first"), to: .folder(doomed.id), at: 0)
        manager.closeFolder(doomed)
        record("folders: closing a folder deletes it", !space.folders.contains { $0.id == doomed.id })
        record("folders: closing a folder takes its nested folders", !space.folders.contains { $0.id == hollow.id })
        record("folders: closing a folder closes its tabs", !space.tabs.contains { $0.id == inside.id })
        manager.reopenLastClosedTab()
        record(
            "folders: undo brings the folder back too",
            space.folders.contains { $0.id == doomed.id })
        record(
            "folders: undo brings back an empty nested folder",
            space.parent(of: .folder(hollow.id)) == .folder(doomed.id))
        record(
            "folders: the reopened tabs land back inside it",
            space.tabIDs(under: .folder(doomed.id)).count == 2)
        let shape = space.entries(in: .folder(doomed.id)).map { entry -> String in
            switch entry {
            case .folder(let id): id == hollow.id ? "hollow" : "folder"
            case .tab(let id): space.tabs.first { $0.id == id }?.lastAttemptedURL?.lastPathComponent ?? "?"
            }
        }
        record(
            "folders: and each on its own side of the nested folder",
            shape == ["first", "hollow", "inside"], shape.joined(separator: " "))

        // a folder deleted with nothing in it still has an undo
        guard let vacant = manager.newFolder(named: "Vacant") else {
            record("folders: an empty folder can be deleted", false)
            return
        }
        manager.closeFolder(vacant)
        record("folders: an empty folder can be deleted", !space.folders.contains { $0.id == vacant.id })
        // the menu item keys off this, and an empty folder puts nothing on the
        // tab stack for it to read
        record("folders: ⇧⌘T offers the folder back", manager.reopensFolderNext)
        manager.reopenLastClosedTab()
        record("folders: ⇧⌘T undoes deleting an empty folder", space.folders.contains { $0.id == vacant.id })

        // a folder made in the pinned section pins what goes into it
        guard let pinnedFolder = manager.newFolder(named: "Pinned Folder", in: .section(.pinned), at: 0)
        else {
            record("folders: a folder can be made in the pinned section", false)
            return
        }
        manager.moveTab(c, to: .folder(pinnedFolder.id), at: 0)
        record(
            "folders: a folder can be made in the pinned section",
            space.section(of: .folder(pinnedFolder.id)) == .pinned)
        record("folders: a tab filed in a pinned folder is pinned", c.isPinned)
        record("folders: and it is anchored, so deviation still works", c.pinnedURL != nil)

        // persistence: the tree survives a round trip, empty folders included
        guard let empty = manager.newFolder(named: "Empty") else {
            record("folders: an empty folder persists", false)
            return
        }
        guard let blob = try? JSONEncoder().encode(manager.sessionSnapshot()),
            let back = try? JSONDecoder().decode(BrowsingSession.self, from: blob),
            let restored = back.spaces.first(where: { $0.id == space.id })
        else {
            record("folders: session round trip", false, "encode/decode failed")
            return
        }
        func find(_ id: UUID, in list: [EntryData]) -> EntryData? {
            for node in list {
                if node.id == id { return node }
                if let hit = find(id, in: node.children ?? []) { return hit }
            }
            return nil
        }
        record("folders: an empty folder persists", find(empty.id, in: restored.todayEntries) != nil)
        record(
            "folders: the folder's name and fold state persist",
            find(folder.id, in: restored.todayEntries)?.name == "Work"
                && find(folder.id, in: restored.todayEntries)?.expanded == true)
        record(
            "folders: nesting persists",
            find(folder.id, in: restored.todayEntries)?.children?.contains { $0.id == inner.id } ?? false)

        // a tree that won't decode costs the folders, never the session
        guard var object = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
            var spaces = object["spaces"] as? [[String: Any]], !spaces.isEmpty
        else {
            record("folders: a corrupt tree is survivable", false, "could not rewrite the blob")
            return
        }
        let slot = spaces.firstIndex { ($0["id"] as? String) == space.id.uuidString } ?? 0
        spaces[slot]["todayEntries"] = "not a tree at all"
        object["spaces"] = spaces
        let corrupted = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        let salvaged = (try? JSONDecoder().decode(BrowsingSession.self, from: corrupted))?
            .spaces.first { $0.id == space.id }
        record(
            "folders: a corrupt tree costs the folders, not the session",
            salvaged?.tabs.isEmpty == false && salvaged?.todayEntries.isEmpty == true)
    }

    // MARK: - Space routing
}
#endif
