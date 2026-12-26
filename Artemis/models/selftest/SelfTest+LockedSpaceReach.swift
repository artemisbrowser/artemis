// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// the Boost panel left open over a space that locks says nothing of the page under it
    private static func testLockedBoostPanel(manager: TabManager) async {
        let home = manager.currentSpace, site = "vault-boost.selftest.example"
        let vault = manager.createSpace(
            name: "SelfTest Locked Boost", icon: "lock.fill", appearance: SpacePreset.all[1].appearance,
            profileID: manager.currentProfile.id)
        manager.selectSpace(vault, animatePosition: false)
        let check = OwnerUnlock.check, pane = manager.boostPane
        OwnerUnlock.check = { _ in false }
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        defer {
            manager.isBoostPanelVisible = false
            manager.boostPane = pane
            vault.requiresUnlock = false
            manager.close(tab, files: false)
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(vault)
            OwnerUnlock.check = check
        }
        await load(tab, html: "<title>Vault</title><p>v</p>", at: "https://\(site)/")
        tab.onceZaps = [.init(selector: "p", name: "Vault paragraph")]
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func words(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            return ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { ax(e, $0) as? String }
                + (ax(e, "accessibilityChildren") as? [NSObject] ?? []).flatMap { words(in: $0, depth: depth + 1) }
        }
        func told() -> [String] {
            let content = BrowserWindows.shared.window(of: manager)?.contentView
            return (content.map { words(in: $0) } ?? []).filter { $0.contains(site) || $0.contains("Vault paragraph") }
        }
        (manager.boostPane, manager.isBoostPanelVisible) = (.zap, true)
        await settle { told().count > 1 }
        let open = told()
        vault.requiresUnlock = true
        await settle { told().isEmpty }
        let locked = told(), isLocked = SpaceLock.shared.isLocked(vault) && manager.isBoostPanelVisible
        record(
            "locked reach: the Boost panel names neither a locked space's site nor what is hidden on it",
            open.count > 1 && isLocked && locked.isEmpty, "open \(open), locked \(isLocked), then \(locked)")
    }

    /// a locked space's tabs, through every reader outside its sidebar: closed rows, ⌃⇥, the archive,
    /// backups, recent searches and the top tab bar, and the shortcuts that would act on them unseen
    static func testLockedSpaceReach(manager: TabManager) async {
        await testLockedBoostPanel(manager: manager)
        let home = manager.currentSpace
        let vault = manager.createSpace(
            name: "SelfTest Locked Reach", icon: "lock.fill", appearance: SpacePreset.all[1].appearance,
            profileID: manager.currentProfile.id)
        manager.selectSpace(home, animatePosition: false)
        let check = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        func page(_ path: String) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://vault-reach.selftest.example/\(path)")!, pinned: false)
            vault.tabs.append(tab)
            vault.normalizeTree()
            return tab
        }
        func reset() {
            manager.selectSpace(home, animatePosition: false)
            for tab in vault.tabs { manager.close(tab) }
            manager.closedTabs.removeAll { $0.spaceID == vault.id }
            manager.archive.forget { $0.url.host() == "vault-reach.selftest.example" }
            vault.requiresUnlock = false
        }
        /// what a refused unlock leaves time for
        func settled() async { try? await Task.sleep(for: .milliseconds(300)) }

        let closed = page("closed")
        manager.close(closed)
        vault.requiresUnlock = true
        let engine = CommandBarEngine(manager: manager)
        let rows = engine.items(input: "vault-reach", scope: nil, textHits: [], suggestions: []).filter {
            $0.url?.host() == "vault-reach.selftest.example"
        }
        let named = engine.items(input: "", scope: .actions, textHits: [], suggestions: []).filter {
            $0.title.contains("vault-reach")
        }
        record(
            "locked reach: the command bar lists no closed tab of a locked space, and no Reopen names one",
            rows.isEmpty && named.isEmpty, "rows \(rows.count), \(named.map(\.title))")

        let stack = (manager.closedTabs, manager.closedFolders)
        manager.closedTabs = stack.0.filter { $0.id == closed.id }
        manager.closedFolders = []
        let back = manager.reopenLastClosedTab()
        record(
            "locked reach: ⇧⌘T brings back no tab of a locked space",
            back == nil && !vault.tabs.contains { $0.id == closed.id }, back?.displayTitle ?? "nil")
        manager.closedTabs = stack.0
        manager.closedFolders = stack.1
        reset()

        manager.selectSpace(vault, animatePosition: false)
        let undone = page("undone")
        manager.close(undone)
        let again = page("again")
        manager.close(again)
        _ = manager.reopenLastClosedTab()
        manager.selectSpace(home, animatePosition: false)
        vault.requiresUnlock = true
        await settled()
        manager.undo.undo()
        await settled()
        let closedUnseen = !vault.tabs.contains { $0.id == again.id }
        manager.undo.undo()
        await settled()
        let reopened = vault.tabs.contains { $0.id == undone.id }
        record(
            "locked reach: ⌘Z neither closes nor reopens a tab of a locked space",
            !closedUnseen && !reopened, "closed unseen \(closedUnseen), reopened \(reopened)")
        reset()
        manager.undo.removeAllActions()

        // a favourite shows in every space of its profile, so a sleep from a locked one is no lock's to keep
        do {
            func sleepInVault(_ favourite: BrowserTab) async {
                vault.requiresUnlock = false
                manager.selectSpace(vault, animatePosition: false)
                manager.selectedTabID = favourite.id
                await favourite.settle()
                manager.closeSelectedTab()
                await settle(.seconds(2)) { favourite.pendingURL != nil }
                vault.requiresUnlock = true
                manager.selectSpace(home, animatePosition: false)
                await settled()
            }
            let favourite = manager.newTab(url: nil, select: true)
            await load(favourite, html: "<html><title>Vault favourite</title><body>v</body></html>")
            manager.toggleEssential(favourite)
            await sleepInVault(favourite)
            let slept = favourite.pendingURL != nil
            let back = manager.reopenLastClosedTab()
            record(
                "locked reach: ⇧⌘T in another space wakes a favourite slept in a locked one",
                slept && back?.id == favourite.id && favourite.pendingURL == nil,
                "slept \(slept), reopened \(back?.displayTitle ?? "nil")")
            manager.undo.removeAllActions()
            await sleepInVault(favourite)
            manager.undo.undo()
            await settled()
            record(
                "locked reach: ⌘Z there wakes it without asking to unlock the locked space",
                favourite.pendingURL == nil && manager.selectedTab?.id == favourite.id,
                "asleep \(favourite.pendingURL != nil), selected \(manager.selectedTab?.displayTitle ?? "nil")")
            manager.removeEssential(favourite)
            manager.closedTabs.removeAll { $0.id == favourite.id }
            manager.undo.removeAllActions()
            reset()
        }
        // a space that asks for Touch ID is reopened into unseen only past the owner, though unlocked
        var asks = 0
        OwnerUnlock.check = { _ in
            asks += 1
            return false
        }
        func reopens(_ key: String, unlocked: Bool, shown: Bool, favourite: Bool = false) async -> String {
            let stack = (manager.closedTabs, manager.closedFolders)
            manager.selectSpace(vault, animatePosition: false)
            let gone = favourite ? BrowserTab(restoring: URL(string: "https://fav-reopen.selftest.example/")!, pinned: false) : page("reopen")
            manager.undo.removeAllActions()
            if favourite {
                gone.isEssential = true
                manager.wire(gone)
                manager.essentials.append(gone)
                manager.removeEssential(gone)
            } else {
                manager.close(gone)
            }
            (manager.closedTabs, manager.closedFolders) = (manager.closedTabs.filter { $0.id == gone.id }, [])
            SpaceLock.shared.requireUnlock(for: vault)
            if !unlocked { SpaceLock.shared.relock() }
            if !shown { manager.selectSpace(home, animatePosition: false) }
            await settled()
            asks = 0
            if key == "⌘Z" { manager.undo.undo() } else { _ = manager.reopenLastClosedTab() }
            await settled()
            let back = vault.tabs.contains { $0.id == gone.id } || manager.essentials.contains { $0.id == gone.id }
            manager.essentials.removeAll { $0.id == gone.id }
            (manager.closedTabs, manager.closedFolders) = stack
            SpaceLock.shared.relock()
            reset()
            manager.undo.removeAllActions()
            return "\(back ? "back" : "kept"), \(asks) ask"
        }
        for (key, expected) in [
            ("⌘Z", ["back, 0 ask", "kept, 1 ask", "kept, 1 ask", "back, 0 ask"]),
            ("⇧⌘T", ["back, 0 ask", "kept, 0 ask", "kept, 0 ask", "back, 0 ask"]),
        ] {
            var seen: [String] = []
            for (unlocked, shown) in [(true, true), (true, false), (false, true)] {
                seen.append(await reopens(key, unlocked: unlocked, shown: shown))
            }
            seen.append(await reopens(key, unlocked: true, shown: false, favourite: true))
            record(
                "locked reach: \(key) reopens a tab of a space that asks for Touch ID without asking only while this window shows it unlocked",
                seen == expected,
                "unlocked here, unlocked elsewhere, relocked here, favourite elsewhere: \(seen.joined(separator: "; "))")
        }
        OwnerUnlock.check = { _ in false }

        // a ⌘Z that waits on the owner stays that undo's own step: a refusal keeps it, an unlock makes its redo
        if let undo = manager.undo as? BrowserUndo {
            var allow = false
            OwnerUnlock.check = { _ in allow }
            undo.removeAllActions()
            let earlier = BrowserTab(restoring: URL(string: "https://below-reach.selftest.example/")!, pinned: false)
            home.tabs.append(earlier)
            home.normalizeTree()
            // each close is its own step only once its run-loop group ends
            manager.close(earlier)
            await settled()
            let gone = page("redo")
            manager.selectSpace(vault, animatePosition: false)
            manager.close(gone)
            await settled()
            let name = undo.undoActionName, at = undo.undoAt
            SpaceLock.shared.requireUnlock(for: vault)
            SpaceLock.shared.relock()
            manager.selectSpace(home, animatePosition: false)
            await settled()
            undo.undo()
            await settled()
            func isBack() -> Bool { vault.tabs.contains { $0.id == gone.id } }
            record(
                "locked reach: a refused ⌘Z into a locked space leaves that undo as it was",
                !isBack() && undo.canUndo && undo.undoActionName == name && undo.undoAt == at && !undo.canRedo,
                "reopened \(isBack()), undo \(undo.canUndo) \(undo.undoActionName) (was \(name)), time kept \(undo.undoAt == at), redo \(undo.canRedo)")
            allow = true
            let before = ProcessInfo.processInfo.systemUptime
            undo.undo()
            let after = ProcessInfo.processInfo.systemUptime
            await settled()
            let back = isBack(), redoName = undo.redoActionName, timed = undo.redoAt.map { (before...after).contains($0) } ?? false
            undo.redo()
            await settled()
            let closedAgain = !isBack()
            undo.undo()
            await settled()
            undo.undo()
            await settled()
            let below = home.tabs.contains { $0.id == earlier.id }
            record(
                "locked reach: past the owner, ⌘Z's reopen is its redo: ⇧⌘Z closes again, keeping its name, the ⌘Z time and the undo below",
                back && redoName == name && timed && closedAgain && below,
                "reopened \(back), redo \(redoName) (want \(name)), at ⌘Z \(timed), closed again \(closedAgain), undo below \(below)")
            // ⇧⌘Z that waits on the owner: a refusal leaves the redo where it was
            manager.selectSpace(vault, animatePosition: false)
            let again = page("redo-again")
            manager.close(again)
            await settled()
            manager.reopenLastClosedTab()
            await settled()
            undo.undo()
            await settled()
            manager.selectSpace(home, animatePosition: false)
            SpaceLock.shared.relock()
            allow = false
            let redoing = undo.redoActionName, redoTime = undo.redoAt
            undo.redo()
            await settled()
            let shut = !vault.tabs.contains { $0.id == again.id }
            record(
                "locked reach: a refused ⇧⌘Z into a locked space leaves that redo as it was",
                shut && undo.canRedo && undo.redoActionName == redoing && undo.redoAt == redoTime,
                "shut \(shut), redo \(undo.canRedo) \(undo.redoActionName) (was \(redoing)), time kept \(undo.redoAt == redoTime)")
            for tab in home.tabs where tab.id == earlier.id { manager.close(tab) }
            manager.closedTabs.removeAll { $0.id == earlier.id }
            SpaceLock.shared.relock()
            reset()
            undo.removeAllActions()
            OwnerUnlock.check = { _ in false }
        }

        // a deleted folder of a locked space comes back only past the owner: ⌘Z asks, ⇧⌘T skips it
        if let folder = manager.newFolder(named: "Vault Folder", space: vault) {
            var allow = false
            OwnerUnlock.check = { _ in allow }
            let kept = manager.closedTabs
            manager.closedTabs = []
            await settled()
            manager.undo.removeAllActions()
            manager.closeFolder(folder)
            await settled()
            SpaceLock.shared.requireUnlock(for: vault)
            SpaceLock.shared.relock()
            manager.selectSpace(home, animatePosition: false)
            func isBack() -> Bool { vault.folders.contains { $0.id == folder.id } }
            let offered = manager.reopensFolderNext
            manager.reopenLastClosedTab()
            let skipped = !isBack()
            manager.undo.undo()
            await settled()
            let refused = !isBack() && manager.undo.canUndo
            allow = true
            manager.undo.undo()
            await settled()
            let back = isBack()
            SpaceLock.shared.relock()
            allow = false
            manager.undo.redo()
            await settled()
            record(
                "locked reach: a deleted folder of a locked space comes and goes by ⌘Z and ⇧⌘Z only past the owner, never by ⇧⌘T",
                !offered && skipped && refused && back && isBack(),
                "⇧⌘T offered \(offered), skipped \(skipped), kept on a refusal \(refused), back past the owner \(back), kept on a refused ⇧⌘Z \(isBack())")
            if let back = vault.folder(folder.id) { manager.closeFolder(back) }
            manager.closedFolders.removeAll { $0.spaceID == vault.id }
            manager.closedTabs = kept
            SpaceLock.shared.relock()
            reset()
            manager.undo.removeAllActions()
            OwnerUnlock.check = { _ in false }
        }

        // ⇧⌘T's menu item is on only while ⇧⌘T has something to bring back, and the command bar's
        // "Reopen “<tab>”" brings back that tab's act rather than a newer folder
        do {
            let kept = (manager.closedTabs, manager.closedFolders)
            (manager.closedTabs, manager.closedFolders) = ([], [])
            func reopenOn() -> Bool {
                func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
                NSApp.mainMenu.map(AppDelegate.refresh)
                return walk(NSApp.mainMenu).first { $0.title.hasPrefix("Reopen Closed") }?.isEnabled ?? false
            }
            SpaceLock.shared.requireUnlock(for: vault)
            manager.selectSpace(vault, animatePosition: false)
            manager.close(page("menu"))
            await settle { reopenOn() }
            let open = reopenOn()
            SpaceLock.shared.relock()
            manager.selectSpace(home, animatePosition: false)
            await settle { !reopenOn() }
            record(
                "locked reach: Reopen Closed Tab is on only while ⇧⌘T has something to bring back",
                open && !reopenOn(), "on with the space open \(open), on with only its locked tab left \(reopenOn())")

            (manager.closedTabs, manager.closedFolders) = ([], [])
            let target = BrowserTab(restoring: URL(string: "https://reopen-row.selftest.example/")!, pinned: false)
            home.tabs.append(target)
            home.normalizeTree()
            manager.close(target)
            await settled()
            if let folder = manager.newFolder(named: "Newer Folder", space: home) {
                await settled()
                manager.closeFolder(folder)
                CommandBarEngine(manager: manager).action("reopen-closed")?.run()
                let tabBack = home.tabs.contains { $0.id == target.id }, folderBack = home.folders.contains { $0.id == folder.id }
                record(
                    "command bar: Reopen “<tab>” brings back that tab's act, not a newer folder",
                    tabBack && !folderBack, "tab back \(tabBack), folder back \(folderBack)")
                if let back = home.folder(folder.id) { manager.closeFolder(back) }
            } else {
                record("command bar: Reopen “<tab>” brings back that tab's act, not a newer folder", false, "no folder made")
            }
            for tab in home.tabs where tab.id == target.id { manager.close(tab) }

            // rows built while the space was open do nothing once it locks
            (manager.closedTabs, manager.closedFolders) = ([], [])
            SpaceLock.shared.requireUnlock(for: vault)
            manager.selectSpace(vault, animatePosition: false)
            let stale = page("stale")
            manager.close(stale)
            let engine = CommandBarEngine(manager: manager)
            let action = engine.action("reopen-closed")
            let row = engine.items(input: "vault-reach", scope: nil, textHits: [], suggestions: []).first {
                if case .closed(let closed) = $0.kind { closed.id == stale.id } else { false }
            }
            SpaceLock.shared.relock()
            manager.selectSpace(home, animatePosition: false)
            action?.run()
            if let row { engine.run(row, input: "vault-reach", launch: .normal) }
            let opened = manager.allTabs.contains { $0.id == stale.id }
            record(
                "locked reach: command bar rows built while a space was open bring back none of its tabs once it locks",
                action != nil && row != nil && !opened, "action \(action != nil), row \(row != nil), opened \(opened)")
            (manager.closedTabs, manager.closedFolders) = kept
            reset()
            manager.undo.removeAllActions()
        }

        let shown = page("shown")
        vault.requiresUnlock = true
        manager.selectSpace(vault, animatePosition: false)
        manager.selectedTabID = shown.id
        let count = manager.closedTabs.count
        manager.closeSelectedTab()
        await settled()
        record(
            "locked reach: ⌘W in a locked space closes nothing",
            vault.tabs.contains { $0.id == shown.id } && manager.closedTabs.count == count,
            "\(vault.tabs.count) tabs, closed \(count) → \(manager.closedTabs.count)")
        reset()

        let addressed = page("address")
        vault.requiresUnlock = true
        manager.selectSpace(vault, animatePosition: false)
        manager.selectedTabID = addressed.id
        manager.isCommandBarVisible = false
        manager.commandBarEditsAddress = false
        manager.editAddress()
        await settled()
        let barOpened = manager.isCommandBarVisible || manager.commandBarEditsAddress
        manager.isCommandBarVisible = false
        manager.commandBarEditsAddress = false
        manager.addressBarOrigin = nil
        let typed = URL(string: "http://127.0.0.1:9/typed")!
        CommandBarEngine(manager: manager).run(
            CommandItem(id: "typed", kind: .openURL(typed), title: "", hint: "", ranges: [], score: 0),
            input: typed.absoluteString, launch: .current)
        let loaded = [addressed.url, addressed.requestedURL, addressed.lastAttemptedURL, addressed.pendingURL].contains(typed)
        record(
            "locked reach: ⌘L in a locked space shows no address of its page, and Enter loads nothing into it",
            !barOpened && !loaded && manager.unlockedContentTab == nil, "bar \(barOpened), loaded \(loaded)")
        reset()

        manager.selectSpace(vault, animatePosition: false)
        let paneLeft = page("pane-left")
        _ = page("pane-right")
        _ = page("twin")
        _ = page("twin")
        manager.selectedTabID = paneLeft.id
        manager.toggleSplit()
        let split = manager.displayedSplitGroup != nil
        vault.requiresUnlock = true
        let splitShown = manager.unlockedSplitGroup != nil
        manager.selectNextTab()
        manager.selectSidebarItem(at: manager.essentials.count + 1)
        await settled()
        let selectionKept = manager.selectedTabID == paneLeft.id
        let twins = manager.duplicateTabs.count
        record(
            "locked reach: a locked space's selection, split and duplicates are out of reach of the menus and keys",
            split && selectionKept && !splitShown && twins == 0,
            "split \(split), stayed \(selectionKept), split shown \(splitShown), duplicates \(twins)")
        reset()
        manager.undo.removeAllActions()

        let favourites = ["one", "two"].map {
            BrowserTab(restoring: URL(string: "https://fav-\($0).selftest.example/")!, pinned: false)
        }
        for tab in favourites { tab.isEssential = true }
        manager.essentials += favourites
        vault.requiresUnlock = true
        manager.selectSpace(vault, animatePosition: false)
        manager.selectedTabID = favourites[1].id
        let sleeper = page("behind-favourite")
        await settled()
        let asleep = sleeper.pendingURL != nil
        var prompts = 0
        OwnerUnlock.check = { _ in
            prompts += 1
            return false
        }
        var onFavourite: [Bool] = []
        for step in 0..<3 {
            manager.selectedTabID = (step == 1 ? manager.essentials.first : manager.essentials.last)?.id
            switch step {
            case 0: manager.selectNextTab()
            case 1: manager.selectPreviousTab()
            default: manager.selectSidebarItem(at: manager.essentials.count)
            }
            await settled()
            onFavourite.append(manager.activeEssentialID != nil)
        }
        OwnerUnlock.check = { _ in false }
        let awake = sleeper.pendingURL == nil
        record(
            "locked reach: over a favourite in a locked space, the tab keys keep to the favourites and ⌘N past them asks to unlock",
            asleep && !awake && !onFavourite.contains(false) && prompts == 1,
            "asleep \(asleep), woken \(awake), on a favourite \(onFavourite), prompts \(prompts)")
        manager.essentials.removeAll { tab in favourites.contains { $0 === tab } }
        reset()

        let dozing = page("dozing")
        vault.requiresUnlock = true
        manager.selectSpace(vault, animatePosition: false)
        await settled()
        let dozed = dozing.pendingURL != nil
        OwnerUnlock.check = { _ in true }
        await SpaceLock.shared.unlock(vault)
        OwnerUnlock.check = { _ in false }
        await settled()
        let wokeOnUnlock = dozing.pendingURL == nil
        SpaceLock.shared.relock()
        record(
            "locked reach: entering a locked space leaves its own tab asleep until the space is unlocked",
            dozed && wokeOnUnlock, "asleep while locked \(dozed), woken on unlock \(wokeOnUnlock)")
        reset()

        let staged = [page("staged-one"), page("staged-two")]
        SpaceLock.shared.requireUnlock(for: vault)
        manager.selectSpace(vault, animatePosition: false)
        manager.selectedTabID = staged[0].id
        manager.toggleSelection(staged[1])
        let favourite = BrowserTab(restoring: URL(string: "https://fav-one.selftest.example/")!, pinned: false)
        favourite.isEssential = true
        manager.essentials.append(favourite)
        manager.selectedTabID = favourite.id
        SpaceLock.shared.relock()
        let stagedCount = manager.selection.count
        manager.toggleSplit()
        let tiled = staged.contains { vault.splitGroup(containing: $0.id) != nil }
        record(
            "locked reach: a selection staged before the space locked tiles none of its tabs into a split",
            stagedCount == 2 && !tiled, "staged \(stagedCount), tiled \(tiled)")
        manager.undo.removeAllActions()
        manager.essentials.removeAll { $0 === favourite }
        reset()

        let oracle = BrowserTab(restoring: URL(string: "https://vault-oracle.example/held")!, pinned: true)
        vault.tabs.append(oracle)
        vault.normalizeTree()
        vault.requiresUnlock = true
        let suggested = manager.preferredSpace(for: URL(string: "https://vault-oracle.example/other")!)
        record(
            "locked reach: no link is offered a locked space for the sites its tabs hold",
            suggested.id != vault.id, suggested.name)
        reset()

        let elsewhere = manager.newTab(url: nil, select: false)
        let secret = page("recent")
        secret.lastAccessed = Date()
        vault.requiresUnlock = true
        let beside = manager.recentTabs.contains { $0.id == secret.id }
        manager.selectSpace(vault, animatePosition: false)
        manager.selectedTabID = secret.id
        let switcher = manager.tabSwitcher
        switcher.controlOverride = true
        switcher.begin()
        let active = switcher.isActive
        let carded = switcher.cards.contains { $0.id == secret.id }
        switcher.cancel()
        switcher.controlOverride = nil
        record(
            "locked reach: ⌃⇥ shows no card of a locked space, beside it or from inside it",
            !beside && active && !carded, "beside \(beside), active \(active), from inside \(carded)")
        reset()
        manager.close(elsewhere)

        manager.selectSpace(vault, animatePosition: false)
        let kept = page("kept")
        let filed = page("filed")
        manager.selectedTabID = kept.id
        manager.clearTodayTabs()
        vault.requiresUnlock = true
        let title = vault.name
        vault.name = "SelfTest Locked Reach, renamed"
        let listed = manager.archive.search("", hiding: manager.spaces.filter(SpaceLock.shared.isLocked))
            .contains { $0.id == filed.id }
        vault.name = title
        let later = page("later")
        let today = vault.todayTabs.count
        manager.clearTodayTabs()
        await settled()
        record(
            "locked reach: the archive hides a locked space's tabs, and Clear Today's Tabs leaves the space alone",
            !listed && vault.todayTabs.count == today && vault.tabs.contains { $0.id == later.id },
            "listed \(listed), today \(today) → \(vault.todayTabs.count)")
        reset()

        vault.requiresUnlock = true
        OwnerUnlock.check = { _ in false }
        let refused = await BackupIO.mayExport()
        // a real sheet takes focus from the app while it is up
        OwnerUnlock.check = { _ in
            await OwnerUnlock.prompting {
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
                try? await Task.sleep(for: .milliseconds(200))
                return true
            }
        }
        let allowed = await BackupIO.mayExport()
        let opened = await SpaceLock.shared.unlock(vault)
        _ = await OwnerUnlock.check("export your saved passwords")
        let stayed = !SpaceLock.shared.isLocked(vault)
        OwnerUnlock.check = { _ in false }
        record(
            "locked reach: a backup waits for the owner while a space is locked, and no owner prompt relocks an open space",
            !refused && allowed && opened && stayed, "refused \(!refused), allowed \(allowed), opened \(opened), still open \(stayed)")
        func activated(_ app: NSRunningApplication?) -> Bool {
            if let app {
                NSWorkspace.shared.notificationCenter.post(
                    name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                    userInfo: [NSWorkspace.applicationUserInfoKey: app])
            }
            return !SpaceLock.shared.isLocked(vault)
        }
        var held = (own: false, agent: false), left = false
        _ = await OwnerUnlock.prompting {
            held.own = activated(.current)
            held.agent = activated(NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .accessory })
            left = !activated(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" })
            return false
        }
        record(
            "locked reach: an owner prompt left up while another app is in use locks open spaces",
            held.own && held.agent && left, "kept for Artemis \(held.own), for a Dock-less agent \(held.agent), locked for Finder \(left)")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        await settled()
        reset()

        let bangs = Bangs.custom
        let local = Bangs.make(trigger: "selftestvault", name: "Vault", template: "http://127.0.0.1:9/?q={q}", suggest: "")
        if let local { Bangs.setCustom(bangs + [local]) }
        // a loopback engine, so the search reaches nothing outside the Mac
        if let local, Bangs.lookup(local.trigger) != nil {
            vault.requiresUnlock = true
            manager.selectSpace(vault, animatePosition: false)
            var bar = CommandBarEngine(manager: manager)
            bar.searchEngine = .bang(local.trigger)
            let query = "selftest vault reach query"
            bar.run(
                CommandItem(id: "search", kind: .search(query), title: query, hint: "", ranges: [], score: 0),
                input: query, launch: .current)
            let habits = manager.currentProfile.inputHistory
            let remembered = habits.searches.contains(query)
            habits.forgetSearch(query)
            record("locked reach: a search in a space that locks is not remembered for the empty bar", !remembered)
        } else {
            record("locked reach: the loopback engine is accepted", false)
        }
        Bangs.setCustom(bangs)
        reset()

        let offered = WindowChrome.offersTop
        WindowChrome.offersTop = true
        _ = page("strip-a")
        _ = page("strip-b")
        vault.requiresUnlock = true
        manager.selectSpace(vault, animatePosition: false)
        let strip = StripView(manager: manager)
        strip.frame = CGRect(x: 0, y: 0, width: 1000, height: 36)
        strip.needsLayout = true
        strip.layoutSubtreeIfNeeded()
        record(
            "locked reach: the top tab strip shows no tab of a locked space",
            strip.placement.frames.isEmpty, "\(strip.placement.frames.count) tabs")
        WindowChrome.offersTop = offered
        reset()

        await extensionTabs(manager: manager, home: home, vault: vault, page: page, reset: reset)

        OwnerUnlock.check = check
        manager.deleteSpace(vault)
    }

    /// an extension's tabs.create, windows.create and search.query while a locked space is on screen
    private static func extensionTabs(
        manager: TabManager, home: Space, vault: Space, page: (String) -> BrowserTab, reset: () -> Void
    ) async {
        let name = "locked reach: an extension's new tab never lands in a locked space; with every space locked none is made"
        let extensions = ExtensionManager.shared
        let profile = vault.profileID
        for _ in 0..<100 where !extensions.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: profile)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-lockreach-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Locked Reach Probe", "version": "1.0", "permissions": ["tabs", "search"],
            "action": ["default_popup": "popup.html"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        try? "<!doctype html><title>probe</title>"
            .write(to: root.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        try? #"<!doctype html><div style="width:120px;height:80px"></div>"#
            .write(to: root.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
        guard let ext = try? await extensions.installFromDisk(root) else { return record(name, false, "install failed") }
        defer { extensions.remove(ext) }
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        defer { extensions.isMasterEnabled = wasOn }
        extensions.setEnabled(ext, true, in: profile)
        for _ in 0..<50 where ext.contexts[profile]?.isLoaded != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let context = ext.contexts[profile] else { return record(name, false, "no context") }
        let probe = manager.newTab(
            url: context.baseURL.appendingPathComponent("page.html"), configuration: context.pageConfiguration,
            select: false, in: home)
        for _ in 0..<80 where probe.webView.title != "probe" { try? await Task.sleep(for: .milliseconds(100)) }
        // a loopback engine, so search.query reaches nothing outside the Mac
        let bangs = Bangs.custom
        let engine = manager.currentProfile.searchEngine
        guard let local = Bangs.make(trigger: "selftestextvault", name: "Vault", template: "http://127.0.0.1:9/?q={q}", suggest: "")
        else {
            manager.close(probe)
            return record(name, false, "loopback engine refused")
        }
        Bangs.setCustom(bangs + [local])
        manager.currentProfile.searchEngine = .bang(local.trigger)
        let favourite = BrowserTab(restoring: URL(string: "https://fav-one.selftest.example/")!, pinned: false)
        favourite.isEssential = true
        manager.wire(favourite)
        manager.essentials.append(favourite)
        let sleeper = page("behind-extension")
        vault.requiresUnlock = true

        /// `script` run in the probe's popup, shown as its button would show it
        func fromPopup(_ script: String) async -> String {
            guard let action = extensions.action(for: ext), action.presentsPopup else { return "no popup" }
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ExtensionPopupContainer(action: action, window: manager) {})
            window.orderBack(nil)
            defer {
                action.closePopup()
                window.orderOut(nil)
            }
            for _ in 0..<60 where action.loadedPopupWebView?.window == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard action.loadedPopupWebView?.window != nil else { return "popup not shown" }
            return (try? await action.loadedPopupWebView?.evaluateJavaScript(script)) as? String ?? "nil"
        }
        /// the locked space on screen, over its own tab or a favourite; what the call answered, and the tabs it made
        func ask(overFavourite: Bool, _ call: String) async -> (said: String, made: [BrowserTab]) {
            manager.selectSpace(vault, animatePosition: false)
            manager.selectedTabID = overFavourite ? favourite.id : sleeper.id
            let before = Set(manager.allTabs.map(\.id))
            var said = "nil"
            if call.hasPrefix("search ") {
                let reply = await ExtensionAPIBridge.shared.handle(
                    ["artemisCompat": "search.query", "text": "selftest locked reach", "disposition": "NEW_TAB"], for: context)
                said = reply?["ok"] as? Bool == true ? "done" : "refused: ok false"
            } else if call.hasPrefix("popup ") {
                said = await fromPopup("window.open('\(call.dropFirst(6))') ? 'done' : 'refused: null'")
                for _ in 0..<30 where manager.allTabs.count == before.count { try? await Task.sleep(for: .milliseconds(100)) }
            } else {
                do {
                    said = try await probe.webView.callAsyncJavaScript(
                        "return \(call).then(() => 'done', (error) => 'refused: ' + error.message)", contentWorld: .page)
                        as? String ?? "nil"
                } catch { said = "threw \(error.localizedDescription)" }
            }
            return (said, manager.allTabs.filter { !before.contains($0.id) })
        }
        /// what the call answered, where its tabs landed, and whether the window shows that space
        func landing(_ asked: (said: String, made: [BrowserTab])) -> String {
            let spaces = asked.made.map { manager.space(of: $0) }
            let safe = !asked.made.isEmpty
                && spaces.allSatisfy { space in space.map { !SpaceLock.shared.isLocked($0) && $0.profileID == profile } == true }
            let shown = spaces.allSatisfy { $0 === manager.currentSpace }
            return "\(asked.said) \(asked.made.count) \(safe ? "unlocked" : "LOCKED") \(shown ? "shown" : "unseen")"
        }

        let opened = [
            await ask(overFavourite: false, "chrome.tabs.create({ url: 'https://ext-made.selftest.example/tab', active: true })"),
            await ask(overFavourite: true, "chrome.windows.create({ url: 'https://ext-made.selftest.example/window', focused: true })"),
            await ask(overFavourite: true, "search selftest locked reach"),
            await ask(overFavourite: true, "popup page.html#opened"),
        ]
        let open = opened.map(landing)
        let asleep = sleeper.pendingURL != nil && sleeper.madeWebView == nil

        let shut = manager.spaces.filter { $0.profileID == profile && !$0.requiresUnlock }
        for space in shut { space.requiresUnlock = true }
        let refused = [
            await ask(overFavourite: false, "chrome.tabs.create({ url: 'https://ext-made.selftest.example/refused', active: true })"),
            await ask(overFavourite: true, "chrome.windows.create({ url: 'https://ext-made.selftest.example/refused', focused: true })"),
            await ask(overFavourite: true, "search selftest locked refused"),
        ]
        for space in shut { space.requiresUnlock = false }
        let none = refused.allSatisfy { $0.said.hasPrefix("refused:") && $0.made.isEmpty }

        record(
            name,
            open.allSatisfy { $0 == "done 1 unlocked shown" } && none && asleep,
            "open \(open), all locked \(refused.map { "\($0.said) \($0.made.count)" }), locked tab asleep \(asleep)")
        for tab in (opened + refused).flatMap(\.made) { manager.close(tab) }
        await lockedIncognito(manager: manager, ext: ext, probe: probe, profile: profile)
        await otherProfileLocked(manager: manager, probe: probe, profile: profile)
        manager.close(probe)
        manager.essentials.removeAll { $0 === favourite }
        manager.currentProfile.searchEngine = engine
        Bangs.setCustom(bangs)
        reset()
    }

    /// tabs.create from an extension of `profile` while the window shows another profile's locked space
    private static func otherProfileLocked(manager: TabManager, probe: BrowserTab, profile: UUID) async {
        let name = "locked reach: another profile's extension leaves a window on that profile's locked space"
        let other = manager.createProfile(name: "SelfTest Locked Other", icon: "person")
        let shut = manager.createSpace(
            name: "SelfTest Locked Other", icon: "lock.fill", appearance: SpacePreset.all[1].appearance, profileID: other.id)
        shut.requiresUnlock = true
        manager.selectSpace(shut, animatePosition: false)
        let locked = SpaceLock.shared.isLocked(shut)
        let before = Set(manager.allTabs.map(\.id))
        var said = "nil"
        do {
            said = try await probe.webView.callAsyncJavaScript(
                "return chrome.tabs.create({ url: 'https://ext-made.selftest.example/other', active: true }).then((tab) => { globalThis.otherTab = tab.id; return 'done' }, (error) => 'refused: ' + error.message)",
                contentWorld: .page) as? String ?? "nil"
        } catch { said = "threw \(error.localizedDescription)" }
        let made = manager.allTabs.filter { !before.contains($0.id) }
        let landed = made.allSatisfy { tab in
            manager.space(of: tab).map { $0.profileID == profile && !SpaceLock.shared.isLocked($0) } == true
        }
        let stayed = manager.currentSpace === shut
        let activated = (try? await probe.webView.callAsyncJavaScript(
            "return chrome.tabs.update(globalThis.otherTab, { active: true }).then(() => 'done', (error) => error.message)",
            contentWorld: .page)) as? String ?? "nil"
        let kept = manager.currentSpace === shut
        record(
            name, locked && said == "done" && made.count == 1 && landed && stayed && activated == "done" && kept,
            "locked \(locked), \(said) \(made.count), \(landed ? "own profile" : "ELSEWHERE"), \(stayed ? "stayed" : "JUMPED"), "
                + "activated \(activated) \(kept ? "stayed" : "JUMPED")")
        made.forEach { manager.close($0) }
        manager.deleteSpace(shut)
        manager.deleteProfile(other)
    }

    /// tabs.create aimed at a locked incognito window of the profile, from an extension allowed there
    private static func lockedIncognito(manager: TabManager, ext: InstalledExtension, probe: BrowserTab, profile: UUID) async {
        let name = "locked reach: an extension allowed in incognito can't add a tab to a locked incognito window"
        guard let parent = manager.core.profile(profile) else { return record(name, false, "no profile") }
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(true, forKey: SpaceLock.incognitoRequiresUnlockKey)
        ExtensionManager.shared.setAllowsIncognito(ext, true)
        let incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: parent)
        SpaceLock.shared.relock()
        let locked = SpaceLock.shared.isLocked(incognito.currentSpace)
        let before = incognito.currentSpace.tabs.count
        var said = "nil"
        do {
            said = try await probe.webView.callAsyncJavaScript(
                """
                const target = (await chrome.windows.getAll()).find((window) => window.incognito);
                if (!target) return 'no incognito window';
                return chrome.tabs.create({ windowId: target.id, url: 'https://ext-made.selftest.example/private', active: true })
                  .then(() => 'done', (error) => 'refused: ' + error.message);
                """, contentWorld: .page) as? String ?? "nil"
        } catch { said = "threw \(error.localizedDescription)" }
        let made = incognito.currentSpace.tabs.count - before
        record(name, locked && said.hasPrefix("refused:") && made == 0, "locked \(locked), \(said), made \(made)")
        incognito.windowWillClose()
        ExtensionManager.shared.windowDidClose(incognito)
        ExtensionManager.shared.setAllowsIncognito(ext, false)
        defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
    }
}
#endif
