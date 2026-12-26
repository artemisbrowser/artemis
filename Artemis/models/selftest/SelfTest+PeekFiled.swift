// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a page's path, loaded at a host no other test visits
    fileprivate static func filed(_ path: String) -> URL { URL(string: "https://filed.selftest.example/\(path)")! }

    /// the spaces `url` is recorded in, across every profile; nil when no profile recorded it
    fileprivate static func spaces(of url: URL, in manager: TabManager) -> Set<UUID>? {
        manager.profiles.lazy.compactMap { $0.history.entries.first { $0.url == url }?.spaces }.first
    }

    /// loads `path` in `tab` with prose long enough for the page index, and waits for a visit where one is due
    @discardableResult
    fileprivate static func visit(_ path: String, in tab: BrowserTab?, of manager: TabManager, isKept: Bool = true) async -> Set<UUID>? {
        guard let tab else { return nil }
        let url = filed(path)
        let prose = "filed\(path) " + String(repeating: "words enough to clear the floor of the index. ", count: 8)
        tab.webView.loadHTMLString("<title>\(path)</title><p>\(prose)</p>", baseURL: url)
        await settle(.seconds(10)) { tab.url == url && !tab.isLoading && (!isKept || spaces(of: url, in: manager) != nil) }
        if !isKept { try? await Task.sleep(for: .milliseconds(400)) }
        return spaces(of: url, in: manager)
    }

    fileprivate static func forgetFiled(in manager: TabManager) async {
        for profile in manager.profiles {
            let urls = profile.history.entries.map(\.url).filter { $0.host() == "filed.selftest.example" }
            profile.history.forget { $0.url.host() == "filed.selftest.example" }
            profile.archive.forget { $0.url.host() == "filed.selftest.example" }
            await profile.pageIndex.forget(urls)
        }
    }

    /// a Peek's visits, page text and jar belong to the space it was opened in, wherever the window has moved to since
    static func testPeekFiled(manager: TabManager) async {
        let defaults = UserDefaults.standard, home = manager.currentSpace, profile = manager.currentProfile
        let wasIndexing = defaults.object(forKey: FullTextIndex.enabledKey)
        defaults.set(true, forKey: FullTextIndex.enabledKey)
        let other = manager.createProfile(name: "SelfTest Filed", icon: "tray.fill")
        var made: [Space] = []
        func space(_ name: String, in profile: Profile, locks: Bool = false) -> Space {
            let space = Space(name: "SelfTest Filed \(name)", icon: "tray.fill", profileID: profile.id)
            manager.spaces.append(space)
            made.append(space)
            if locks { SpaceLock.shared.requireUnlock(for: space) }
            return space
        }
        func peek(in space: Space, from opener: BrowserTab? = nil) -> BrowserTab? {
            manager.closePeek()
            manager.selectSpace(space, animatePosition: false)
            manager.peek(URL(string: "about:blank")!, from: opener)
            manager.selectSpace(home, animatePosition: false)
            return manager.peekTab
        }
        func isIndexed(_ path: String) async -> Bool { await !profile.pageIndex.search("filed\(path)").isEmpty }

        let vault = space("Vault", in: profile, locks: true)
        let page = peek(in: vault)
        let switched = await visit("switched", in: page, of: manager)
        _ = try? await page?.webView.evaluateJavaScript("history.pushState({}, '', '/linked'); 0")
        await settle { spaces(of: filed("linked"), in: manager) != nil }
        let linked = spaces(of: filed("linked"), in: manager)
        record(
            "peek filed: after a space switch, a Peek's pages are visits of the space it was opened in",
            switched == [vault.id] && linked == [vault.id],
            "loaded \(switched == [vault.id]), followed \(linked == [vault.id])")

        let free = await visit("free", in: peek(in: home), of: manager)
        await settle(.seconds(8)) { await isIndexed("free") }
        let (lockedText, freeText) = (await isIndexed("switched"), await isIndexed("free"))
        record(
            "peek filed: a locking space's Peek adds no page text after a switch; an open space's still does",
            free == [home.id] && !lockedText && freeText,
            "open space's filed \(free == [home.id]) indexed \(freeText), locking space's indexed \(lockedText)")

        manager.selectSpace(vault, animatePosition: false)
        let favourite = manager.newTab(url: URL(string: "about:blank"), select: true)
        manager.toggleEssential(favourite)
        let fromFavourite = await visit("favourite", in: peek(in: vault, from: favourite), of: manager)
        record(
            "peek filed: a Peek opened from a favourite files under the space it was opened over",
            favourite.isEssential && fromFavourite == [vault.id])
        manager.toggleEssential(favourite)
        manager.close(favourite, files: false)

        let moving = peek(in: vault)
        let before = await visit("before", in: moving, of: manager)
        let tab = manager.promotePeek()
        let joined = await visit("joined", in: tab, of: manager)
        record(
            "peek filed: a Peek made a tab files under the space it joined from then on",
            tab != nil && tab === moving && before == [vault.id] && joined == [home.id],
            "same page \(tab === moving), before \(before == [vault.id]), after \(joined == [home.id])")
        if let tab { manager.close(tab, files: false) }

        let away = space("Away", in: other)
        let abroad = peek(in: away)
        await visit("abroad", in: abroad, of: manager)
        let inOther = other.history.entries.contains { $0.url == filed("abroad") }
        let inOwn = profile.history.entries.contains { $0.url == filed("abroad") }
        let known = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
        manager.openLink(URL(string: "about:blank")!, as: .scout, from: abroad)
        var scout: TabManager?
        await settle {
            scout = BrowserWindows.shared.allManagers.first { $0.kind == .scout && !known.contains(ObjectIdentifier($0)) }
            return scout?.selectedTab != nil
        }
        record(
            "peek filed: a Peek keeps its space's jar after a switch, for its pages and a Scout opened from it",
            abroad?.dataStore === other.dataStore && inOther && !inOwn && scout?.selectedTab?.dataStore === other.dataStore,
            "in its profile \(inOther), in the shown one \(inOwn), Scout's jar \(scout.map { $0.selectedTab?.dataStore === other.dataStore }.map(String.init) ?? "no Scout")")
        if let window = scout.flatMap({ BrowserWindows.shared.window(of: $0) }) { window.close() }

        let plain = space("Plain", in: profile), sealed = space("Sealed", in: profile, locks: true)
        let orphan = peek(in: plain)
        manager.deleteSpace(plain)
        let orphaned = await visit("orphaned", in: orphan, of: manager)
        let secret = peek(in: sealed)
        manager.deleteSpace(sealed)
        let kept = await visit("sealed", in: secret, of: manager, isKept: false)
        try? await Task.sleep(for: .seconds(2))
        let text = await isIndexed("sealed")
        record(
            "peek filed: with its space deleted a Peek files under the one on screen, or nowhere if that space asked for Touch ID",
            orphaned == [home.id] && secret?.url == filed("sealed") && kept == nil && !text,
            "plain \(orphaned == [home.id]), locking recorded \(kept != nil) indexed \(text)")
        manager.undo.undo()
        let restored = await visit("restored", in: secret, of: manager)
        record("peek filed: ⌘Z on the space's delete takes its Peek back", restored == [sealed.id])

        let hidden = TabManager(core: manager.core, kind: .incognito)
        hidden.openIncognitoSpace(parent: profile)
        hidden.peek(URL(string: "about:blank")!)
        let unseen = await visit("incognito", in: hidden.peekTab, of: manager, isKept: false)
        record(
            "peek filed: a Peek in incognito records nothing", hidden.peekTab?.url == filed("incognito") && unseen == nil)
        hidden.closePeek()
        hidden.windowWillClose()

        let glance = TabManager(core: manager.core, kind: .scout)
        let glanced = glance.openScoutSpace(on: URL(string: "about:blank")!)
        glance.openLink(URL(string: "about:blank#next")!, as: .peek, from: glanced)
        record("peek filed: ⇧-click in a Scout opens no Peek", glance.peekTab == nil)
        glance.filesScoutPage = false
        glance.windowWillClose()

        let doomed = peek(in: away)
        manager.deleteProfile(other)
        record("peek filed: deleting a profile closes a Peek in its jar", doomed != nil && manager.peekTab == nil)

        manager.closePeek()
        manager.selectSpace(home, animatePosition: false)
        for space in made { manager.spaces.removeAll { $0.id == space.id } }
        await forgetFiled(in: manager)
        if let wasIndexing { defaults.set(wasIndexing, forKey: FullTextIndex.enabledKey) }
        else { defaults.removeObject(forKey: FullTextIndex.enabledKey) }
    }

    /// a Scout's visits and its closed page belong to the space it was opened from, however many windows on
    static func testScoutFiled(manager: TabManager) async {
        let defaults = UserDefaults.standard, home = manager.currentSpace, profile = manager.currentProfile
        let wasIndexing = defaults.object(forKey: FullTextIndex.enabledKey)
        defaults.set(true, forKey: FullTextIndex.enabledKey)
        let other = manager.createProfile(name: "SelfTest Scout Filed", icon: "tray.fill")
        let blank = URL(string: "about:blank")!
        var made: [Space] = []
        func space(_ name: String, in profile: Profile, locks: Bool = false) -> Space {
            let space = Space(name: "SelfTest Scout \(name)", icon: "tray.fill", profileID: profile.id)
            manager.spaces.append(space)
            made.append(space)
            if locks { SpaceLock.shared.requireUnlock(for: space) }
            return space
        }
        /// the Scout `act` opens
        func scout(_ act: () -> Void) async -> TabManager? {
            let known = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
            var found: TabManager?
            act()
            await settle {
                found = BrowserWindows.shared.allManagers.first { $0.kind == .scout && !known.contains(ObjectIdentifier($0)) }
                return found?.selectedTab != nil
            }
            return found
        }
        func shut(_ scout: TabManager?) { scout.flatMap { BrowserWindows.shared.window(of: $0) }?.close() }
        func filedEntry(_ path: String, in profile: Profile) -> ArchiveEntry? { profile.archive.entries.first { $0.url == filed(path) } }
        func isReal(_ ids: Set<UUID>?) -> Bool { ids.map { !$0.isDisjoint(with: manager.spaces.map(\.id)) } ?? false }

        let vault = space("Vault", in: profile, locks: true)
        let opener = manager.newTab(url: nil, select: false, in: vault, opensBar: false)
        let first = await scout { manager.openLink(blank, as: .scout, from: opener) }
        let direct = await visit("direct", in: first?.selectedTab, of: manager)
        let second = await scout { if let page = first?.selectedTab { first?.openLink(blank, as: .scout, from: page) } }
        let onward = await visit("onward", in: second?.selectedTab, of: manager)
        let popup = await scout {
            guard let page = second?.selectedTab else { return }
            _ = page.onRequestNewTab?(page.webView.configuration, WKWindowFeatures())
        }
        let popped = await visit("popup", in: popup?.selectedTab, of: manager)
        manager.selectSpace(vault, animatePosition: false)
        manager.peek(blank)
        manager.selectSpace(home, animatePosition: false)
        let peeked = await scout { manager.openLink(blank, as: .scout, from: manager.peekTab) }
        let viaPeek = await visit("viapeek", in: peeked?.selectedTab, of: manager)
        manager.closePeek()
        let all = [direct, onward, popped, viaPeek].map { $0 == [vault.id] }
        record(
            "scout filed: a Scout's visits are its opener's space's, through another Scout, a popup and a Peek",
            all.allSatisfy { $0 }, "from a tab, a Scout, a popup, a Peek: \(all)")

        let free = await scout { ScoutWindow.open(blank, like: home) }
        await visit("free", in: free?.selectedTab, of: manager)
        await settle(.seconds(8)) { await !profile.pageIndex.search("filedfree").isEmpty }
        let (lockedText, freeText) = (
            await !profile.pageIndex.search("fileddirect").isEmpty, await !profile.pageIndex.search("filedfree").isEmpty)
        record(
            "scout filed: a locking space's Scout adds no page text; an open space's still does", !lockedText && freeText,
            "locking \(lockedText), open \(freeText)")

        shut(first)
        await settle { filedEntry("direct", in: profile) != nil }
        let closed = filedEntry("direct", in: profile)
        record(
            "scout filed: a closed Scout's page is archived under the space it was opened from, and locks with it",
            closed?.space == vault.id && closed.map(ArchiveStore.filed(by: [vault])) == true,
            closed.map { "its space \($0.space == vault.id)" } ?? "unfiled")
        for scout in [second, popup, peeked, free] { shut(scout) }

        let outside = await scout { ScoutWindow.open(blank) }
        let external = await visit("external", in: outside?.selectedTab, of: manager)
        shut(outside)
        await settle { filedEntry("external", in: profile) != nil }
        let entry = filedEntry("external", in: profile)
        record(
            "scout filed: a link from another app is in history and the Archive, under none of the spaces",
            external != nil && !isReal(external) && entry != nil && entry?.space == nil)

        let moving = await scout { manager.openLink(blank, as: .scout, from: opener) }
        shut(moving)
        let sent = await TabManager.openInBrowser(blank, into: home), tab = manager.selectedTab
        // a selected tab starts its load only once it is mounted
        await settle(.seconds(10)) { tab?.webView.url != nil && tab?.webView.isLoading == false }
        let moved = await visit("moved", in: tab, of: manager)
        record(
            "scout filed: a page sent from a Scout to a space is that space's from then on", moved == [home.id],
            "sent \(sent), its space \(tab.flatMap(manager.space(of:)) === home), filed in \(moved.map { "\($0.count) spaces, that one \($0.contains(home.id))" } ?? "none")")
        if let tab { manager.close(tab, files: false) }

        let away = space("Away", in: other)
        let switched = await scout { ScoutWindow.open(blank, like: away) }
        let abroad = await visit("abroad", in: switched?.selectedTab, of: manager)
        shut(switched)
        await settle { filedEntry("abroad", in: other) != nil }
        record(
            "scout filed: opened over a space in another profile, a Scout writes to that profile alone",
            abroad == [away.id] && filedEntry("abroad", in: other)?.space == away.id && filedEntry("abroad", in: profile) == nil
                && !profile.history.entries.contains { $0.url == filed("abroad") })

        let plain = space("Plain", in: profile), sealed = space("Sealed", in: profile, locks: true)
        let orphan = await scout { ScoutWindow.open(blank, like: plain) }
        manager.deleteSpace(plain)
        let orphaned = await visit("orphaned", in: orphan?.selectedTab, of: manager)
        let secret = await scout { ScoutWindow.open(blank, like: sealed) }
        let heir = await scout { if let page = secret?.selectedTab { secret?.openLink(blank, as: .scout, from: page) } }
        manager.deleteSpace(sealed)
        let kept = await visit("sealed", in: secret?.selectedTab, of: manager, isKept: false)
        let late = await scout { if let page = heir?.selectedTab { heir?.openLink(blank, as: .scout, from: page) } }
        let lateKept = await visit("late", in: late?.selectedTab, of: manager, isKept: false)
        let loaded = secret?.selectedTab?.url == filed("sealed") && late?.selectedTab?.url == filed("late")
        for scout in [orphan, secret, heir, late] { shut(scout) }
        await settle { filedEntry("orphaned", in: profile) != nil }
        let archived = [filedEntry("sealed", in: profile), filedEntry("late", in: profile)].contains { $0 != nil }
        record(
            "scout filed: with its space deleted a Scout files like a link from another app, or nowhere if that space asked for Touch ID",
            orphaned != nil && !isReal(orphaned) && filedEntry("orphaned", in: profile) != nil && loaded && kept == nil
                && lateKept == nil && !archived,
            "plain \(orphaned != nil), locking recorded \(kept != nil) \(lateKept != nil), archived \(archived)")

        let hidden = TabManager(core: manager.core, kind: .incognito)
        hidden.openIncognitoSpace(parent: profile)
        let unseen = hidden.newTab(url: nil, select: true, opensBar: false)
        let signIn = await scout {
            _ = ScoutWindow.openPopup(
                configuration: unseen.webView.configuration, features: WKWindowFeatures(), like: hidden.currentSpace)
        }
        let unrecorded = await visit("signin", in: signIn?.selectedTab, of: manager, isKept: false)
        let shown = signIn?.selectedTab?.url == filed("signin")
        shut(signIn)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "scout filed: a sign-in popup from an incognito window records and archives nothing",
            shown && unrecorded == nil && filedEntry("signin", in: profile) == nil)
        hidden.windowWillClose()

        manager.close(opener, files: false)
        manager.selectSpace(home, animatePosition: false)
        await forgetFiled(in: manager)
        for space in made { manager.spaces.removeAll { $0.id == space.id } }
        manager.deleteProfile(other)
        if let wasIndexing { defaults.set(wasIndexing, forKey: FullTextIndex.enabledKey) }
        else { defaults.removeObject(forKey: FullTextIndex.enabledKey) }
    }
}
#endif
