// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import CryptoKit
import WebKit

extension SelfTest {
    /// a tab reopened or redone browses as it did before it closed, or not at all once its profile is gone
    static func testReopenKeepsState(manager: TabManager) async {
        guard let served = serveLoopback("<title>Kept state</title>") else {
            return record("reopen state: a loopback server starts", false)
        }
        let base = URL(string: "http://127.0.0.1:\(served.port)/")!
        let defaults = UserDefaults.standard
        let wasOn = defaults.object(forKey: TabProfiles.key)
        defaults.set(true, forKey: TabProfiles.key)
        let home = manager.currentSpace, homeSelected = home.selectedTabID
        let other = manager.createProfile(name: "SelfTest Reopen", icon: "briefcase")
        let doomed = manager.createProfile(name: "SelfTest Doomed", icon: "star")
        func space(_ name: String, _ profile: Profile.ID) -> Space {
            manager.createSpace(name: name, icon: "circle", appearance: home.appearance, profileID: profile)
        }
        let doomedSpace = space("Doomed", doomed.id), scratch = space("Reopen", Profile.defaultID)
        manager.isCommandBarVisible = false
        manager.closedTabs.removeAll()
        defer {
            close(served.socket)
            manager.closedTabs.removeAll()
            defaults.set(false, forKey: TabProfiles.key)
            manager.endTabProfiles()
            manager.deleteSpace(doomedSpace)
            manager.deleteSpace(scratch)
            manager.deleteProfile(other)
            if let wasOn { defaults.set(wasOn, forKey: TabProfiles.key) } else { defaults.removeObject(forKey: TabProfiles.key) }
            home.selectedTabID = homeSelected
            manager.selectSpace(home)
        }
        func page(_ path: String, in space: Space, as profile: Profile? = nil) async -> BrowserTab {
            let tab = manager.newTab(
                url: base.appending(path: path), select: false, in: space, browsingIn: profile?.dataStore)
            await settle { tab.url != nil && !tab.isLoading }
            return tab
        }
        func state(_ tab: BrowserTab?) -> String {
            guard let tab else { return "no tab" }
            let jar = tab.dataStore === other.dataStore && tab.webView.configuration.websiteDataStore === other.dataStore
            let landing = tab.homeLanding?.path() ?? "nil"
            return "own profile \(tab.profileID == other.id && jar) · loaded \(tab.keepsLoaded) · landing \(landing)"
        }
        let landing = base.appending(path: "landing")
        let whole = "own profile true · loaded true · landing /landing"

        let own = await page("own", in: scratch, as: other)
        manager.togglePin(own)
        own.keepsLoaded = true
        own.homeLanding = landing
        let before = state(own)
        manager.close(own)
        let after = state(manager.reopenLastClosedTab())
        record(
            "reopen state: ⇧⌘T keeps a pin's own profile, Keep Tab Loaded and landing address",
            before == whole && after == whole, "before: \(before); after: \(after)")

        manager.undo.removeAllActions()
        let made = manager.recordingLayout("Add") {
            let tab = manager.newTab(
                url: base.appending(path: "redo"), select: false, in: scratch, browsingIn: other.dataStore)
            manager.togglePin(tab)
            return tab.id
        }
        func live() -> BrowserTab? { scratch.tabs.first { $0.id == made } }
        await settle { live()?.url != nil && live()?.isLoading == false }
        live()?.keepsLoaded = true
        live()?.homeLanding = landing
        let first = state(live())
        try? await Task.sleep(for: .milliseconds(200))
        manager.undo.undo()
        let undone = live() == nil
        try? await Task.sleep(for: .milliseconds(200))
        manager.undo.redo()
        let redone = state(live())
        record(
            "reopen state: undo then redo of an added pin keeps the same three",
            first == whole && undone && redone == whole, "before: \(first); undone \(undone); after: \(redone)")

        let count = manager.closedTabs.count
        let hidden = manager.newTab(
            url: base.appending(path: "private"), select: false, in: scratch, browsingIn: .nonPersistent())
        await settle { hidden.url != nil && !hidden.isLoading }
        let isPrivate = hidden.isPrivate
        manager.close(hidden)
        record(
            "reopen state: a private page leaves no closed-tab record",
            isPrivate && manager.closedTabs.count == count, "private \(isPrivate), \(count) → \(manager.closedTabs.count)")

        // its space deleted, a tab comes back in the window's space, on the profile it browsed as or not at all
        for isOn in [true, false] {
            defaults.set(isOn, forKey: TabProfiles.key)
            manager.closedTabs.removeAll()
            let gone = space("Gone", other.id)
            let mine = await page("mine", in: scratch), stray = await page("stray", in: gone)
            let onOther = stray.profileID == other.id
            manager.close(mine)
            manager.close(stray)
            manager.selectSpace(scratch)
            manager.deleteSpace(gone)
            let next = manager.reopenLastClosedTab()
            record(
                isOn
                    ? "reopen state: a deleted space's tab comes back on the profile it browsed as"
                    : "reopen state: with tab profiles off, a deleted space's tab is passed over for the next one",
                onOther && (isOn ? next?.id == stray.id && state(next).hasPrefix("own profile true") : next?.id == mine.id),
                "on it \(onOther) · got \(next?.id == stray.id ? "stray" : next?.id == mine.id ? "mine" : "neither") · \(state(next))")
        }
        defaults.set(true, forKey: TabProfiles.key)

        // newest first: a removed favourite, a tab of a space on the profile, a tab on it by choice, then a plain one
        manager.closedTabs.removeAll()
        let plain = await page("plain", in: scratch)
        let chosen = await page("chosen", in: scratch, as: doomed)
        let housed = await page("housed", in: doomedSpace)
        let onDoomed = chosen.profileID == doomed.id && housed.profileID == doomed.id
        for tab in [plain, chosen, housed] { manager.close(tab) }
        manager.closedTabs.insert(
            ClosedTab(
                id: UUID(), url: base.appending(path: "favourite"), title: "Favourite", spaceID: doomedSpace.id,
                folderID: nil, folderName: nil, index: 0, isPinned: false, pinnedURL: nil, customName: nil,
                interactionState: nil, closedAt: Date(), act: ClosedAct(name: "Remove Favourite"), profileID: doomed.id),
            at: 0)
        manager.deleteProfile(doomed)
        let back = manager.reopenLastClosedTab()
        record(
            "reopen state: with their profile deleted, its tabs and favourite are passed over for the next one",
            onDoomed && back?.id == plain.id && !manager.canReopenClosed,
            "on it \(onDoomed) · got \(back?.lastAttemptedURL?.path() ?? "nothing") · more \(manager.canReopenClosed)")
        let leftovers = manager.closedTabs.compactMap { manager.reopen($0) }
        record(
            "reopen state: picked from a list, none of them opens in another profile", leftovers.isEmpty,
            leftovers.map { $0.lastAttemptedURL?.path() ?? "?" }.joined(separator: ", "))
    }

