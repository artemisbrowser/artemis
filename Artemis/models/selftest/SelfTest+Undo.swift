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
    static func testUndo(manager: TabManager) async {
        let undo = manager.undo
        let previousSpace = manager.currentSpace
        let scratch = manager.createSpace(
            name: "SelfTest Undo", icon: "arrow.uturn.backward", appearance: SpacePreset.all[2].appearance,
            profileID: manager.currentProfile.id)
        let scratchID = scratch.id
        manager.isCommandBarVisible = false
        await turn()
        var space: Space { manager.spaces.first { $0.id == scratchID } ?? manager.currentSpace }
        var made: [BrowserTab.ID] = []
        defer {
            for id in made {
                if let tab = manager.currentProfile.essentials.first(where: { $0.id == id }) { manager.removeEssential(tab) }
            }
            if let left = manager.spaces.first(where: { $0.id == scratchID }) { manager.deleteSpace(left) }
            manager.closedTabs.removeAll { made.contains($0.id) }
            undo.removeAllActions()
            manager.selectSpace(previousSpace)
        }
        func make(_ name: String) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://undo-\(name).selftest.example/")!, pinned: false)
            manager.wire(tab)
            space.tabs.append(tab)
            space.normalizeTree()
            made.append(tab.id)
            return tab
        }
        func has(_ tab: BrowserTab) -> Bool { space.tabs.contains { $0.id == tab.id } }
        func order() -> [BrowserTab.ID] { space.tabs.map(\.id) }
        undo.removeAllActions()

        // routing
        guard let window = mainWindow(), let windowManager = BrowserWindows.shared.manager(for: window) else {
            return record("undo: a browser window to test in", false)
        }
        window.makeFirstResponder(nil)
        record(
            "undo: the sidebar reaches the window's stack",
            UndoRoute.stack(in: window) === windowManager.undo)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        record("undo: a focused text field keeps its own undo", UndoRoute.stack(in: window) == nil)
        let inspector = WKWebView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        window.contentView?.addSubview(inspector)
        window.makeFirstResponder(inspector)
        record("undo: the inspector's web view counts as editing", UndoRoute.stack(in: window) == nil)
        window.makeFirstResponder(nil)
        inspector.removeFromSuperview()
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        let unregistered = UndoRoute.stack(in: other) == nil
        let scout = TabManager(kind: .scout)
        BrowserWindows.shared.register(scout, for: other)
        record(
            "undo: Scout and an unregistered window never reach a browser stack",
            unregistered && UndoRoute.stack(in: other) == nil)
        other.close()
        let popover = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless], backing: .buffered, defer: true)
        popover.isReleasedWhenClosed = false
        popover.alphaValue = 0
        window.addChildWindow(popover, ordered: .above)
        record("undo: a popover off a browser window reaches its stack", UndoRoute.stack(in: popover) === windowManager.undo)
        window.removeChildWindow(popover)
        popover.close()

        // a page editing keeps ⌘Z, and one that handles it itself keeps it too
        let page = manager.newTab(url: nil, select: true)
        made.append(page.id)
        await load(
            page,
            html: """
                <html><title>Undo Page</title><body><textarea id=t></textarea><button id=b>b</button>
                <script>var handled = 0; document.addEventListener('keydown', function(e) {
                  if (e.metaKey && e.key === 'z' && document.activeElement.id === 'b') { e.preventDefault(); handled++; }
                });</script></body></html>
                """)
        await settle { page.webView.window === window }
        window.makeFirstResponder(page.webView)
        func commandZ() {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)
            else { return }
            NSApp.sendEvent(event)
        }
        if window.isKeyWindow {
            _ = try? await page.webView.evaluateJavaScript("document.getElementById('t').focus(); 0")
            await settle { page.isEditingText }
            record(
                "undo: a focused textarea keeps ⌘Z",
                page.isEditingText && UndoRoute.stack(in: window) == nil)
            manager.rename(page, to: "Undo Probe")
            await turn()
            _ = try? await page.webView.evaluateJavaScript("document.execCommand('insertText', false, 'typed'); 0")
            await turn()
            commandZ()
            await settle { (try? await page.webView.evaluateJavaScript("document.getElementById('t').value")) as? String == "" }
            let value = (try? await page.webView.evaluateJavaScript("document.getElementById('t').value")) as? String
            record(
                "undo: ⌘Z in a page's textarea undoes its typing", value == "" && page.customName == "Undo Probe",
                value ?? "?")
            _ = try? await page.webView.evaluateJavaScript("document.getElementById('b').focus(); 0")
            await settle { !page.isEditingText }
            record(
                "undo: once it blurs, ⌘Z reaches the browser stack",
                UndoRoute.stack(in: window) === windowManager.undo)
            commandZ()
            await settle { (try? await page.webView.evaluateJavaScript("handled")) as? Int == 1 }
            let handled = (try? await page.webView.evaluateJavaScript("handled")) as? Int
            record(
                "undo: a page that handles ⌘Z keeps it", handled == 1 && page.customName == "Undo Probe",
                "\(handled ?? -1) handled")
        } else {
            note("the window isn't key: the page's ⌘Z records are skipped")
        }
        window.makeFirstResponder(nil)
        undo.removeAllActions()

        // acts a main-queue turn apart, no event between: one ⌘Z each, each at its own time
        await turn()
        let early = make("early"), late = make("late")
        manager.close(early)
        await Task.yield()
        let earlyAt = (undo as? BrowserUndo)?.undoAt
        manager.close(late)
        await Task.yield()
        let lateAt = (undo as? BrowserUndo)?.undoAt
        undo.undo()
        let lateAlone = has(late) && !has(early)
        undo.undo()
        let bothBack = has(early) && has(late)
        undo.redo()
        let earlyFirst = !has(early) && has(late)
        undo.redo()
        record(
            "undo: acts a turn apart with no event between are one ⌘Z each, and redo in order",
            lateAlone && bothBack && earlyFirst && !has(late) && (earlyAt ?? .infinity) < (lateAt ?? -1),
            "late alone \(lateAlone), both back \(bothBack), early redone first \(earlyFirst), at \(earlyAt ?? -1) \(lateAt ?? -1)")
        undo.removeAllActions()

        // events queued back to back: one ⌘Z each, with no main-queue turn between them
        let one = make("burst0"), two = make("burst1")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            if event.subtype.rawValue == 77, let tab = [one, two].first(where: has) { manager.close(tab) }
            return event
        }
        for _ in 0..<2 {
            if let event = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, subtype: 77, data1: 0, data2: 0)
            {
                NSApp.postEvent(event, atStart: false)
            }
        }
        await settle { !has(one) && !has(two) }
        monitor.map(NSEvent.removeMonitor)
        await turn()
        undo.undo()
        let twoAlone = has(two) && !has(one)
        undo.undo()
        record(
            "undo: two events queued back to back are one ⌘Z each", twoAlone && has(one),
            "second alone \(twoAlone), first back \(has(one))")
        undo.removeAllActions()

        // a close comes back where it was; redo closes it again
        let a = make("a"), b = make("b"), c = make("c")
        let slot = order().firstIndex(of: b.id)
        manager.close(b)
        await turn()
        record("undo: the menu names the close", undo.undoActionName == "Close Tab", undo.undoActionName)
        if window.isKeyWindow {
            UndoRoute.shared.refresh()
            await settle { UndoRoute.shared.undoTitle == "Undo Close Tab" }
            window.makeFirstResponder(field)
            await settle { UndoRoute.shared.undoTitle != "Undo Close Tab" }
            let inField = UndoRoute.shared.undoTitle
            window.makeFirstResponder(nil)
            await settle { UndoRoute.shared.undoTitle == "Undo Close Tab" }
            record(
                "undo: the menu title follows focus", inField != "Undo Close Tab" && UndoRoute.shared.undoTitle == "Undo Close Tab",
                inField)
        }
        field.removeFromSuperview()
        undo.undo()
        await turn()
        record(
            "undo: a closed tab returns to its space and slot", order().firstIndex(of: b.id) == slot,
            "\(order().firstIndex(of: b.id) ?? -1) vs \(slot ?? -1)")
        record("undo: and leaves the closed stack", !manager.closedTabs.contains { $0.id == b.id })
        undo.redo()
        await turn()
        record("undo: redo closes it again", !has(b) && manager.closedTabs.first?.id == b.id)
        manager.reopenLastClosedTab()
        await turn()
        record(
            "undo: ⇧⌘T takes the close's ⌘Z with it", has(b) && undo.undoActionName == "Reopen Closed Tab",
            undo.undoActionName)
        undo.undo()
        await turn()
        record("undo: ⌘Z after ⇧⌘T closes the tab again", !has(b))
        undo.redo()
        await turn()

        // a move into a locked space comes back out only past its lock
        let vault = manager.createSpace(
            name: "SelfTest Vault", icon: "lock", appearance: SpacePreset.all[1].appearance,
            profileID: manager.currentProfile.id)
        manager.isCommandBarVisible = false
        manager.selectSpace(space)
        // its own event, so the New Space undo isn't grouped with the move
        await turn()
        undo.removeAllActions()
        let check = OwnerUnlock.check
        var asked = 0
        for (passes, label) in [(false, "a refused unlock leaves it there"), (true, "an unlock lets it out")] {
            let kept = make("vault-\(passes)")
            manager.moveTab(kept, toSpace: vault)
            vault.requiresUnlock = true
            OwnerUnlock.check = { _ in asked += 1; return passes }
            undo.undo()
            await settle { asked > 0 && has(kept) == passes }
            try? await Task.sleep(for: .milliseconds(200))
            record(
                "undo: a tab moved into a locked space, \(label)",
                asked == 1 && has(kept) == passes && vault.tabs.contains { $0.id == kept.id } != passes,
                "asked \(asked), back \(has(kept))")
            asked = 0
        }
        OwnerUnlock.check = check
        vault.requiresUnlock = false
        manager.deleteSpace(vault)
        undo.removeAllActions()
        manager.selectSpace(space)

        // bulk closes are one undo
        var trio = [make("s1"), make("s2"), make("s3")]
        for tab in trio { manager.selection.insert(tab.id) }
        manager.closeSelection()
        await turn()
        record("undo: a selection closes as one act", undo.undoActionName == "Close 3 Tabs", undo.undoActionName)
        undo.undo()
        await turn()
        record("undo: one undo brings the whole selection back", trio.allSatisfy(has))
        // a reopen brings each tab back as a new object
        trio = trio.map { tab in space.tabs.first { $0.id == tab.id } ?? tab }
        let below = make("below")
        manager.closeTodayTabs(besides: trio[2], onlyBelow: true)
        await turn()
        record("undo: Close Tabs Below is one act", !has(below) && undo.undoActionName == "Close Tabs Below")
        undo.undo()
        await turn()
        record("undo: and comes back whole", has(below))

        // folders: deleting brings back nested and empty ones with their tabs
        let filed = make("filed")
        if let folder = manager.newFolder(with: [filed]), let nested = manager.newFolder(in: .folder(folder.id)) {
            await turn()
            manager.closeFolder(folder)
            await turn()
            record("undo: the menu names a folder delete", undo.undoActionName == "Delete Folder")
            undo.undo()
            await turn()
            record(
                "undo: Delete Folder brings back nested and empty folders and their tabs",
                space.folder(folder.id) != nil && space.folder(nested.id) != nil
                    && space.parent(of: .tab(filed.id)) == .folder(folder.id))
            manager.ungroup(folder)
            await turn()
            undo.undo()
            await turn()
            record("undo: ungroup re-forms the folder under its id", space.parent(of: .tab(filed.id)) == .folder(folder.id))
            manager.moveFolder(folder, to: .section(.today), at: 0)
            await turn()
            let moved = space.todayEntries.first == .folder(folder.id)
            undo.undo()
            await turn()
            record("undo: a folder move goes back", moved && space.todayEntries.first != .folder(folder.id))
            let fresh = manager.newFolder()
            await turn()
            undo.undo()
            await turn()
            record("undo: undoing New Folder removes it", fresh.map { space.folder($0.id) == nil } ?? false)
        } else {
            record("undo: folders to test with", false)
        }

        // an archived pin comes back, and its archive entry goes
        let pin = make("pin")
        manager.togglePin(pin)
        await turn()
        manager.close(pin)
        await turn()
        record("undo: ✕ on a pin is named for it", undo.undoActionName == "Archive Pinned Tab")
        undo.undo()
        await turn()
        record(
            "undo: an archived pin comes back pinned, out of the archive",
            space.tabs.first { $0.id == pin.id }?.isPinned == true && !manager.archive.entries.contains { $0.id == pin.id })

        // ⌘W on a pin sleeps it; ⌘Z wakes it on its page
        manager.togglePin(page)
        await turn()
        manager.closeAndKeepPinned(page)
        await turn()
        let slept = page.isDormantPin
        undo.undo()
        await turn()
        record("undo: ⌘W on a pinned tab wakes back on its page", slept && !page.isDormantPin)

        // a removed favourite returns to its slot and name
        let fav = make("fav")
        manager.toggleEssential(fav)
        await turn()
        fav.customName = "Fav Probe"
        let favSlot = manager.essentials.firstIndex { $0.id == fav.id }
        manager.removeEssential(fav)
        await turn()
        record(
            "undo: a removed favourite remembers the space it left",
            manager.closedTabs.first { $0.id == fav.id }?.spaceID == scratchID)
        undo.undo()
        await turn()
        let back = manager.essentials.first { $0.id == fav.id }
        record(
            "undo: a removed favourite returns to its slot, home and name",
            manager.essentials.firstIndex { $0.id == fav.id } == favSlot && back?.customName == "Fav Probe"
                && back?.pinnedURL == fav.pinnedURL)
        if let back {
            manager.selectedTabID = back.id
            manager.toggleEssential(back)
            await turn()
            undo.undo()
            await turn()
            record("undo: Move to Tabs goes back to the grid", back.isEssential && !has(back))
            record(
                "undo: and shows the favourite again",
                manager.activeEssentialID == back.id && space.selectedEssentialID == back.id)
            let fav2 = make("fav2")
            manager.promoteEssential(fav2, at: 0)
            await turn()
            let promoted = manager.essentials.first?.id == fav2.id
            manager.reorderEssential(fav2, to: manager.essentials.count)
            await turn()
            undo.undo()
            await turn()
            let reordered = manager.essentials.first?.id == fav2.id
            undo.undo()
            await turn()
            record("undo: favourite promote and reorder go back", promoted && reordered && has(fav2) && !fav2.isEssential)
            undo.redo()
            await turn()
            let reshown = manager.activeEssentialID == fav2.id
            undo.undo()
            await turn()
            record("undo: redoing Add to Favourites shows the favourite", reshown && has(fav2))
            manager.selectedTabID = a.id
        }

        // moves, pins and splits put the layout back
        let before = order()
        manager.moveTab(c, to: .section(.today), at: 0)
        await turn()
        record("undo: a move is named", undo.undoActionName == "Move Tab")
        undo.undo()
        await turn()
        record("undo: a move within a section goes back", order() == before)
        undo.redo()
        await turn()
        record("undo: and redoes", order().first(where: { id in space.todayTabs.contains { $0.id == id } }) == c.id)
        undo.undo()
        await turn()
        manager.togglePin(a)
        await turn()
        undo.undo()
        await turn()
        record("undo: pinning goes back", !a.isPinned && order() == before)
        for tab in [a, c] { manager.selection.insert(tab.id) }
        manager.setPinnedForSelection(true)
        await turn()
        record("undo: pinning a selection is one act", undo.undoActionName == "Pin 2 Tabs", undo.undoActionName)
        undo.undo()
        await turn()
        record("undo: and goes back at once", !a.isPinned && !c.isPinned && order() == before)

        if let home = manager.spaces.first(where: { $0.id != scratchID && $0.profileID == space.profileID }) {
            let view = a.webView
            manager.moveTab(a, toSpace: home)
            await turn()
            undo.undo()
            await turn()
            record("undo: a cross-space move goes back and keeps the live web view", has(a) && a.webView === view)
        }

        if let made = manager.createSplit([a, c]) {
            // an undo that removed the split brings it back as a new object
            var split: SplitGroup { space.splitGroups.first { $0.id == made.id } ?? made }
            await turn()
            let leaves = split.tabIDs
            undo.undo()
            await turn()
            let undone = space.splitGroups.isEmpty
            undo.redo()
            await turn()
            record(
                "undo: a split goes and comes back under its id",
                undone && space.splitGroups.first?.id == split.id && space.splitGroups.first?.tabIDs == leaves)
            manager.toggleSplitLinked(split)
            await turn()
            undo.undo()
            await turn()
            record("undo: linking panes goes back", space.splitGroups.first?.isLinked == false)
            manager.addToSplit(split, tab: trio[0])
            await turn()
            undo.undo()
            await turn()
            record("undo: adding a pane goes back", space.splitGroups.first?.tabIDs == leaves)
            manager.dissolveSplit(split)
            await turn()
            undo.undo()
            await turn()
            record("undo: Unsplit goes back", space.splitGroups.first?.id == split.id)
            manager.removeFromSplit(a)
            await turn()
            undo.undo()
            await turn()
            record("undo: Remove from Split goes back", space.splitGroups.first?.tabIDs == leaves)
        } else {
            record("undo: a split to test with", false)
        }

        // Close Split comes back tiled
        let panes = [make("pane1"), make("pane2")]
        if let split = manager.createSplit(panes) {
            await turn()
            manager.requestClose(split)
            await turn()
            record("undo: Close Split is named", undo.undoActionName == "Close Split", undo.undoActionName)
            undo.undo()
            await turn()
            record(
                "undo: Close Split comes back as the split",
                space.splitGroups.contains { $0.id == split.id && $0.tabIDs == panes.map(\.id) })
        }

        // a rename still undoes once a close and its undo bring the tab back as a new object
        let renamed = make("renamed")
        manager.rename(renamed, to: "Probe Name")
        manager.close(renamed)
        await turn()
        undo.undo()
        await turn()
        undo.undo()
        await turn()
        record(
            "undo: a rename undoes on the tab a reopen brought back",
            space.tabs.first { $0.id == renamed.id }.map { $0 !== renamed && $0.customName == nil } == true)

        // a pin's home goes back
        let homed = make("homed")
        manager.togglePin(homed)
        await turn()
        let home = homed.pinnedURL
        manager.rehome(homed, at: URL(string: "https://undo-elsewhere.selftest.example/")!)
        await turn()
        record("undo: Make This the Pinned Page is named", undo.undoActionName == "Change Pinned Page", undo.undoActionName)
        undo.undo()
        await turn()
        record("undo: and the pin's home goes back", home != nil && homed.pinnedURL == home)

        // a live folder's rows go with its undo instead of falling into Today
        if let folder = manager.newFolder(
            named: "Live Probe", live: LiveFolder(sources: [.feed(URL(string: "https://undo-feed.selftest.example/")!)]))
        {
            await turn()
            record("undo: New Live Folder is named", undo.undoActionName == "New Live Folder", undo.undoActionName)
            let row = make("row")
            space.moveEntry(.tab(row.id), to: .folder(folder.id), at: 0)
            folder.live?.items[row.id] = LiveItemData(
                tab: row.id, id: "row", link: URL(string: "https://undo-row.selftest.example/")!, title: "Row",
                unread: false, opened: false)
            let live = folder.live
            manager.stopUpdating(folder)
            await turn()
            undo.undo()
            await turn()
            record("undo: Stop Updating goes back", folder.live === live && live != nil)
            undo.undo()
            await turn()
            record("undo: undoing New Live Folder takes its rows along", space.folder(folder.id) == nil && !has(row))
        }

        // two windows' acts on one space undo apart
        let secondWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless], backing: .buffered, defer: true)
        secondWindow.isReleasedWhenClosed = false
        let second = TabManager(kind: .main, startingOn: scratchID)
        BrowserWindows.shared.register(second, for: secondWindow)
        let x = make("x"), y = make("y")
        let predecessor = space.todayEntries.firstIndex(of: .tab(x.id)).flatMap { $0 > 0 ? space.todayEntries[$0 - 1] : nil }
        manager.moveTab(x, in: space, to: .section(.today), at: 0)
        second.moveTab(y, in: space, to: .section(.today), at: 0)
        await turn()
        let apart = undo.undoActionName == "Move Tab" && second.undo.undoActionName == "Move Tab"
        undo.undo()
        await turn()
        let today = space.todayEntries
        record(
            "undo: a window's ⌘Z leaves another window's later move alone",
            apart && today.first == .tab(y.id)
                && predecessor.flatMap { today.firstIndex(of: $0) }.map { $0 + 1 } == today.firstIndex(of: .tab(x.id)))

        // a restore skips a tab closed meanwhile and keeps one opened meanwhile
        manager.moveTab(trio[1], to: .section(.today), at: 0)
        await turn()
        undo.disableUndoRegistration()
        manager.close(trio[0])
        let opened = make("meanwhile")
        undo.enableUndoRegistration()
        undo.undo()
        await turn()
        record("undo: a restore skips a closed tab and keeps a new one", !has(trio[0]) && has(opened))

        // renames
        manager.rename(c, to: "Renamed")
        await turn()
        undo.undo()
        await turn()
        let unnamed = c.customName == nil
        undo.redo()
        await turn()
        record("undo: a tab rename goes back and redoes", unnamed && c.customName == "Renamed")
        manager.usePageTitle(for: c)
        await turn()
        record("undo: Use Page Title is named", undo.undoActionName == "Use Page Title")
        undo.undo()
        await turn()
        record("undo: Use Page Title gives the name back", c.customName == "Renamed")
        if let folder = manager.newFolder(named: "Before") {
            manager.rename(folder, to: "After")
            await turn()
            undo.undo()
            await turn()
            record("undo: a folder rename goes back", folder.name == "Before")
        }
        manager.updateSpace(space, name: "SelfTest Renamed")
        await turn()
        undo.undo()
        await turn()
        record("undo: a space rename goes back", space.name == "SelfTest Undo")
        manager.updateSpace(space, icon: "star.fill")
        await turn()
        undo.undo()
        await turn()
        record("undo: a space icon goes back", space.icon == "arrow.uturn.backward")
        let theme = space.appearance
        manager.updateSpace(space, appearance: SpacePreset.all[3].appearance)
        await turn()
        undo.undo()
        await turn()
        record("undo: a space theme goes back", space.appearance == theme)
        undo.removeAllActions()

        // Clear Today's Tabs comes back whole, out of the archive. its undo brings the tabs back
        // as new objects, so it runs once nothing above holds one
        let swept = [make("clear1"), make("clear2")]
        manager.clearTodayTabs()
        await turn()
        let archived = manager.archive.entries.contains { $0.id == swept[0].id }
        undo.undo()
        await turn()
        record(
            "undo: Clear Today's Tabs comes back whole and leaves no archive entries",
            archived && swept.allSatisfy(has) && !manager.archive.entries.contains { e in swept.contains { $0.id == e.id } })

        // scope: the closed stack's cap, incognito
        undo.removeAllActions()
        let first = make("cap0")
        manager.close(first)
        await turn()
        for i in 1...25 {
            manager.close(make("cap\(i)"))
            await turn()
        }
        // the trimmed act leaves ⌘Z once the group its close was made in has closed
        await settle { undo.undoCount <= 25 }
        let grouping = undo.groupingLevel
        var undone = 0
        while undo.canUndo, undone < 40 {
            undo.undo()
            undone += 1
        }
        await turn()
        record(
            "undo: trimming the closed stack drops its ⌘Z", undone == 25 && !has(first),
            "\(undone) undone, first back \(has(first)), grouping \(grouping) before")
        let incognito = TabManager(kind: .incognito)
        incognito.openIncognitoSpace(parent: manager.currentProfile)
        let secret = incognito.newTab(url: URL(string: "https://undo-incognito.selftest.example/"), select: true)
        _ = incognito.newTab(url: nil, select: false)
        incognito.close(secret)
        await turn()
        let closedNothing = !incognito.undo.canUndo
        incognito.newFolder()
        await turn()
        let filedSomething = incognito.undo.canUndo
        incognito.windowWillClose()
        record(
            "undo: an incognito window keeps no closes, and nothing once it closes",
            closedNothing && filedSomething && !incognito.undo.canUndo)
        manager.close(trio[2])
        second.rename(x, to: "Second")
        await turn()
        let both = undo.canUndo && second.undo.canUndo
        manager.clearAllUndo()
        record("undo: clearing empties every stack", both && !undo.canUndo && !second.undo.canUndo)
        secondWindow.close()

        // a profile delete leaves no entries
        let profile = manager.createProfile(name: "SelfTest Undo", icon: "person")
        if let favourite = manager.essentials.first(where: { made.contains($0.id) }) {
            let home = space.profileID
            manager.selectedTabID = favourite.id
            manager.setProfile(profile.id, for: space)
            await turn()
            let cleared = manager.activeEssentialID == nil
            undo.undo()
            await turn()
            record(
                "undo: a space moved back to its profile shows its favourite again",
                cleared && space.profileID == home && manager.activeEssentialID == favourite.id)
        }
        manager.close(make("profile"))
        await turn()
        manager.deleteProfile(profile)
        record("undo: deleting a profile leaves no entries", !undo.canUndo)

        // spaces: delete comes back whole, New Space can be undone
        RoutingStore.shared.add(pattern: "undo-route.selftest.example", spaceID: scratchID)
        // a tab with no address yet is no more saved here than in the session
        let saved = space.tabs.filter { ($0.url ?? $0.lastAttemptedURL ?? $0.pendingURL) != nil }.map(\.id)
        let shape = (saved, Set(space.folders.map(\.id)), manager.spaces.firstIndex { $0.id == scratchID })
        let favourite = manager.essentials.first { made.contains($0.id) }
        if let favourite { manager.selectedTabID = favourite.id }
        manager.deleteSpace(space)
        await turn()
        record("undo: the menu names a space delete", undo.undoActionName == "Delete Space")
        undo.undo()
        await turn()
        let restored = manager.spaces.first { $0.id == scratchID }
        record(
            "undo: a deleted space returns at its index with its tabs, folders and rules",
            restored != nil && manager.spaces.firstIndex { $0.id == scratchID } == shape.2
                && restored?.tabs.map(\.id) == shape.0 && restored.map { Set($0.folders.map(\.id)) } == shape.1
                && RoutingStore.shared.rules.contains { $0.spaceID == scratchID })
        record("undo: its tabs wake on their saved pages", restored?.tabs.first { $0.id == page.id }?.pendingURL != nil)
        record(
            "undo: it shows the favourite it showed",
            favourite != nil && manager.activeEssentialID == favourite?.id && restored?.selectedEssentialID == favourite?.id)
        undo.redo()
        await turn()
        record("undo: redo deletes it again", !manager.spaces.contains { $0.id == scratchID })
        let extra = manager.createSpace(
            name: "SelfTest New", icon: "plus", appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
        manager.isCommandBarVisible = false
        await turn()
        undo.undo()
        await turn()
        record(
            "undo: New Space can be undone, and its redo is named for it",
            !manager.spaces.contains { $0.id == extra.id } && undo.redoActionName == "New Space", undo.redoActionName)
    }

    /// a clear inside a disabled stretch leaves registration off until the stretch's own enable
    static func testUndoKeepsDisable(manager: TabManager) async {
        let undo = manager.undo
        undo.disableUndoRegistration()
        manager.clearAllUndo()
        let off = !undo.isUndoRegistrationEnabled
        if off { undo.enableUndoRegistration() }
        record(
            "undo: clearing every stack while registration is off keeps it off until its matching enable",
            off && undo.isUndoRegistrationEnabled, "off after the clear \(off)")
    }
}
#endif
