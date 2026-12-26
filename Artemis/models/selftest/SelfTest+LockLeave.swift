// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// A locked space's page is never drawn under what a switch to or from a split goes to, nor given a web view
    /// while it sleeps. A favourite open over the locked space still shows and takes part in the fade.
    static func testLockLeave(manager: TabManager) async {
        // the locked spaces are never beside the one they are left for, whose neighbours load by themselves
        let vaultSplit = 0, vaultPage = 1, page = 2, split = 3, other = 4
        guard let painted = await PaintedSpaces("Lock leave", count: 5, manager: manager),
            let card = manager.pageStack.map({ $0.convert($0.bounds, to: nil) })
        else { return record("lock leave: the window is up and the pages are served", false) }
        let spaces = painted.spaces, favourite = painted.tabs[other]
        let asksOwner = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        manager.toggleEssential(favourite)
        defer {
            OwnerUnlock.check = asksOwner
            for space in spaces { space.requiresUnlock = false }
            manager.removeEssential(favourite)
            painted.remove()
        }

        func arrive(_ n: Int) async {
            manager.selectSpace(spaces[n])
            try? await Task.sleep(for: .milliseconds(1000))
        }
        func tile(_ tabs: [BrowserTab], in n: Int) {
            let panes = tabs.map { SplitNode.Child(node: .leaf(id: UUID(), tab: $0.id), ratio: 1) }
            spaces[n].splitGroups = [SplitGroup(root: .split(id: UUID(), axis: .columns, children: panes))]
        }
        /// a tab restored and never opened, in a space's own paint, wired as every restored tab is: unwired it isn't
        /// `isLockedAway`
        func sleeper(in n: Int) -> BrowserTab {
            let tab = BrowserTab(restoring: painted.tabs[n].url!, pinned: false)
            manager.wire(tab)
            spaces[n].tabs.append(tab)
            spaces[n].normalizeTree()
            return tab
        }
        for n in [vaultSplit, split] {
            await arrive(n)
            let second = sleeper(in: n)
            tile([painted.tabs[n], second], in: n)
            manager.selectedTabID = painted.tabs[n].id
            await settle { second.url != nil && !second.isLoading }
        }

        /// the share of a row of the card in a space's paint, a quarter of the way down, clear of the lock's button
        func share(of n: Int) -> Double {
            let bytes = painted.pixels(CGRect(x: card.minX.rounded(), y: (card.maxY - card.height / 4).rounded(), width: card.width.rounded(), height: 1))
            let near = stride(from: 0, to: bytes.count, by: 4).count { at in
                let off = SIMD3(Double(bytes[at]), Double(bytes[at + 1]), Double(bytes[at + 2])) - PaintedSpaces.paints[n]
                return (off * off).sum() < 40 * 40
            }
            return bytes.isEmpty ? 1 : Double(near) * 4 / Double(bytes.count)
        }
        func shows(_ tab: BrowserTab) -> Bool { tab.madeWebView.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } == true }

        /// locks `vault` with its page or split shown, `leave`s it for paint `next`, and samples until all is at rest
        func check(_ name: String, vault: Int, for next: Int, _ leave: () -> Void) async {
            spaces[vault].requiresUnlock = false
            await arrive(vault)
            let open = share(of: vault)
            spaces[vault].requiresUnlock = true
            try? await Task.sleep(for: .milliseconds(500))
            let locked = share(of: vault), pages = spaces[vault].tabs
            var most = 0.0, samples = 0, drawn = 0, last = 0
            leave()
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < 0.7 {
                let seen = share(of: vault), mounted = pages.contains(where: shows)
                (most, samples) = (max(most, seen), samples + 1)
                if seen > 0 || mounted { (drawn, last) = (drawn + 1, Int((CACurrentMediaTime() - began) * 1000)) }
                try? await Task.sleep(for: .milliseconds(4))
            }
            let landed = share(of: next)
            record(
                "lock leave: \(name) never shows the locked page",
                open > 0.9 && locked == 0 && samples > 20 && drawn == 0 && landed > 0.9,
                String(
                    format: "unlocked %.2f of the row, locked %.2f, then %d of %d samples, the last at %d ms, at most %.2f; landed %.2f",
                    open, locked, drawn, samples, last, most, landed))
        }
        await check("a locked split left for a page", vault: vaultSplit, for: page) { manager.selectSpace(spaces[page]) }
        await check("a locked page left for a split", vault: vaultPage, for: split) { manager.selectSpace(spaces[split]) }
        let entered = share(of: split)
        await arrive(page)
        await arrive(split)
        let rest = share(of: split)
        record(
            "lock leave: a split entered from a locked space rests with its gaps open", rest > 0.9 && rest < 0.995 && abs(entered - rest) < 0.005,
            String(format: "%.3f of the row, %.3f when entered from a page", entered, rest))
        await check("a favourite opened over a locked split", vault: vaultSplit, for: other) { manager.selectedTabID = favourite.id }

        /// the locked space's pages asleep, as restored at launch: leaving it makes none a web view
        func checkAsleep(_ name: String, vault: Int, sleepers: Int, for next: Int) async {
            await arrive(next)
            let asleep = (0..<sleepers).map { _ in sleeper(in: vault) }
            if sleepers > 1 { tile(asleep, in: vault) }
            manager.selectSpace(spaces[vault])
            manager.selectedTabID = asleep[0].id
            try? await Task.sleep(for: .milliseconds(1000))
            let before = asleep.filter { $0.madeWebView != nil }.count, chosen = manager.selectedTab === asleep[0]
            await arrive(next)
            let made = asleep.filter { $0.madeWebView != nil }.count, landed = share(of: next)
            record(
                "lock leave: \(name) makes its sleeping pages no web view",
                SpaceLock.shared.isLocked(spaces[vault]) && chosen && before == 0 && made == 0 && landed > 0.9,
                "chosen \(chosen), made while locked \(before), then \(made) of \(sleepers), landed \(landed)")
        }
        await checkAsleep("a locked split left for a page", vault: vaultSplit, sleepers: 2, for: page)
        await checkAsleep("a locked page left for a split", vault: vaultPage, sleepers: 1, for: split)

        /// a switch between the split and the favourite open over the locked page: at every sample the one, the other or their blend
        func checkFavourite(_ name: String, from: Int, to: Int, space: Int) async {
            let start = PaintedSpaces.paints[from], across = PaintedSpaces.paints[to] - start
            let spot = CGRect(x: (card.minX + card.width / 4).rounded(), y: (card.maxY - card.height / 4).rounded(), width: 1, height: 1)
            let left = share(of: from)
            var mixed = 0, off = 0.0, samples = 0
            manager.selectSpace(spaces[space])
            let began = CACurrentMediaTime()
            while CACurrentMediaTime() - began < 0.7 {
                let bytes = painted.pixels(spot)
                guard bytes.count >= 4 else { break }
                let colour = SIMD3(Double(bytes[0]), Double(bytes[1]), Double(bytes[2])) - start
                let along = max(0, min(1, (colour * across).sum() / (across * across).sum())), miss = colour - across * along
                (off, samples) = (max(off, (miss * miss).sum().squareRoot()), samples + 1)
                if along > 0.1, along < 0.9 { mixed += 1 }
                try? await Task.sleep(for: .milliseconds(4))
            }
            let landed = share(of: to)
            record(
                "lock leave: \(name) is one fade between the two",
                SpaceLock.shared.isLocked(spaces[vaultPage]) && left > 0.9 && samples > 20 && mixed >= 2 && off < 40 && landed > 0.9,
                String(format: "from %.2f of the row, %d of %d samples mixed, at most %.0f off their blend, landed %.2f", left, mixed, samples, off, landed))
        }
        await arrive(vaultPage)
        manager.selectedTabID = favourite.id
        try? await Task.sleep(for: .milliseconds(500))
        await checkFavourite("a favourite over a locked space left for a split", from: other, to: split, space: split)
        await arrive(split)
        await checkFavourite("a split left for a favourite over a locked space", from: split, to: other, space: vaultPage)
    }
}
#endif