    /// a page waiting on a conditional passkey hears a refusal as it closes, and keeps waiting through a promotion
    static func testPasskeyClose(manager: TabManager) async {
        let origin = "https://selftest.example"
        let saved = SavedPasskey(
            id: "selftest-close", rpID: "selftest.example", userHandle: Data("selftest".utf8).base64URL,
            userName: "selftest", displayName: "", created: Date(), enclave: false,
            profileID: PasswordStore.stored(manager.currentProfile.id))
        _ = PasswordStore.shared.add(saved, key: P256.Signing.PrivateKey().rawRepresentation)
        defer { PasswordStore.shared.delete(saved) }
        func isWaiting(_ tab: BrowserTab) -> Bool { !PasskeyBridge.shared.offered(to: origin, in: tab).isEmpty }
        func ask(in tab: BrowserTab) async -> Bool {
            await load(tab, html: """
                <html><body><script>
                navigator.credentials.get({ mediation: "conditional", publicKey: { challenge: new Uint8Array(32) } })
                  .then(() => window.__waited = "resolved", e => window.__waited = e.name);
                </script></body></html>
                """)
            await settle(.seconds(5)) { isWaiting(tab) }
            return isWaiting(tab)
        }
        /// what the page itself heard, read in the second before a dropped page is closed for good
        func heard(_ page: WKWebView) async -> String {
            var answer = "nothing"
            await settle(.milliseconds(700)) {
                answer = (try? await page.evaluateJavaScript("window.__waited || 'nothing'")) as? String ?? "gone"
                return answer != "nothing"
            }
            return answer
        }
        func check(_ name: String, _ tab: BrowserTab, waited: Bool, close: () -> Void) async {
            let page = tab.webView
            close()
            let answer = await heard(page), still = isWaiting(tab)
            record(
                "passkeys: \(name) refuses the request waiting in it", waited && !still && answer == "NotAllowedError",
                "waited \(waited), still waiting \(still), page heard \(answer)")
            PasskeyBridge.shared.answer(nil, for: tab.id)
        }
        let blank = URL(string: "about:blank")!

        manager.peek(blank)
        if let peek = manager.peekTab {
            let waited = await ask(in: peek)
            await check("closing a Peek", peek, waited: waited) { manager.closePeek() }
        } else {
            record("passkeys: a Peek opens", false)
        }

        let window = ScoutWindow.open(blank)
        await settle { BrowserWindows.shared.manager(for: window)?.selectedTab != nil }
        if let tab = BrowserWindows.shared.manager(for: window)?.selectedTab {
            let waited = await ask(in: tab)
            await check("closing a Scout window", tab, waited: waited) { window.close() }
        } else {
            record("passkeys: a Scout window opens", false)
        }

        manager.peek(blank)
        if let peek = manager.peekTab {
            let waited = await ask(in: peek)
            let promoted = manager.promotePeek()
            try? await Task.sleep(for: .milliseconds(300))
            record(
                "passkeys: a Peek made a tab keeps its request waiting", waited && promoted === peek && isWaiting(peek),
                "waited \(waited), same page \(promoted === peek), still waiting \(isWaiting(peek))")
            await check("closing a tab", peek, waited: isWaiting(peek)) { manager.close(peek) }
        } else {
            record("passkeys: a second Peek opens", false)
        }

        let previous = manager.selectedTabID
        /// whether the page's web view goes within 10 s of its tab falling asleep
        func freed(asking: Bool) async -> (ready: Bool, freed: Bool) {
            let tab = manager.newTab(url: blank, select: false)
            defer { manager.close(tab, files: false) }
            let ready = asking ? await ask(in: tab) : true
            if !asking { await load(tab, html: "<html><body>Quiet</body></html>") }
            weak var page: WKWebView?
            page = tab.webView
            tab.hibernate()
            let slept = tab.isHibernated
            await settle(.seconds(10)) { page == nil }
            return (ready && slept, page == nil)
        }
        let quiet = await freed(asking: false), asking = await freed(asking: true)
        manager.selectedTabID = previous
        record(
            "passkeys: a tab put to sleep frees the page whose request was waiting",
            quiet.ready && quiet.freed && asking.ready && asking.freed,
            "without a request \(quiet), with one \(asking)")
    }

