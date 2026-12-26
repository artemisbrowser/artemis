// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a tab on another profile than its space's: off changes nothing, on it browses in that profile's
    /// jar and keeps it through moves and space changes, and a gone profile restores to the space's
    static func testTabProfiles(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasOn = defaults.object(forKey: TabProfiles.key)
        defaults.set(false, forKey: TabProfiles.key)
        let home = manager.currentSpace
        let homeSelected = home.selectedTabID
        let other = manager.createProfile(name: "SelfTest Tab Profile", icon: "briefcase")
        let third = manager.createProfile(name: "SelfTest Third Profile", icon: "star")
        let scratch = manager.createSpace(
            name: "Tab Profiles", icon: "circle", appearance: home.appearance, profileID: Profile.defaultID)
        manager.isCommandBarVisible = false
        let roundTrip = AppStorageLocation.file("tab-profiles-selftest.json")
        defer {
            defaults.set(false, forKey: TabProfiles.key)
            manager.endTabProfiles()
            manager.deleteSpace(scratch)
            manager.deleteProfile(other)
            manager.deleteProfile(third)
            if let wasOn { defaults.set(wasOn, forKey: TabProfiles.key) } else { defaults.removeObject(forKey: TabProfiles.key) }
            try? FileManager.default.removeItem(at: roundTrip)
            home.selectedTabID = homeSelected
            manager.selectSpace(home)
        }
        func page(_ title: String) async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: false, in: scratch)
            let url = URL(string: "https://tabprofiles.selftest.example/\(title.lowercased())")!
            tab.webView.loadHTMLString("<html><title>\(title)</title><body>\(title)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading && tab.title == title }
            return tab
        }
        /// keys sorted: the plain encoder's key order can differ between encodes of equal data
        func spaceBytes(sorted: Bool = true) -> Data? {
            let encoder = JSONEncoder()
            if sorted { encoder.outputFormatting = .sortedKeys }
            return manager.sessionSnapshot().spaces.first { $0.id == scratch.id }.flatMap { try? encoder.encode($0) }
        }
        /// the space's keys, and its tabs' as tabs.<key>, that differ between two encodings
        func changed(_ a: Data?, _ b: Data?) -> String {
            func object(_ data: Data?) -> [String: Any] {
                data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            }
            func keys(_ x: [String: Any], _ y: [String: Any], _ prefix: String) -> [String] {
                Set(x.keys).union(y.keys).filter { !NSArray(object: x[$0] ?? NSNull()).isEqual(to: [y[$0] ?? NSNull()]) }
                    .flatMap { key -> [String] in
                        guard key == "tabs", let xs = x[key] as? [[String: Any]], let ys = y[key] as? [[String: Any]],
                            xs.count == ys.count
                        else { return [prefix + key] }
                        return zip(xs, ys).flatMap { keys($0, $1, "tabs.") }
                    }
            }
            return Set(keys(object(a), object(b), "")).sorted().joined(separator: ",")
        }
        func menu(_ tab: BrowserTab) -> [String] {
            TabMenu(tab: tab, tabManager: manager).entries.tidied.map { $0.isDivider ? "—" : $0.title }
        }

        // off: nothing in the menu, the session or the folder differs
        let quiet = await page("Quiet")
        quiet.hibernate()
        try? await Task.sleep(for: .milliseconds(300))
        let menuOff = menu(quiet)
        let bytesOff = spaceBytes()
        let plainStable = spaceBytes(sorted: false) == spaceBytes(sorted: false)
        defaults.set(true, forKey: TabProfiles.key)
        let offered = menu(quiet).contains("Change Profile")
        manager.changeProfile(of: [quiet], to: other.id)
        let moved = quiet.profileID == other.id
        let bytesOn = spaceBytes()
        manager.saveNow()
        let filed = FileManager.default.fileExists(atPath: TabProfiles.fileURL.path)
        defaults.set(false, forKey: TabProfiles.key)
        manager.endTabProfiles()
        let fileGone = !FileManager.default.fileExists(atPath: TabProfiles.fileURL.path)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "tab profiles: off leaves the menu, the session file and the row as before, and writes no file",
            !menuOff.contains("Change Profile") && offered && moved && bytesOff != nil && bytesOn == bytesOff
                && filed && fileGone && spaceBytes() == bytesOff && menu(quiet) == menuOff
                && quiet.profileID == scratch.profileID,
            "offered \(offered) · moved \(moved) · same bytes on \(bytesOn == bytesOff) [\(changed(bytesOff, bytesOn))] off \(spaceBytes() == bytesOff) [\(changed(bytesOff, spaceBytes()))] · plain encodes alike \(plainStable) · filed \(filed) gone \(fileGone) · menu \(menu(quiet) == menuOff)")

        // the jar is the other profile's: its cookie reaches the page, and the page's lands there
        defaults.set(true, forKey: TabProfiles.key)
        let tag = UUID().uuidString.prefix(8).lowercased()
        let otherJar = other.dataStore.httpCookieStore
        let mainJar = WKWebsiteDataStore.default().httpCookieStore
        if let preset = HTTPCookie(properties: [
            .domain: "tabprofiles.selftest.example", .path: "/", .name: "tpin\(tag)", .value: "1", .secure: "TRUE",
        ]) {
            await otherJar.setCookie(preset)
        }
        let jarTab = await page("Jar")
        manager.changeProfile(of: [jarTab], to: other.id)
        let jarURL = URL(string: "https://tabprofiles.selftest.example/jar")!
        jarTab.webView.loadHTMLString("<html><title>Jar</title><body>j</body></html>", baseURL: jarURL)
        await settle { jarTab.url == jarURL && !jarTab.isLoading }
        let seen = (try? await jarTab.webView.evaluateJavaScript(
            "document.cookie = 'tpout\(tag)=1; path=/; secure'; document.cookie")) as? String ?? ""
        await settle { await otherJar.allCookies().contains { $0.name == "tpout\(tag)" } }
        let inOther = await otherJar.allCookies().contains { $0.name == "tpout\(tag)" }
        let inMain = await mainJar.allCookies().contains { $0.name.hasSuffix(tag) }
        record(
            "tab profiles: a changed tab browses in the other profile's cookie jar, not its space's",
            jarTab.profileID == other.id && jarTab.webView.configuration.websiteDataStore === other.dataStore
                && seen.contains("tpin\(tag)") && inOther && !inMain,
            "profile \(jarTab.profileID == other.id) · page sees \(seen) · lands in other \(inOther) · main \(inMain)")

        // moves and space changes keep the tab's own profile, and the saved file says the same
        let kept = await page("Kept")
        let plain = await page("Plain")
        manager.changeProfile(of: [kept], to: other.id)
        manager.moveTab(kept, toSpace: home)
        let afterMove = kept.profileID == other.id
        manager.moveTab(kept, toSpace: scratch)
        try? await Task.sleep(for: .milliseconds(200))
        manager.setProfile(third.id, for: scratch)
        let afterSpace = kept.profileID == other.id && plain.profileID == third.id
        try? await Task.sleep(for: .milliseconds(200))
        manager.undo.undo()
        try? await Task.sleep(for: .milliseconds(100))
        let afterBack = scratch.profileID == Profile.defaultID && kept.profileID == other.id
            && plain.profileID == Profile.defaultID
        TabProfiles.save(manager.profileOverrides(), to: roundTrip, now: true)
        let stores = TabProfiles.restoredStores(live: Set(manager.profiles.map(\.id)), from: roundTrip)
        let rebuilt = manager.sessionSnapshot().spaces.first { $0.id == scratch.id }
            .map { TabManager.makeSpace(from: $0, tabStores: stores) }
        let restoredKept = rebuilt?.tabs.first { $0.id == kept.id }?.profileID
        let restoredPlain = rebuilt?.tabs.first { $0.id == plain.id }?.profileID
        record(
            "tab profiles: a changed tab keeps its profile through a move, a space's profile change and a restore",
            afterMove && afterSpace && afterBack && restoredKept == other.id && restoredPlain == Profile.defaultID,
            "move \(afterMove) · space \(afterSpace) · back \(afterBack) · restored \(restoredKept == other.id)/\(restoredPlain == Profile.defaultID)")

        // what a tab on its own profile opens stays on it
        let opener = await page("Opener")
        manager.changeProfile(of: [opener], to: other.id)
        manager.selectSpace(scratch)
        manager.selectedTabID = opener.id
        let link = URL(string: "https://opened.selftest.example/")!
        manager.openLink(link, as: .peek, from: opener)
        let peeked = manager.peekTab?.dataStore === other.dataStore
        let promoted = manager.promotePeek()
        let stays = promoted?.dataStore === other.dataStore && promoted.map { manager.space(of: $0) === scratch } == true
        let known = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
        manager.openLink(link, as: .scout, from: opener)
        await settle { BrowserWindows.shared.allManagers.contains { !known.contains(ObjectIdentifier($0)) } }
        let scout = BrowserWindows.shared.allManagers.first { !known.contains(ObjectIdentifier($0)) }
        let scouted = scout?.selectedTab?.dataStore === other.dataStore && scout?.currentSpace.profileID == other.id
        scout.flatMap(BrowserWindows.shared.window(of:))?.close()
        manager.selectedTabID = opener.id
        manager.togglePin(opener)
        opener.pinnedURL = URL(string: "https://tabprofiles.selftest.example/home")!
        let before = Set(scratch.tabs.map(\.id)), off = opener.isOffPinnedURL
        manager.separateFromPinned(opener)
        let split = scratch.tabs.first { !before.contains($0.id) }
        let separated = split?.dataStore === other.dataStore
        record(
            "tab profiles: a Peek, a Peek made a tab, a Scout and Separate from Pinned keep the opener's own profile",
            peeked && stays && scouted && off && separated,
            "peek \(peeked) · made a tab \(stays) · scout \(scouted) · off its pin \(off) · separated \(separated)")

        // a saved profile that no longer exists restores to the space's, and no jar is made for it
        let gone = UUID()
        TabProfiles.save([plain.id: gone, kept.id: other.id], to: roundTrip, now: true)
        let survivors = TabProfiles.restoredStores(live: Set(manager.profiles.map(\.id)), from: roundTrip)
        let back = manager.sessionSnapshot().spaces.first { $0.id == scratch.id }
            .map { TabManager.makeSpace(from: $0, tabStores: survivors) }
        let fellBack = back?.tabs.first { $0.id == plain.id }?.profileID
        let jars = await WKWebsiteDataStore.allDataStoreIdentifiers
        record(
            "tab profiles: a tab saved on a deleted profile comes back on its space's, with no jar made for it",
            survivors[plain.id] == nil && survivors[kept.id] === other.dataStore && fellBack == scratch.profileID
                && !jars.contains(gone),
            "fell back \(fellBack == scratch.profileID) · kept \(survivors[kept.id] === other.dataStore) · jar made \(jars.contains(gone))")
    }
}
#endif
