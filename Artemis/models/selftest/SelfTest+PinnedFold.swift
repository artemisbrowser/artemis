// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// folding pins hides them all unless the option is on; then only sleeping pins hide, and the order and words follow
    static func testPinnedFold(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let was = defaults.object(forKey: Space.foldKeepsAwakeKey)
        defer { defaults.set(was, forKey: Space.foldKeepsAwakeKey) }
        func pin(_ host: String?) -> BrowserTab {
            guard let host else {
                let tab = BrowserTab()
                tab.isPinned = true
                return tab
            }
            return BrowserTab(restoring: URL(string: "https://\(host).pinnedfold.selftest.example/")!, pinned: true)
        }
        let (open, sleepy, filedOpen, filedSleepy, alone) = (pin(nil), pin("sleepy"), pin(nil), pin("filed"), pin("alone"))
        let sleepers = TabFolder(name: "Sleepers", children: [.tab(alone.id)])
        let holder = TabFolder(name: "Holder", children: [.tab(filedSleepy.id), .tab(filedOpen.id)])
        let space = Space(name: "SelfTest Pinned Fold", icon: "star", profileID: manager.currentProfile.id)
        space.tabs = [open, sleepy, filedOpen, filedSleepy, alone]
        space.folders = [sleepers, holder]
        space.pinnedEntries = [.tab(sleepy.id), .folder(sleepers.id), .tab(open.id), .folder(holder.id)]
        let names = [open.id: "open", sleepy.id: "sleepy", filedOpen.id: "filedOpen", filedSleepy.id: "filedSleepy", alone.id: "alone"]
        func listed(_ rows: [SidebarRow]) -> [String] {
            rows.map {
                switch $0.kind {
                case .folder(let folder): folder.name
                case .tab(let tab): names[tab.id] ?? "?"
                case .group: "group"
                }
            }
        }
        let everyPin = listed(space.rows(in: .pinned))
        let unset = was == nil
        let openWords = (space.foldLabel(keepingAwake: false), space.foldValue(keepingAwake: false))
        space.pinnedCollapsed = true
        let offShown = listed(space.shownPinnedRows(keepingAwake: false)), offCounted = listed(space.visibleRows)
        let offWords = (space.foldLabel(keepingAwake: false), space.foldValue(keepingAwake: false))
        record(
            "pinned fold: off as it starts, folding hides every pin, ⌘1–8 count none, and the control reads as before",
            unset && everyPin.count == 7 && offShown.isEmpty && offCounted.isEmpty
                && openWords == ("Hide Pinned Tabs", "") && offWords == ("Show Pinned Tabs", "pinned tabs hidden"),
            "unset \(unset), pins \(everyPin), shown \(offShown), counted \(offCounted), words \(openWords) \(offWords)")
        defaults.set(true, forKey: Space.foldKeepsAwakeKey)
        let onShown = listed(space.shownPinnedRows(keepingAwake: true)), onCounted = listed(space.visibleRows)
        let onWords = (space.foldLabel(keepingAwake: true), space.foldValue(keepingAwake: true))
        space.pinnedCollapsed = false
        let unfolded = listed(space.shownPinnedRows(keepingAwake: true))
        record(
            "pinned fold: on, folding hides only sleeping pins and keeps the folders holding awake ones, ⌘1–8 count those, and the control says so",
            onShown == ["open", "Holder", "filedOpen"] && onCounted == onShown && unfolded == everyPin
                && onWords == ("Show Sleeping Pinned Tabs", "sleeping pinned tabs hidden"),
            "shown \(onShown), counted \(onCounted), unfolded \(unfolded.count), words \(onWords)")
    }
}
#endif