    /// `window.close()` does to a pin what ⌘W does, and still closes a page that was never pinned
    static func testPageClosesItself(manager: TabManager) async {
        guard let served = serveLoopback("<title>Closes itself</title>") else {
            return record("self-close: a loopback server starts", false)
        }
        let previous = manager.selectedTabID
        let space = manager.currentSpace
        var made: [BrowserTab] = []
        defer {
            close(served.socket)
            for tab in made where space.tabs.contains(where: { $0 === tab }) { manager.close(tab, files: false) }
            manager.selectedTabID = previous
        }
        let base = URL(string: "http://127.0.0.1:\(served.port)/")!
        func page(_ path: String, pinned: Bool) async -> BrowserTab {
            let tab = manager.newTab(url: base.appending(path: path), select: true)
            made.append(tab)
            await settle { tab.url != nil && !tab.isLoading }
            if pinned { manager.togglePin(tab) }
            manager.selectedTabID = tab.id
            return tab
        }
        func outcome(_ tab: BrowserTab) -> String {
            guard space.tabs.contains(where: { $0 === tab }) else { return "removed" }
            let atHome = tab.pinnedURL != nil && tab.pendingURL == tab.pinnedURL
            let place = manager.selectedTabID == tab.id ? "selected" : "not selected"
            return "\(tab.isPinned ? "pin" : "tab") \(atHome ? "asleep at home" : "open") \(place)"
        }
        func closeFromPage(_ tab: BrowserTab) async -> String {
            let open = outcome(tab)
            _ = try? await tab.webView.evaluateJavaScript("window.close(); 1")
            await settle(.seconds(2)) { outcome(tab) != open }
            return outcome(tab)
        }

        let byKey = await page("key", pinned: true)
        manager.closeSelectedTab()
        await settle(.seconds(4)) { byKey.pendingURL != nil }
        let expected = outcome(byKey)
        let asked = await page("asked", pinned: true)
        asked.onRequestClose?()
        record(
            "self-close: a pinned page that asks to close is left as ⌘W leaves it",
            expected == "pin asleep at home not selected" && outcome(asked) == expected,
            "⌘W: \(expected); page: \(outcome(asked))")

        let fresh = await page("fresh", pinned: true)
        let freshEnd = await closeFromPage(fresh)
        record("self-close: window.close() in a pin never removes the pin", freshEnd != "removed", freshEnd)
        let woken = await page("woken", pinned: true)
        woken.hibernate()
        let slept = woken.isHibernated
        woken.activateIfNeeded()
        await settle { woken.webView.url != nil && !woken.isLoading }
        let entries = woken.webView.backForwardList.backList.count + 1
        let wokenEnd = await closeFromPage(woken)
        record(
            "self-close: nor in a pin back from its saved session", slept && wokenEnd != "removed",
            "slept \(slept), \(entries) history entry, \(wokenEnd)")

        let left = await page("left", pinned: true), right = await page("right", pinned: true)
        if manager.createSplit([left, right]) != nil {
            manager.selectedTabID = left.id
            left.onRequestClose?()
            let group = space.splitGroup(containing: left.id)
            record(
                "self-close: a pane of a pinned split goes to its pin alone, and the split stays",
                outcome(left).hasPrefix("pin asleep at home") && outcome(right).hasPrefix("pin open")
                    && group?.tabIDs.contains(right.id) == true,
                "asked: \(outcome(left)); beside it: \(outcome(right)); split \(group?.tabIDs.count ?? 0) panes")
        } else {
            record("self-close: two pins split", false)
        }

        let favourite = await page("favourite", pinned: false)
        manager.toggleEssential(favourite)
        manager.focus(favourite)
        let wasOpen = favourite.isEssential && favourite.pendingURL == nil
        favourite.onRequestClose?()
        let kept = manager.essentials.contains { $0 === favourite }
        record(
            "self-close: a favourite stays in the grid, asleep", wasOpen && kept && favourite.pendingURL != nil,
            "open \(wasOpen), kept \(kept), asleep \(favourite.pendingURL != nil)")
        manager.removeEssential(favourite)

        let loose = await page("loose", pinned: false)
        let archived = manager.archive.entries.count
        loose.onRequestClose?()
        record(
            "self-close: a page never pinned still closes, and is not archived",
            outcome(loose) == "removed" && manager.archive.entries.count == archived, outcome(loose))

        /// a Peek of `path`, moved on to a second page if `browsed`
        func peek(_ path: String, browsed: Bool = false) async -> BrowserTab? {
            manager.closePeek()
            manager.peek(base.appending(path: path))
            guard let peek = manager.peekTab else { return nil }
            await settle { peek.url != nil && !peek.isLoading }
            if browsed { await browse(peek) }
            return peek
        }
        func browse(_ tab: BrowserTab) async {
            tab.load(base.appending(path: "further"))
            await settle { tab.url?.lastPathComponent == "further" && !tab.isLoading }
        }
        func depth(_ tab: BrowserTab?) -> Int { (tab?.webView.backForwardList.backList.count ?? -1) + 1 }
        defer { manager.closePeek() }
        let glance = await peek("glance")
        let single = depth(glance)
        _ = try? await glance?.webView.evaluateJavaScript("window.close(); 1")
        await settle { manager.peekTab == nil }
        record(
            "self-close: window.close() closes a Peek", single == 1 && manager.peekTab == nil,
            "\(single) history entry, open \(manager.peekTab != nil)")

        let tab = await page("browsed", pinned: false)
        await browse(tab)
        let roamed = await peek("roamed", browsed: true)
        let deep = [depth(tab), depth(roamed)]
        for each in [tab, roamed] { _ = try? await each?.webView.evaluateJavaScript("window.close(); 1") }
        try? await Task.sleep(for: .seconds(1))
        record(
            "self-close: a page no script opened, with somewhere to go back to, can close neither its tab nor its Peek",
            deep == [2, 2] && outcome(tab) != "removed" && roamed != nil && manager.peekTab === roamed,
            "entries \(deep), tab \(outcome(tab)), Peek open \(manager.peekTab != nil)")
        note("self-close: WebKit let a pin close itself: fresh \(freshEnd), from its session \(wokenEnd)")
    }
}
#endif
