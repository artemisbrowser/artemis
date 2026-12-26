// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    enum ProfileDeleteCase: String { case profilesOnly, oneSpace, oneProfile, burst, afterQuickSwitches }

    static func testAccentSpaceHold() {
        var kept = EnvironmentValues()
        weak var gone: Space?
        var read = false
        do {
            let space = Space(name: "SelfTest Accent", icon: "star", appearance: SpaceAppearance(), profileID: Profile.defaultID)
            kept.accentSpace = space
            (gone, read) = (space, kept.accentSpace === space)
        }
        record(
            "spaces: a view environment that outlives its panel doesn't keep the space", read && gone == nil,
            "read back \(read), space gone \(gone == nil)")
    }

    /// profiles made as Settings makes them, each with a space that loaded a page, then deleted as `how` says;
    /// `burst` makes and deletes three spaces a profile in one turn, as an import and its cleanup do
    /// a new-tab bar's preloaded page never keeps a deleted profile's jar, opened a turn before the delete, in the
    /// same turn, or in the profile's incognito window, and the bar opened next is still warm
    /// a profile brought back under its deleted id, as a second import of the same browser does, warms its bar again
    static func testRevivedProfileWarmPage(manager: TabManager) async {
        let anchor = manager.currentSpace
        let gone = manager.createProfile(name: "SelfTest Revive", icon: "person.fill")
        manager.deleteProfile(gone)
        _ = await ProfileStore.revive(gone.id)
        manager.adoptProfiles([ProfileData(id: gone.id, name: "SelfTest Revive", icon: "person.fill")])
        let back = manager.core.profile(gone.id)
        var warm = false
        if let back {
            let space = manager.createSpace(name: "Revive", icon: "star", appearance: SpaceAppearance(), profileID: back.id)
            manager.openNewTabBar()
            try? await Task.sleep(for: .milliseconds(100))
            warm = BrowserTab.warmPage?.configuration.websiteDataStore === manager.dataStore(for: space)
            manager.isCommandBarVisible = false
            manager.selectSpace(anchor)
            manager.deleteSpace(space)
            manager.deleteProfile(back)
        }
        record(
            "profiles: a profile imported again under its deleted id gets a preloaded new-tab page", warm,
            "adopted \(back != nil), warm \(warm)")
    }

    /// a profile removed by the import sheet and imported again at once comes back empty, twice over,
    /// and keeps what it gets after the old removal's retries are spent
    static func testRevivedProfileData(manager: TabManager) async {
        let title = "profiles: a profile imported again after its removal starts empty and keeps what it gets"
        func cookie(_ name: String) -> HTTPCookie? {
            HTTPCookie(properties: [.name: name, .value: "1", .domain: "\(name).example", .path: "/", .expires: Date().addingTimeInterval(3_600)])
        }
        func names(_ profile: Profile) async -> Set<String> { Set(await profile.dataStore.httpCookieStore.allCookies().map(\.name)) }
        func fill(_ profile: Profile, _ name: String) async {
            profile.history.record(url: URL(string: "https://\(name).example/")!, title: name)
            profile.history.saveNow()
            if let c = cookie(name) { await profile.dataStore.httpCookieStore.setCookie(c) }
        }
        var profile = manager.createProfile(name: "SelfTest Back", icon: "person.fill")
        let id = profile.id
        var leaks: [String] = []
        for (old, new) in [("old", "mid"), ("mid", "new")] {
            await fill(profile, old)
            manager.deleteProfile(profile)
            let revived = await ProfileStore.revive(id)
            manager.adoptProfiles([ProfileData(id: id, name: "SelfTest Back", icon: "person.fill")])
            guard revived, let back = manager.core.profile(id) else { return record(title, false, "\(old): revived \(revived), adopted false") }
            if back.history.entries.contains(where: { $0.url.host() == "\(old).example" }) { leaks.append("\(old) history") }
            if await names(back).contains(old) { leaks.append("\(old) cookie") }
            profile = back
            if new == "new" { await fill(back, new) }
        }
        try? await Task.sleep(for: .seconds(14))
        let kept = await names(profile)
        let onDisk = (HistoryStore.read(profile.file("history.json")) ?? []).map { $0.url.host() ?? "" }
        record(title, leaks.isEmpty && kept == ["new"] && onDisk == ["new.example"],
            "leaked \(leaks), cookies after 14 s \(kept.sorted()), history on disk \(onDisk)")
        manager.deleteProfile(profile)
    }

    static func testDeletedProfileWarmPage(manager: TabManager) async {
        let anchor = manager.currentSpace
        func warmStore() -> WKWebsiteDataStore? { BrowserTab.warmPage?.configuration.websiteDataStore }
        func turn() async { try? await Task.sleep(for: .milliseconds(100)) }
        var held: [Bool] = [], remade: [Bool] = [], made: [Space.ID] = []
        for sameTurn in [false, true] {
            let profile = manager.createProfile(name: "SelfTest Warm", icon: "person.fill")
            let space = manager.createSpace(name: "Warm", icon: "star", appearance: SpaceAppearance(), profileID: profile.id)
            made.append(space.id)
            weak var doomed = manager.dataStore(for: space)
            manager.openNewTabBar()
            if !sameTurn { await turn() }
            manager.isCommandBarVisible = false
            manager.selectSpace(anchor)
            manager.deleteProfile(profile)
            await turn()
            held.append(doomed != nil && warmStore() === doomed)
            remade.append(WebExtensionRuntime.controllers[profile.id] != nil)
        }
        let profile = manager.createProfile(name: "SelfTest Warm", icon: "person.fill")
        let space = manager.createSpace(name: "Warm", icon: "star", appearance: SpaceAppearance(), profileID: profile.id)
        made.append(space.id)
        let incognito = makeIncognito(from: manager)
        let privateStore = incognito.dataStore(for: incognito.currentSpace)
        BrowserTab.warmPage(in: privateStore)
        manager.selectSpace(anchor)
        manager.deleteProfile(profile)
        held.append(warmStore() === privateStore)
        BrowserTab.warmPage(in: privateStore)
        held.append(warmStore() === privateStore)
        remade.append(WebExtensionRuntime.controllers[profile.id] != nil)
        incognito.windowWillClose()
        manager.openNewTabBar()
        await turn()
        let warm = warmStore() === manager.dataStore(for: manager.currentSpace)
        manager.isCommandBarVisible = false
        for id in made { if let s = manager.spaces.first(where: { $0.id == id }) { manager.deleteSpace(s) } }
        record(
            "profiles: a deleted profile's jar keeps no preloaded new-tab page, its own or its incognito's, and the next bar is warm",
            !held.contains(true) && !remade.contains(true) && warm,
            "held after the delete \(held), controller remade \(remade), next bar warm \(warm)")
    }

    static func testProfileDelete(manager: TabManager, _ how: ProfileDeleteCase) async {
        let anchor = manager.currentSpace.id
        func settle() async {
            try? await Task.sleep(for: .milliseconds(600))
            for window in NSApp.windows where window.isVisible { window.layoutIfNeeded(); window.displayIfNeeded() }
        }
        func space(_ id: Space.ID) -> Space? { manager.spaces.first { $0.id == id } }
        let burst = how == .burst
        // a covered window drops the handlers a visible one keeps
        if let window = BrowserWindows.shared.window(of: manager) {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await settle()
        }
        var made: [(Profile.ID, [Space.ID])] = []
        for name in ["Delete One", "Delete Two"] {
            let profile = manager.createProfile(name: "SelfTest \(name)", icon: "person.fill").id
            var spaces: [Space.ID] = []
            for n in 0..<(burst || how == .afterQuickSwitches ? 3 : 1) {
                spaces.append(manager.createSpace(
                    name: "\(name) \(n)", icon: "star", appearance: SpaceAppearance(), profileID: profile).id)
                manager.selectedTab?.webView.loadHTMLString(
                    "<title>\(name)</title><p>\(name)</p>", baseURL: URL(string: "https://profile-delete.selftest.example/")!)
                if how == .afterQuickSwitches { await settle() }
            }
            made.append((profile, spaces))
            if !burst { await settle() }
        }
        func select(_ id: Space.ID) { if let s = space(id) { manager.selectSpace(s) } }
        // a space the environment keeps shows here only in the first group of a fresh app
        if how == .afterQuickSwitches {
            let all = made.flatMap(\.1)
            for i in [0, 1, 2, 5, 3, 4, 0, 5, 1, 2, 3, 0, 4] {
                select(all[i])
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
        if !burst { select(anchor); await settle() }
        let doomed = how == .oneSpace ? [] : how == .oneProfile ? [made[0].0] : made.map(\.0)
        let held = Held(doomed, doomed.compactMap(manager.core.profile), made.filter { doomed.contains($0.0) }.flatMap(\.1).compactMap(space))
        switch how {
        case .burst, .afterQuickSwitches:
            for id in made.flatMap(\.1) {
                if let s = space(id) { manager.deleteSpace(s) }
                if !burst { await settle() }
            }
        case .oneSpace:
            select(made[0].1[0])
            await settle()
            if let s = space(made[0].1[0]) { manager.deleteSpace(s) }
            await settle()
        case .profilesOnly, .oneProfile: break
        }
        if how == .oneProfile { select(made[0].1[0]); await settle() }
        for id in doomed {
            if let profile = manager.core.profile(id) { manager.deleteProfile(profile) }
            if !burst { await settle() }
        }
        if burst { select(anchor) }
        var seen = ["0 s \(held)"]
        let ids = Set(doomed)
        var left = ids
        for tick in 1...30 where !left.isEmpty {
            try? await Task.sleep(for: .milliseconds(600))
            if tick == 2 || tick == 8 || tick == 20 { seen.append("\(tick * 600 / 1000) s \(held)") }
            left = ids.intersection(await WKWebsiteDataStore.allDataStoreIdentifiers)
        }
        let gone = left.isEmpty && manager.profiles.allSatisfy { !ids.contains($0.id) }
        let remade = ids.filter { WebExtensionRuntime.controllers[$0] != nil }.count
        var probe = "controllers remade \(remade)"
        if !left.isEmpty {
            let pool = BrowserTab.processPool
            probe += ", process cache \(pool.value(forKey: "_processCacheSize") ?? "?")"
            pool.perform(Selector(("_clearWebProcessCache")))
            for _ in 0..<15 where !left.isEmpty {
                try? await Task.sleep(for: .milliseconds(600))
                left = ids.intersection(await WKWebsiteDataStore.allDataStoreIdentifiers)
            }
            probe += ", left once it is cleared \(left.count)"
        }
        record(
            "profiles: delete \(how.rawValue) keeps running and removes the deleted profiles' jars", gone,
            "\(probe); alive \(seen.joined(separator: ", "))")
        for (profile, spaces) in made where manager.core.profile(profile) != nil {
            for id in spaces { if let s = space(id) { manager.deleteSpace(s) } }
            if let p = manager.core.profile(profile) { manager.deleteProfile(p) }
        }
        select(anchor)
    }

    /// weak holds on what a deleted profile's jar could still be in use by
    private final class Held: CustomStringConvertible {
        let parts: [(String, [() -> AnyObject?])]
        init(_ ids: [Profile.ID], _ profiles: [Profile], _ spaces: [Space]) {
            let tabs = spaces.flatMap(\.tabs)
            func weak(_ objects: [AnyObject]) -> [() -> AnyObject?] { objects.map { o in { [weak o] in o } } }
            parts = [
                ("stores", weak(ids.map(ProfileStore.dataStore(for:)))),
                ("profiles", weak(profiles)),
                ("spaces", weak(spaces)), ("tabs", weak(tabs)), ("views", weak(tabs.compactMap(\.madeWebView))),
                ("controllers", weak(ids.compactMap { WebExtensionRuntime.controllers[$0] })),
            ]
        }
        var description: String {
            parts.map { "\($0.0) \($0.1.filter { $0() != nil }.count)/\($0.1.count)" }.joined(separator: " ")
        }
    }

    /// what launch's sweep does to a jar no profile owns: it goes, data and all
    static func testOrphanJarSweep(manager: TabManager) async {
        let id = UUID()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
        var view: WKWebView? = WKWebView(frame: .zero, configuration: configuration)
        view?.loadHTMLString("<script>localStorage.x = 1; document.cookie = 'a=1'</script>", baseURL: URL(string: "https://orphan.selftest.example/")!)
        try? await Task.sleep(for: .seconds(1))
        weak var store = configuration.websiteDataStore
        view?.perform(Selector(("_close")))
        view = nil
        configuration.websiteDataStore = .nonPersistent()
        var waited = 0
        while store != nil, waited < 40 {
            try? await Task.sleep(for: .milliseconds(500))
            waited += 1
        }
        var there = false
        for _ in 0..<10 where !there {
            there = await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id)
            if !there { try? await Task.sleep(for: .milliseconds(300)) }
        }
        ProfileStore.reconcile(keeping: Set(manager.profiles.map(\.id)))
        var gone = false
        for _ in 0..<30 where !gone {
            try? await Task.sleep(for: .milliseconds(600))
            gone = await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id)
        }
        record("profiles: launch's sweep removes a jar no profile owns", there && gone, "on disk before \(there), store released \(store == nil) after \(Double(waited) / 2) s, gone \(gone)")
    }
}
#endif
