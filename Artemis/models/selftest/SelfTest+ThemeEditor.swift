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
    static func testThemeEditor() async {
        let scale = [
            Radius.glyph, Radius.control, Radius.field, Radius.row, Radius.card, Radius.window, Radius.panel,
            Radius.stage,
        ]
        record(
            "radius: the scale climbs, and the window step is the window's own corner",
            zip(scale, scale.dropFirst()).allSatisfy { $0 < $1 }
                && Radius.window == CGFloat(WindowChrome.outerWindowRadius), "\(scale)")
        record(
            "radius: a nested shape is concentric and never negative",
            Radius.inner(Radius.card, padding: 6) == Radius.field && Radius.inner(Radius.glyph, padding: 9) == 0)

        // 8-bit colours, so every format's rounding is lossless
        let samples = ["#FF3B30", "#0A84FF", "#34C759", "#1C1C1E", "#FFFFFF", "#7F7F7F", "#C0FFEE"]
        let lost = samples.flatMap { hex in
            ColorFormat.allCases.compactMap { format -> String? in
                guard let colour = ColorFormat.hex.parse(hex, onto: HSB()) else { return "\(hex) unread" }
                let back = format.parse(format.text(colour), onto: HSB())
                // HSL and HSV text carries whole degrees and percents, worth up to four 8-bit steps a channel
                let a = colour.rgb
                guard let b = back?.rgb else { return "\(hex) via \(format.rawValue)" }
                let slack = format == .hex || format == .rgb ? 0.001 : 4.0 / 255
                return max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) <= slack ? nil : "\(hex) via \(format.rawValue)"
            }
        }
        record("picker: a colour survives each format's text and back", lost.isEmpty, "\(lost)")
        var grey = HSB(h: 0.6, s: 0.8, b: 0.9)
        grey.set(r: 0.5, g: 0.5, b: 0.5)
        record(
            "picker: a grey keeps the hue it came from, and text that is no colour is refused",
            grey.h == 0.6 && grey.s == 0 && ColorFormat.hex.parse("0a84ff", onto: HSB()) != nil
                && ColorFormat.hex.parse("#12", onto: HSB()) == nil && ColorFormat.rgb.parse("rgb(1, 2)", onto: HSB()) == nil)

        // the panel through its own controls, on a window parked off every screen
        final class Box { var color = Color(red: 0.2, green: 0.4, blue: 0.6) }
        let box = Box()
        let hosting = NSHostingView(
            rootView: ColorPickerPanel(color: Binding(get: { box.color }, set: { box.color = $0 }))
                .environment(TooltipState()))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(300))
        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label { return element }
            guard depth < 40 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func hex(_ color: Color) -> String {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            var c = HSB()
            c.set(r: ns.redComponent, g: ns.greenComponent, b: ns.blueComponent)
            return ColorFormat.hex.text(c)
        }
        let labels = ["Saturation and brightness", "Hue", "Pick from screen", "Format", "Colour value", "Copy", "Random"]
        let missing = labels.filter { control($0, in: hosting) == nil }
        record("picker: every control is there", missing.isEmpty, "missing \(missing)")
        let shown = control("Colour value", in: hosting)?.value(forKey: "accessibilityValue") as? String
        record("picker: the value field opens on the bound colour", shown == "#336699", shown ?? "nil")
        _ = control("Random", in: hosting)?.perform(Selector(("accessibilityPerformPress")))
        try? await Task.sleep(for: .milliseconds(300))
        let rolled = control("Colour value", in: hosting)?.value(forKey: "accessibilityValue") as? String
        record(
            "picker: Random writes the binding and the value field together",
            rolled != nil && rolled != "#336699" && rolled == hex(box.color), "\(rolled ?? "nil") vs \(hex(box.color))")
    }

    static func testProfiles(manager: TabManager, space: Space) async {
        let work = manager.createProfile(name: "SelfTest Work", icon: "briefcase.fill")
        defer { if manager.core.profile(work.id) != nil { manager.deleteProfile(work) } }
        record(
            "profiles: the default profile browses in WebKit's default jar",
            manager.core.defaultProfile.dataStore === WKWebsiteDataStore.default()
                && manager.profiles.first?.isDefault == true)
        record(
            "profiles: a new profile gets a persistent jar named by its id",
            work.dataStore.isPersistent && work.dataStore.identifier == work.id
                && work.dataStore === ProfileStore.dataStore(for: work.id))
        record(
            "profiles: a colourless profile's default colour is stable across launches, not hash-seeded",
            ProfileColor.stable(for: Profile.defaultID) == .teal
                && ProfileColor.stable(for: UUID(uuidString: "A27E0000-0000-4000-8000-000000000002")!) == .green
                && work.color == nil && work.preset == .stable(for: work.id),
            "\(ProfileColor.stable(for: Profile.defaultID))")
        work.color = "pink"
        record("profiles: a chosen colour overrides the stable default", work.preset == .pink)
        work.color = nil

        // moving a space rebuilds its pages in the new jar
        let tab = space.tabs[0]
        manager.setProfile(work.id, for: space)
        let windows = BrowserWindows.shared
        func front() -> String {
            "current=\(windows.current.map { "\($0.kind)" } ?? "nil") suite=\(windows.current === manager) "
                + "registered=\(windows.allManagers.count) its-profile=\(windows.current?.currentProfile.name ?? "nil")"
        }
        record(
            "profiles: moving a space moves its tabs into the profile's jar",
            space.profileID == work.id && tab.dataStore === work.dataStore && tab.profileID == work.id
                && manager.currentProfile === work,
            front())

        // search and archiving follow the profile of the space in front
        let storedEngine = SearchEngine.stored
        work.searchEngine = storedEngine == .kagi ? .ecosia : .kagi
        record(
            "profiles: a query searches with the current space's profile's engine",
            SearchEngine.current == work.searchEngine && SearchEngine.stored == storedEngine,
            "\(SearchEngine.current) vs \(work.searchEngine) \(front())")
        work.archiveAfterHours = 0
        let stale = BrowserTab(
            restoring: URL(string: "https://profiles-stale.selftest.example/")!, pinned: false,
            lastAccessed: .distantPast)
        space.tabs.append(stale)
        space.normalizeTree()
        manager.archiveStaleTabs()
        record(
            "profiles: a profile that never archives keeps its stale tabs",
            space.tabs.contains { $0.id == stale.id })
        manager.close(stale)
        let saved = manager.sessionSnapshot().profiles.first { $0.id == work.id }
        record(
            "profiles: a profile's search and archive choices are saved with it",
            saved?.searchEngine == work.searchEngine.rawValue && saved?.archiveAfterHours == 0)

        // the jars really are apart
        let cookie = HTTPCookie(properties: [
            .domain: "profiles.selftest.example", .path: "/", .name: "who", .value: "work",
            .expires: Date(timeIntervalSinceNow: 600),
        ])!
        await work.dataStore.httpCookieStore.setCookie(cookie)
        let inWork = await work.dataStore.httpCookieStore.allCookies().contains { $0.name == "who" && $0.domain == cookie.domain }
        let inDefault = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .contains { $0.domain == cookie.domain }
        record("profiles: a cookie set in one profile isn't in another", inWork && !inDefault)

        // favourites and history belong to the profile
        manager.toggleEssential(tab)
        record(
            "profiles: a favourite joins the current profile's grid only, without a rebuild",
            work.essentials.contains { $0.id == tab.id } && tab.dataStore === work.dataStore
                && !manager.core.defaultProfile.essentials.contains { $0.id == tab.id })
        manager.toggleEssential(tab)
        let visit = URL(string: "https://profiles-history.selftest.example/page")!
        tab.onDidNavigate?(visit, "Profile Page")
        record(
            "profiles: a visit lands in its own profile's history",
            !HistoryStore.search("profiles-history", in: [work.history]).isEmpty
                && HistoryStore.search("profiles-history", in: [manager.core.defaultProfile.history]).isEmpty)
        work.history.forget { $0.url == visit }

        // the session carries profiles, and an older file migrates without losing logins
        let snapshot = manager.sessionSnapshot()
        record(
            "profiles: the session saves each profile and each space's profile",
            snapshot.profiles.contains { $0.id == work.id && $0.name == "SelfTest Work" }
                && snapshot.spaces.first { $0.id == space.id }?.profileID == work.id)
        let jar = UUID()
        let legacy = """
            {"version":1,"essentialURLs":["https://fav.selftest.example/"],"spaces":[
            {"id":"\(UUID())","name":"Shared","containerMode":"shared","containerID":"\(UUID())","tabs":[]},
            {"id":"\(UUID())","name":"Work","icon":"briefcase.fill","containerMode":"isolated","containerID":"\(jar)","tabs":[]},
            {"id":"\(UUID())","name":"Burner","containerMode":"ephemeral","containerID":"\(UUID())","tabs":[]}]}
            """
        let migrated = try? JSONDecoder().decode(BrowsingSession.self, from: Data(legacy.utf8))
        let burnerProfile = migrated?.spaces.last?.profileID
        record(
            "profiles: an isolated space becomes a profile that keeps its jar, a burner one of its own",
            migrated?.profiles.count == 3 && migrated?.profiles.first?.id == Profile.defaultID
                && migrated?.profiles.first?.favourites.map(\.url) == ["https://fav.selftest.example/"]
                && migrated?.spaces.first?.profileID == Profile.defaultID
                && migrated?.spaces[1].profileID == jar
                && burnerProfile != nil && burnerProfile != Profile.defaultID && burnerProfile != jar,
            "\(migrated?.spaces.map(\.profileID) ?? [])")

        // deleting a profile keeps its spaces, in the default profile
        _ = WebExtensionRuntime.controller(for: work.id)
        let incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: work)
        let incognitoWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        incognitoWindow.isReleasedWhenClosed = false
        BrowserWindows.shared.register(incognito, for: incognitoWindow)
        manager.deleteProfile(work)
        record(
            "profiles: deleting one closes the incognito windows opened from it",
            BrowserWindows.shared.manager(for: incognitoWindow) == nil && incognito.privateSpace == nil)
        record("profiles: deleting one drops its extension controller",
            WebExtensionRuntime.controllers[work.id] == nil)
        record(
            "profiles: deleting one moves its spaces to the default profile",
            manager.core.profile(work.id) == nil && space.profileID == Profile.defaultID
                && tab.dataStore === WKWebsiteDataStore.default())
        func onDisk() async -> Bool { await WKWebsiteDataStore.allDataStoreIdentifiers.contains(work.id) }
        await settle(.seconds(5)) { await !onDisk() }
        record("profiles: deleting one removes its jar from disk", await !onDisk())
    }

    static func testIncognitoWindow(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let incognito = makeIncognito(from: manager)
        let space = incognito.currentSpace
        guard let tab = space.tabs.first else {
            record("incognito: a window takes a page", false)
            return
        }
        record(
            "incognito: a window's pages live in one private space",
            incognito.kind == .incognito && space.tabs.count == 1
                && !manager.spaces.contains { $0.id == space.id })
        let parent = manager.currentProfile.id
        record(
            "incognito: its pages browse in a non-persistent jar, on the parent's extensions and its own content controller",
            tab.isPrivate && tab.profileID == nil && !tab.dataStore.isPersistent
                && tab.webView.configuration.webExtensionController === WebExtensionRuntime.controller(for: parent)
                && tab.webView.configuration.userContentController
                    === SharedWebContent.userContentController(for: parent, isPrivate: true)
                && tab.webView.configuration.userContentController
                    !== SharedWebContent.userContentController(for: parent))
        let counted = Diagnostics.privateWindows.withLock { $0 }
        let second = makeIncognito(from: manager)
        let withSecond = Diagnostics.privateWindows.withLock { $0 }
        record(
            "incognito: each window has a jar of its own",
            second.currentSpace.tabs.first.map { $0.dataStore !== tab.dataStore } == true)
        second.windowWillClose()
        let afterClose = Diagnostics.privateWindows.withLock { $0 }
        record(
            "incognito: the error log counts a window while it is open",
            counted > 0 && withSecond == counted + 1 && afterClose == counted, "\(counted) \(withSecond) \(afterClose)")

        // visits in it never reach the (persisted) history store
        let ghost = URL(string: "https://selftest-incognito-ghost.example.com/page")!
        tab.onDidNavigate?(ghost, "Ghost Page")
        record(
            "incognito: visits never reach history",
            HistoryStore.search("selftest-incognito-ghost", in: manager.profiles.map(\.history)).isEmpty)

        // per-site zoom isn't remembered either — the zoom file is on disk
        tab.setZoom(1.5)
        record(
            "incognito: zoom applies but isn't remembered",
            abs(tab.zoomLevel - 1.5) < 0.001
                && abs(ZoomStore.shared.zoom(for: ghost) - ZoomStore.defaultZoom) < 0.001)

        // a name made outside never shows here, and none can be typed
        TabNameStore.shared.setGenerated("SelfTest Saved Name", for: ghost)
        let named = BrowserTab(restoring: ghost, pinned: false, dataStore: tab.dataStore)
        incognito.rename(named, to: "Typed In Incognito")
        record(
            "incognito: a tab shows its page title, never a saved name or one typed in it",
            named.displayTitle == named.title && named.customName == nil
                && BrowserTab(restoring: ghost, pinned: false).displayTitle == "SelfTest Saved Name",
            named.displayTitle)
        TabNameStore.shared.setGenerated(nil, for: ghost)

        let iconHost = "selftest-incognito-ghost.example.com"
        let ddg = "icons.duckduckgo.com"
        record(
            "incognito: favicons never ask DuckDuckGo's icon service; regular tabs still do",
            FaviconStore.sources(for: iconHost, declared: .init(), isPrivate: true)
                .allSatisfy { $0.host() == iconHost }
                && FaviconStore.sources(for: iconHost + ":8443", declared: .init(), isPrivate: false)
                    .contains { $0.absoluteString == "https://\(ddg)/ip3/\(iconHost).ico" })
        let prefs = UserDefaults.standard
        let fallback = prefs.object(forKey: FaviconStore.duckDuckGoFallbackKey)
        prefs.set(false, forKey: FaviconStore.duckDuckGoFallbackKey)
        let switchedOff = FaviconStore.sources(for: iconHost, declared: .init(), isPrivate: false)
        prefs.removeObject(forKey: FaviconStore.duckDuckGoFallbackKey)
        prefs.set(false, forKey: "faviconsFromGoogle")
        FaviconStore.adoptGoogleSwitch()
        let adopted = !FaviconStore.usesDuckDuckGoFallback && prefs.object(forKey: "faviconsFromGoogle") == nil
        prefs.set(fallback, forKey: FaviconStore.duckDuckGoFallbackKey)
        record(
            "favicons: with DuckDuckGo's icons switched off, a site without its own icon asks no icon service",
            !switchedOff.isEmpty && switchedOff.allSatisfy { $0.host() == iconHost }
                && FaviconStore.usesDuckDuckGoFallback == (fallback as? Bool ?? true),
            switchedOff.map(\.absoluteString).joined(separator: " "))
        record("favicons: Google's icons switched off leaves DuckDuckGo's off", adopted)
        let everySource = [iconHost, "news.bbc.co.uk", "nas.local"].flatMap { key in
            [true, false].flatMap { isPrivate in
                FaviconStore.sources(
                    for: key, declared: .init(icon: URL(string: "https://\(key)/i.png"), manifest: URL(string: "https://\(key)/m.json")),
                    isPrivate: isPrivate) + FaviconStore.sources(for: key, declared: .init(), isPrivate: isPrivate)
            }
        }
        record(
            "favicons: no icon request ever goes to Google",
            !everySource.contains { ($0.host() ?? "").hasSuffix("google.com") }
                && everySource.contains { $0.host() == ddg })
        func response(_ status: Int) -> URLResponse {
            HTTPURLResponse(
                url: URL(string: "https://\(ddg)/ip3/unknown.example.ico")!, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "image/png"])!
        }
        record(
            "favicons: DuckDuckGo's placeholder for an unknown site counts as no icon",
            !FaviconStore.isServed(response(404)) && FaviconStore.isServed(response(200))
                && FaviconStore.isServed(URLResponse(url: URL(string: "data:,")!, mimeType: "image/png", expectedContentLength: 0, textEncodingName: nil)))
        let unlisted = [
            "localhost", "localhost:3000", "192.168.1.1", "::1", "[::1]", "router.lan", "nas.local",
            "jira.corp.internal", "printer.home.arpa", "intranet", "dev.localhost", "co.uk",
        ]
        record(
            "favicons: loopback, LAN and intranet names never reach DuckDuckGo's icon service",
            unlisted.allSatisfy { !FaviconStore.isPublicName($0) }
                && ["example.com", "example.com:8443", "news.bbc.co.uk"].allSatisfy(FaviconStore.isPublicName)
                && !FaviconStore.sources(for: "nas.local", declared: .init(), isPrivate: false)
                    .contains { $0.host() == ddg },
            unlisted.filter(FaviconStore.isPublicName).joined(separator: ", "))
        record(
            "favicons: a page's declared icon is fetched only from the web or inline",
            FaviconStore.sources(for: iconHost, declared: .init(icon: URL(string: "file:///etc/hosts")), isPrivate: true)
                .allSatisfy { $0.scheme == "https" && $0.host() == iconHost }
                && FaviconStore.sources(
                    for: iconHost, declared: .init(icon: URL(string: "https://cdn.example.com/i.png")), isPrivate: true
                ).first?.host() == "cdn.example.com")
        // a strip a pixel high: tiny to send, but its long side is what drawing decodes
        func strip(_ width: Int) -> URL? {
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 1, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            )?.representation(using: .png, properties: [:])
                .flatMap { URL(string: "data:image/png;base64,\($0.base64EncodedString())") }
        }
        let hugeHost = "favicon-huge.selftest.example", smallHost = "favicon-small.selftest.example"
        FaviconStore.shared.update(
            host: hugeHost, declared: .init(icon: strip(5000)), profile: Profile.defaultID, isPrivate: true)
        FaviconStore.shared.update(
            host: smallHost, declared: .init(icon: strip(64)), profile: Profile.defaultID, isPrivate: true)
        await settle { FaviconStore.shared.icon(for: smallHost) != nil }
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "favicons: an icon declaring more than 4096 pixels a side is refused, not decoded",
            FaviconStore.shared.icon(for: smallHost) != nil && FaviconStore.shared.icon(for: hugeHost) == nil)

        // it has no Library: once open, nothing in the window could close it again
        incognito.openLibrary(.archive)
        record("incognito: the Library never opens in it", !incognito.isLibraryOpen)

        // a Peek or a popup from it inherits the private jar, so the same rules hold
        incognito.peek(ghost)
        record("incognito: a Peek from it is private too", incognito.peekTab?.isPrivate == true)
        incognito.closePeek()

        // the session snapshot (and so the on-disk save + backups) never sees it
        let snapshot = incognito.sessionSnapshot()
        record(
            "incognito: excluded from the session snapshot",
            !snapshot.spaces.contains { $0.id == space.id }
                && snapshot.selectedSpaceID != space.id)

        // closing a tab leaves nothing on the undo stack
        let closing = incognito.newTab(url: nil, select: false)
        let undoDepth = manager.closedTabs.count
        incognito.close(closing)
        record("incognito: a closed tab never reaches the undo stack", manager.closedTabs.count == undoDepth)

        // ⌘T in it offers only its own tabs
        record(
            "incognito: the tab switcher offers only its own tabs",
            incognito.switchableTabs.allSatisfy { $0.isPrivate })
        let bar = CommandBarEngine(manager: incognito)
        record(
            "incognito: ⇧↵ in its bar opens like ↵, never in a Scout",
            bar.launch(for: .shift, address: false) == .normal
                && bar.launch(for: .shift, address: true) == .current
                && CommandBarEngine(manager: manager).launch(for: .shift, address: false) == .scout)
        let commands = bar.items(input: "", scope: .actions, textHits: [], suggestions: []).compactMap { item in
            if case .action(let action) = item.kind { return action.id }
            return nil
        }
        record(
            "incognito: its bar offers no New Space, Import or Library",
            commands.contains("settings")
                && !commands.contains { ["new-space", "import", "library", "history", "archive", "downloads"].contains($0) },
            commands.joined(separator: ","))

        // Touch ID: off leaves it open; on asks again once Artemis leaves the front
        record("incognito: unlocked when the setting is off", !SpaceLock.shared.isLocked(space))
        defaults.set(true, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let locked = makeIncognito(from: manager)
        record(
            "incognito: with the setting on, a new window starts unlocked but asks for Touch ID",
            locked.currentSpace.requiresUnlock && !SpaceLock.shared.isLocked(locked.currentSpace))
        locked.windowWillClose()

        // a lock comes off only through the owner check, and only a shut one asks
        let check = OwnerUnlock.check
        var asked = 0
        var answer = false
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }
        let shut = Space(name: "SelfTest Lock", icon: "lock.fill", appearance: .incognito, profileID: parent)
        shut.requiresUnlock = true
        await SpaceLock.shared.stopRequiringUnlock(for: shut)
        let refused = SpaceLock.shared.isLocked(shut)
        answer = true
        await SpaceLock.shared.stopRequiringUnlock(for: shut)
        record("space lock: turning a shut lock off needs the owner", refused && !shut.requiresUnlock && asked == 2)
        asked = 0
        SpaceLock.shared.requireUnlock(for: shut)
        await SpaceLock.shared.stopRequiringUnlock(for: shut)
        record("space lock: turning an open lock off asks nobody", !shut.requiresUnlock && asked == 0, "\(asked)")
        let twice = Space(name: "SelfTest Lock", icon: "lock.fill", appearance: .incognito, profileID: parent)
        twice.requiresUnlock = true
        var nested: Bool?
        asked = 0
        OwnerUnlock.check = { _ in
            asked += 1
            if asked == 1 { nested = await SpaceLock.shared.unlock(twice) }
            return true
        }
        let opened = await SpaceLock.shared.unlock(twice)
        record(
            "space lock: an unlock while one is asking raises no second check",
            opened && nested == false && asked == 1, "\(asked)")
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }

        // the Settings switch with an incognito window shut behind it; opened with the
        // setting off, the window never counts as unlocked
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let hidden = makeIncognito(from: manager)
        BrowserWindows.shared.register(hidden, for: window)
        hidden.currentSpace.requiresUnlock = true
        defaults.set(true, forKey: SpaceLock.incognitoRequiresUnlockKey)
        answer = false
        await SpaceLock.shared.setIncognitoRequiresUnlock(false)
        let held = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey) && SpaceLock.shared.isLocked(hidden.currentSpace)
        answer = true
        await SpaceLock.shared.setIncognitoRequiresUnlock(false)
        record(
            "incognito: switching the lock off while a window is shut needs the owner",
            held && !defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
                && !SpaceLock.shared.isLocked(hidden.currentSpace))
        window.close()
        OwnerUnlock.check = check
        defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)

        incognito.windowWillClose()
        record(
            "incognito: closing the window discards its space and pages",
            incognito.privateSpace == nil && !manager.allTabs.contains { $0.id == tab.id })
    }
}
#endif
