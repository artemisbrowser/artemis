// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import UniformTypeIdentifiers
import WebKit

/// The import sheet's state: which browser, where each of its profiles lands, what to take,
/// and how it went. Readers run detached; only the landing runs here, on main.
@MainActor
@Observable
final class ImportModel {
    enum Phase: Equatable {
        case choosing
        case working(String)
        case done([Line])
        /// the keychain prompt was refused; nothing has landed yet
        case refused
        /// Remove What Was Imported, listing what goes before it does
        case reviewing
    }

    enum Line: Hashable {
        case ok(String), note(String), warning(String), failed(String)

        var isOK: Bool {
            switch self {
            case .ok, .note: true
            case .warning, .failed: false
            }
        }
    }

    private(set) var browsers: [ImportedBrowser]
    private(set) var browser: ImportedBrowser?
    /// source profile id → its Artemis profile; one mapped to its own id is a new profile
    var destinations: [UUID: UUID] = [:]
    var included: Set<UUID> = []
    /// what is ticked; only what `available` has is ever taken
    var selection: Set<ImportCategory> = []
    /// the CSV a browser without readable passwords exported
    var passwordFile: URL?
    /// a browser's data is being read again; the sheet waits
    private(set) var reading = false
    /// the search for other browsers is under way
    private(set) var looking = false
    /// Safari export zips unpacked to a temporary folder, deleted with the model
    @ObservationIgnored private var unpacked: [URL] = []
    var phase: Phase = .choosing
    /// the summary so far, shown while an import runs
    var landed: [Line] = []
    /// the share of the step under way, when it can be counted
    private(set) var progress: Double?
    /// Stop was pressed: the import ends before its next step
    var stopping = false
    var receipt: Receipt?
    var removal: Removal?
    var tookBack = false

    init(browsers: [ImportedBrowser]) {
        self.browsers = browsers
    }

    deinit {
        for folder in unpacked { try? FileManager.default.removeItem(at: folder) }
    }

    /// File ▸ Import from Browser…, the command bar, General settings and onboarding, which passes what it
    /// `found` without looking in containers. `adding` is a browser already read, shown chosen in place of the detected one.
    static func open(
        in manager: TabManager, adding extra: ImportedBrowser? = nil, found: [ImportedBrowser]? = nil, home: URL = .homeDirectory
    ) {
        guard manager.importer == nil else { return }
        let model = ImportModel(browsers: [])
        manager.importer = model
        if let found {
            model.found(found, adding: extra)
            guard !found.contains(where: { $0.family == .browsa }) else { return }
            Task {
                let late = await Task.detached { BrowsaImport.detect(home: home) }.value
                model.browsers += late
                if model.browser == nil, let first = late.first { model.choose(first) }
            }
            return
        }
        if let extra { model.found([], adding: extra) }
        model.looking = true
        Task { model.found(await Task.detached { Importers.detect(home: home) }.value, adding: extra) }
    }

    private func found(_ found: [ImportedBrowser], adding extra: ImportedBrowser?) {
        browsers = (extra.map { [$0] } ?? []) + found.filter { $0.family != extra?.family }
        looking = false
        if browser == nil, let first = extra ?? Self.preferred(browsers) { choose(first) }
    }

    /// the default browser, else the one whose history changed last
    nonisolated static func preferred(_ browsers: [ImportedBrowser], default usual: String? = usualBrowser) -> ImportedBrowser? {
        if let hit = browsers.first(where: { $0.bundleID == usual || $0.aliases.contains(usual ?? "") }) { return hit }
        return browsers.max { lastUsed($0) < lastUsed($1) }
    }

    nonisolated static var usualBrowser: String? {
        URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    private nonisolated static func lastUsed(_ browser: ImportedBrowser) -> Date {
        browser.profiles.flatMap { profile -> [URL] in
            let file: URL? =
                switch profile.history {
                case .chromium(let url), .gecko(let url), .safari(let url), .orion(let url), .safariExport(let url),
                    .yab(let url), .browsa(let url), .zigzag(let url), .tacet(let url), .zephium(let url), .atelier(let url), .kudium(let url), .ressac(let url), .nook(let url, _, _), .refrax(let url, _, _): url
                case nil: nil
                }
            return file.map { [$0, URL(fileURLWithPath: $0.path + "-wal")] } ?? []
        }
        .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        .max() ?? .distantPast
    }

    func choose(_ pick: ImportedBrowser) {
        guard phase == .choosing, !reading else { return }
        select(pick)
    }

    /// reads Safari again once Full Disk Access is on
    func readLive() {
        guard let pick = browser, pick.family == .safari, !reading else { return }
        reading = true
        Task {
            let live = await Task.detached { SafariImport.detect(home: .homeDirectory).first { $0.bundleID == pick.bundleID } ?? pick }.value
            reading = false
            guard browser?.id == pick.id else { return }
            replace(pick, with: live)
        }
    }

    private func select(_ pick: ImportedBrowser) {
        browser = pick
        included = Set(pick.profiles.map(\.id))
        // a browser that names no default profile lands its first there
        let home = (pick.profiles.first(where: \.isDefault) ?? pick.profiles.first)?.id
        destinations = Dictionary(
            pick.profiles.map { ($0.id, $0.id == home ? Profile.defaultID : $0.id) }, uniquingKeysWith: { first, _ in first })
        selection = Set(available).subtracting([.passwords])
        passwordFile = nil
    }

    private func replace(_ old: ImportedBrowser, with new: ImportedBrowser) {
        if let index = browsers.firstIndex(where: { $0.id == old.id }) { browsers[index] = new }
        select(new)
    }

    // MARK: - What there is

    var chosen: [ImportedProfile] { browser.map { Self.sharing($0, included).filter { included.contains($0.id) } } ?? [] }

    /// what `profiles` held that couldn't be read, as one sentence without its full stop
    static func unread(_ profiles: [ImportedProfile]) -> String? {
        let names = profiles.flatMap(\.unreadable).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return names.isEmpty ? nil : "Couldn't read \(names.formatted(.list(type: .and)))"
    }

    /// Safari's bookmarks belong to no one profile: they ride with the default, else the first profile chosen
    private static func sharing(_ browser: ImportedBrowser, _ included: Set<UUID>) -> [ImportedProfile] {
        var profiles = browser.profiles
        guard browser.family == .safari, let from = profiles.firstIndex(where: \.isDefault), !included.contains(profiles[from].id),
            let to = profiles.firstIndex(where: { included.contains($0.id) })
        else { return profiles }
        profiles[to].bookmarks = profiles[from].bookmarks
        profiles[to].bookmarksKey = profiles[from].key
        profiles[to].unreadable += profiles[from].unreadable.filter { !profiles[to].unreadable.contains($0) }
        return profiles
    }

    /// what the included profiles have, or keep behind the browser's key
    var available: [ImportCategory] {
        let profiles = chosen
        return ImportCategory.allCases.filter { category in profiles.contains { Self.has($0, category) } }
    }

    static func has(_ profile: ImportedProfile, _ category: ImportCategory) -> Bool {
        switch category {
        case .spaces: !profile.spaces.isEmpty || profile.locked.contains(.spaces)
        case .favourites: !profile.favourites.isEmpty || profile.locked.contains(.favourites)
        case .bookmarks: !profile.bookmarks.isEmpty || profile.locked.contains(.bookmarks)
        case .archive: !profile.archive.isEmpty || profile.locked.contains(.archive)
        case .history: profile.history != nil && profile.historyCount > 0
        case .cookies: !profile.cookies.isEmpty && profile.cookieCount > 0
        case .searches: !profile.searches.isEmpty
        case .extensions: !profile.extensions.isEmpty
        case .addresses: !profile.addresses.isEmpty
        case .cards: profile.cardCount > 0
        case .permissions: !profile.permissions.isEmpty
        case .unblocked: !profile.unblocked.isEmpty
        case .passwords:
            switch profile.logins {
            case .chromium: profile.loginCount > 0
            case .atelier, .csv, .csvOnly: true
            case nil: false
            }
        }
    }

    /// passwords count only once there is something to read them from
    var taking: Set<ImportCategory> {
        var out = selection.intersection(available)
        if out.contains(.passwords), passwordsNeedFile, passwordFile == nil { out.remove(.passwords) }
        return out
    }

    /// this browser's passwords come only from a CSV the person exports
    var passwordsNeedFile: Bool {
        chosen.contains { if case .csvOnly = $0.logins { true } else { false } }
    }

    var canImport: Bool { phase == .choosing && !reading && !taking.isEmpty }

    /// what is taken that the browser's key seals, in words
    var keyed: [String] {
        let taking = taking
        let profiles = chosen
        let locked = profiles.reduce(into: Set<Locked>()) { $0.formUnion($1.locked) }.intersection(Self.locks(taking))
        let cookies = profiles.contains { profile in profile.cookies.contains(where: \.sealed) }
        let logins = profiles.contains { profile in
            switch profile.logins {
            case .chromium, .atelier: true
            case .csv, .csvOnly, nil: false
            }
        }
        let words: [(Bool, String)] = [
            (taking.contains(.cookies) && cookies, "sign-ins"), (taking.contains(.passwords) && logins, "passwords"),
            (taking.contains(.cards) && profiles.contains { $0.cardCount > $0.cards.count }, "cards"),
            (locked.contains(.spaces), "spaces"), (locked.contains(.favourites), "favourites"),
            (locked.contains(.bookmarks), "bookmarks"), (locked.contains(.archive), "archived tabs"),
        ]
        return words.filter(\.0).map(\.1)
    }

    var needsKey: Bool { !keyed.isEmpty }

    private static func locks(_ taking: Set<ImportCategory>) -> Set<Locked> {
        var out: Set<Locked> = []
        if taking.contains(.spaces) { out.insert(.spaces) }
        if taking.contains(.favourites) { out.insert(.favourites) }
        if taking.contains(.bookmarks) { out.insert(.bookmarks) }
        if taking.contains(.archive) { out.insert(.archive) }
        return out
    }

    // MARK: - Choosing files

    /// Safari without Full Disk Access: the zip or HTML file its File menu exports
    func chooseExport() {
        guard let current = browser else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the file Safari exported."
        panel.directoryURL = Self.downloads
        panel.allowedContentTypes = [.zip, .html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard let read = await SafariImport.readExport(url) else {
                let alert = NSAlert()
                alert.messageText = "Artemis couldn't read that file."
                alert.informativeText = "Choose the file from Safari's File menu, Export Browsing Data."
                alert.runModal()
                return
            }
            if read.root != url.deletingLastPathComponent() { unpacked.append(read.root) }
            guard browser?.id == current.id else { return }
            replace(current, with: read)
        }
    }

    /// the bookmarks file an export-only browser wrote, read into its profile
    func chooseBookmarksFile() {
        guard let current = browser, !current.profiles.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the bookmarks file \(current.name) exported."
        panel.directoryURL = Self.downloads
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let read = BookmarkImport.parse(data) else {
            let alert = NSAlert()
            alert.messageText = "Artemis couldn't read that file."
            alert.informativeText = "Choose the file from \(current.name)'s File menu, Export, Bookmarks."
            alert.runModal()
            return
        }
        var filled = current
        filled.profiles[0].bookmarks = read.tree.map { ImportedItem($0, named: true) }
        filled.profiles[0].favourites = read.favourites.map { ImportedTab(url: $0.url.absoluteString, name: $0.title) }
        filled.wall = nil
        replace(current, with: filled)
    }

    /// any browser's exported bookmarks, as one folder pinned in the first space; the sheet closes once they land
    func importBookmarksFile(into manager: TabManager) {
        let panel = NSOpenPanel()
        panel.message =
            "Choose a bookmarks file. Any browser can export one (Bookmarks ▸ Export), "
            + "or pick Chrome's own “Bookmarks” file, a tab list from OneTab, Session Buddy or Tab Session Manager, "
            + "or Arc's StorableSidebar.json."
        panel.showsHiddenFiles = true
        panel.directoryURL = Self.downloads
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if showsArc(url, for: manager) { return }
        guard let data = try? Data(contentsOf: url), let parsed = BookmarkImport.parse(data) else {
            let alert = NSAlert()
            alert.messageText = "Artemis couldn't read that file."
            alert.informativeText =
                "It reads bookmark files exported from any browser, Chrome's own “Bookmarks” file, "
                + "tab lists from OneTab, Session Buddy or Tab Session Manager, and Pocket exports. Safari: File ▸ Export ▸ Bookmarks."
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Import \(Self.count(parsed.linkCount, "bookmark"))?"
        alert.informativeText =
            "They go into one folder pinned in your first space, with their folders inside it as they were. "
            + "Nothing you already have is touched, and no page loads."
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        cancel(in: manager)
        manager.importBookmarks(parsed, from: url.lastPathComponent)
    }

    /// true when `file` is Arc's StorableSidebar.json: Arc is read from its folder and shown chosen in place of the
    /// Arc found, the sheet busy meanwhile
    func showsArc(_ file: URL, for manager: TabManager) -> Bool {
        guard file.lastPathComponent == "StorableSidebar.json" else { return false }
        reading = true
        Task {
            let arc = await Task.detached { ArcImport.read(root: file.deletingLastPathComponent()) }.value
            reading = false
            guard manager.importer === self else { return }
            guard let arc, arc.profiles.contains(where: { profile in ImportCategory.allCases.contains { Self.has(profile, $0) } })
            else {
                let alert = NSAlert()
                alert.messageText = "Artemis couldn't read Arc's data in that folder."
                alert.runModal()
                return
            }
            found(browsers, adding: arc)
            choose(arc)
        }
        return true
    }

    func choosePasswordFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose the passwords file you exported."
        panel.directoryURL = Self.downloads
        panel.allowedContentTypes = [.commaSeparatedText, .json, .zip] + [UTType(filenameExtension: "1pux")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        passwordFile = url
        selection.insert(.passwords)
    }

    private static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    }

    // MARK: - Importing

    func cancel(in manager: TabManager) {
        if case .working = phase { return }
        manager.importer = nil
    }

    /// `withoutKey` leaves behind what the key seals instead of asking for it
    func run(into manager: TabManager, withoutKey: Bool = false) {
        if phase == .refused { phase = .choosing }
        guard canImport, let browser else { return }
        phase = .working("Reading \(browser.name)…")
        landed = []
        stopping = false
        Task { await perform(browser, into: manager, withoutKey: withoutKey) }
    }

    func stop() {
        if case .working = phase { stopping = true }
    }

    /// The key, then profiles, which the cookies need for their jars, and cookies before spaces:
    /// a page that loads before its cookies is signed out. Only a refused key or Stop ends it early.
    private func perform(_ source: ImportedBrowser, into manager: TabManager, withoutKey: Bool) async {
        var source = source
        source.profiles = Self.sharing(source, included)
        let taking = taking
        let keyed = keyed
        let name = source.name
        receipt = Receipt(source: name)
        defer { for id in receipt?.profiles ?? [] { receipt?.files[id] = Self.names(in: id) } }
        tookBack = false
        var routes = destinations.filter { included.contains($0.key) }
        var key: Data?
        /// ends the import before `step`, naming every chosen kind still to come
        func stopped(before step: ImportCategory, cookies: String = "cookies") -> Bool {
            guard stopping else { return false }
            let order: [ImportCategory] = [
                .cookies, .spaces, .favourites, .bookmarks, .extensions, .archive, .history, .passwords, .searches,
                .addresses, .cards, .permissions, .unblocked,
            ]
            let rest = order.drop { $0 != step }.filter(taking.contains).map { $0 == .cookies ? cookies : $0.title.lowercased() }
            landed.append(.warning("Stopped before \(rest.formatted(.list(type: .and)))"))
            progress = nil
            phase = .done(landed)
            return true
        }

        if !keyed.isEmpty, !withoutKey {
            phase = .working("Waiting for the keychain…")
            let candidates = source.keychain
            // the prompt blocks whichever thread asks, and that must not be the one drawing this sheet
            let fetch = Task.detached(priority: .userInitiated) { try BrowserKeychain.key(for: candidates, browser: name) }
            do {
                key = try await fetch.value
            } catch BrowserKeychain.Failure.refused {
                if !stopped(before: .cookies) { phase = .refused }
                return
            } catch {}
        }
        if stopped(before: .cookies) { return }
        let unreadAt = landed.count
        if !keyed.isEmpty, key == nil {
            landed.append(.warning("Without \(name)'s key, its \(keyed.formatted(.list(type: .and))) stayed behind"))
        }

        var jars: [(profile: ImportedProfile, read: ImportedCookies)] = []
        if taking.contains(.cookies) {
            phase = .working("Cookies…")
            var rows = 0
            var sealed = 0
            var unsealed = 0
            var expected = 0
            var (unread, shut) = ([String](), [String]())
            for profile in source.profiles where routes[profile.id] != nil {
                expected += profile.cookieCount
                let before = (rows: rows, sealed: sealed, unsealed: unsealed)
                for jar in profile.cookies {
                    let read = await Task.detached { Importers.cookies(jar, key: key) }.value
                    rows += max(read.rows, read.cookies.count)
                    sealed += read.sealed
                    unsealed += read.unsealed
                    jars.append((profile, read))
                }
                if rows == before.rows, profile.cookieCount > 0 { unread.append(profile.name) }
                if key != nil, sealed > before.sealed, unsealed == before.unsealed { shut.append(profile.name) }
            }
            if rows == 0, expected > 0 {
                landed.append(.failed("\(name)'s cookies couldn't be read. Quit \(name) and import again to bring them."))
                jars = []
            } else if key != nil, sealed > 0, unsealed == 0, jars.allSatisfy(\.read.cookies.isEmpty) {
                landed.append(.failed("\(name)'s key didn't open any of its cookies"))
                jars = []
            } else {
                if !unread.isEmpty {
                    landed.append(
                        .warning("\(unread.formatted(.list(type: .and)))'s cookies couldn't be read. Quit \(name) and import again to bring them."))
                }
                if !shut.isEmpty {
                    landed.append(.warning("\(name)'s key didn't open any of \(shut.formatted(.list(type: .and)))'s cookies"))
                }
            }
        }

        let locks = Self.locks(taking)
        if let key, source.profiles.contains(where: { routes[$0.id] != nil && !$0.locked.isDisjoint(with: locks) }) {
            phase = .working("Unsealing \(name)…")
            source = await Task.detached { [source] in Importers.unlock(source, key: key) }.value
            if source.profiles.contains(where: { routes[$0.id] != nil && !$0.locked.isDisjoint(with: locks) }) {
                landed.append(.warning("Some of \(name)'s tabs couldn't be opened and stayed behind"))
            }
        }
        // after the unlock: what only the key shows to be unreadable is named too
        if let unread = Self.unread(source.profiles.filter { routes[$0.id] != nil }) { landed.insert(.warning(unread), at: unreadAt) }

        // a profile Remove took away moments ago comes back empty, or not at all
        for profile in source.profiles where routes[profile.id] == profile.id && manager.core.profile(profile.id) == nil {
            if await ProfileStore.revive(profile.id) { continue }
            routes[profile.id] = nil
            jars.removeAll { $0.profile.id == profile.id }
            landed.append(.failed("\(profile.name) couldn't be brought back. Restart Artemis and import again."))
        }

        let names = Set(manager.profiles.map(\.name))
        let structure = taking.intersection([.spaces, .favourites, .bookmarks, .extensions, .archive])
        var haul = await Task.detached { [source, routes] in
            ImportBuilder.haul(source, into: routes, taking: structure, names: names)
        }.value
        // a new profile only when something lands in it; a password CSV lands in one profile
        let filled = Set((haul.spaces + haul.bookmarks).compactMap(\.profileID))
            .union(haul.favourites.filter { !$0.value.isEmpty }.keys).union(haul.archive.filter { !$0.value.isEmpty }.keys)
        let routed = source.profiles.filter { routes[$0.id] != nil }
        let csvTarget = (routed.first(where: \.isDefault) ?? routed.first)?.id
        func readable(_ profile: ImportedProfile) -> Bool {
            switch profile.logins {
            case .chromium: key != nil && profile.loginCount > 0
            case .atelier(let file): key.flatMap { AtelierImport.logins(file, key: $0) }?.isEmpty == false
            case .csv: true
            case .csvOnly, nil: false
            }
        }
        func lands(_ profile: ImportedProfile) -> Bool {
            if jars.contains(where: { $0.profile.id == profile.id && !$0.read.cookies.isEmpty }) { return true }
            if taking.contains(.history), Self.has(profile, .history) { return true }
            guard taking.contains(.passwords) else { return false }
            return (passwordFile != nil && profile.id == csvTarget) || readable(profile)
        }
        routes = routes.filter { id, into in
            into != id || filled.contains(into) || source.profiles.contains { $0.id == id && lands($0) }
        }
        haul.profiles = ImportBuilder.haul(source, into: routes, taking: [], names: names).profiles
        if stopped(before: .cookies) { return }
        let fresh = haul.profiles.filter { manager.core.profile($0.id) == nil }
        receipt?.profiles = fresh.map(\.id)
        manager.adoptProfiles(haul.profiles)
        if !fresh.isEmpty {
            let named = fresh.map(\.name).formatted(.list(type: .and))
            landed.append(.ok("\(named) \(fresh.count == 1 ? "is a new profile" : "are new profiles")"))
        }
        func home(_ profile: ImportedProfile) -> Profile {
            manager.core.profile(routes[profile.id]) ?? manager.core.defaultProfile
        }

        if taking.contains(.cookies), !jars.isEmpty {
            let total = jars.reduce(0) { $0 + $1.read.cookies.count }
            var written = 0
            var kept = 0
            var session = false
            // what each profile had before this import: a sign-in already here is never replaced
            var before: [Profile.ID: Set<String>] = [:]
            for (profile, read) in jars where !stopping {
                let home = home(profile)
                let store = home.dataStore.httpCookieStore
                if before[home.id] == nil { before[home.id] = Set(await store.allCookies().map(Self.slot)) }
                let here = before[home.id] ?? []
                let incoming = read.cookies.filter { !here.contains(Self.slot($0)) }
                kept += read.cookies.count - incoming.count
                for start in stride(from: 0, to: incoming.count, by: 500) where !stopping {
                    let batch = Array(incoming[start..<min(start + 500, incoming.count)])
                    await store.setCookies(batch)
                    receipt?.cookies[home.id, default: []] += batch
                    written += batch.count
                    session = session || batch.contains(where: \.isSessionOnly)
                    progress = Double(written + kept) / Double(total)
                    phase = .working("Cookies… \((written + kept).formatted()) of \(total.formatted())")
                }
            }
            progress = nil
            if written > 0 { landed.append(.ok("\(Self.count(written, "cookie")), so you stay signed in")) }
            if kept > 0 { landed.append(.ok("Kept \(Self.count(kept, "cookie")) you already had here")) }
            if session { landed.append(.note("Sites that sign you out when a browser quits will ask again after Artemis quits")) }
            if written + kept == 0, !stopping, key != nil || !keyed.contains("sign-ins") {
                landed.append(.warning("None of \(name)'s cookies were still usable"))
            }
            let left = Self.count(total - written - kept, written > 0 ? "other cookie" : "cookie")
            if written + kept < total, stopped(before: .cookies, cookies: left) { return }
        }

        if !structure.isEmpty {
            if stopped(before: .spaces) { return }
            phase = .working("Spaces and tabs…")
            let before = Self.layout(manager)
            let (made, merged, bookmarks, extensions, favourites, archived) = manager.importBrowser(haul)
            note(manager, since: before)
            if !made.isEmpty {
                landed.append(
                    .ok("\(Self.count(made.count, "space")), \(Self.count(made.reduce(0) { $0 + $1.tabs.count }, "tab"))"))
            }
            if merged > 0 {
                landed.append(.ok("\(Self.count(merged, "new pinned tab")) in spaces imported before"))
            } else if made.isEmpty, !haul.spaces.isEmpty {
                landed.append(.ok("Its spaces were already here"))
            }
            let folders = haul.bookmarks.compactMap { $0.pinnedEntries.first?.id }
            if bookmarks > 0 { landed.append(.ok("\(Self.count(bookmarks, "bookmark")) in a folder")) }
            if bookmarks == 0, folders.contains(where: { !haul.extensionFolders.contains($0) }) {
                landed.append(.ok("Its bookmarks were already here"))
            }
            if extensions > 0 { landed.append(.ok("\(Self.count(extensions, "extension")) to add again, as store links in a folder")) }
            if extensions == 0, !haul.extensionFolders.isEmpty { landed.append(.ok("Its extensions were already here")) }
            if favourites > 0 { landed.append(.ok(Self.count(favourites, "favourite"))) }
            if archived > 0 { landed.append(.ok(Self.count(archived, "archived tab"))) }
        }

        if taking.contains(.history) {
            if stopped(before: .history) { return }
            phase = .working("History…")
            var added = 0
            var read = 0
            var expected = 0
            var unread: [String] = []
            for profile in source.profiles where routes[profile.id] != nil {
                guard let history = profile.history else { continue }
                let (entries, isEmpty) = await Task.detached {
                    let visits = Importers.history(history)
                    return (ImportBuilder.history(visits), visits.isEmpty)
                }.value
                if isEmpty, profile.historyCount > 0 { unread.append(profile.name) }
                read += entries.count
                expected += profile.historyCount
                let store = home(profile).history
                let known = Dictionary(store.entries.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
                added += store.merge(entries)
                let urls = Set(entries.map(\.url))
                receipt?.history[home(profile).id, default: ([], [], .now)].fresh.formUnion(urls.filter { known[$0] == nil })
                receipt?.history[home(profile).id]?.was += urls.compactMap { known[$0] }
                receipt?.history[home(profile).id]?.at = .now
            }
            landed.append(
                added > 0
                    ? .ok("\(Self.count(added, "page")) of history")
                    : read == 0 && expected > 0 ? .failed("\(name)'s history couldn't be read") : .ok("History was already here"))
            if read > 0, !unread.isEmpty {
                landed.append(.warning("\(unread.formatted(.list(type: .and)))'s history couldn't be read"))
            }
        }

        let profiles = source.profiles.filter { routes[$0.id] != nil }
        if taking.contains(.passwords), passwordFile != nil || profiles.contains(where: readable) {
            if stopped(before: .passwords) { return }
            phase = .working("Passwords…")
            landed.append(await importLogins(profiles, key: key, home: home))
        }

        if taking.contains(.searches) {
            if stopped(before: .searches) { return }
            let had = Set(Bangs.custom)
            landed.append(Self.land(profiles.flatMap(\.searches)))
            receipt?.searches = Bangs.custom.filter { !had.contains($0) }
        }

        if taking.contains(.addresses) {
            if stopped(before: .addresses) { return }
            let store = AutofillStore.shared
            var added = 0
            for profile in profiles where !store.isUnreadable {
                let id = home(profile).id
                for var address in profile.addresses {
                    address.profileID = id == Profile.defaultID ? nil : id
                    guard !store.addresses(in: id).contains(where: { Self.same($0, address) }) else { continue }
                    store.save(address)
                    receipt?.addresses += store.addresses.filter { $0.id == address.id }
                    added += 1
                }
            }
            landed.append(
                store.isUnreadable ? .warning("Its addresses didn't come in: Artemis couldn't read its own AutoFill file")
                    : .ok(added > 0 ? "\(Self.count(added, "address")) for AutoFill" : "Its addresses were already here"))
        }

        if taking.contains(.cards) {
            if stopped(before: .cards) { return }
            let store = AutofillStore.shared
            var (expected, added, here) = (0, 0, 0)
            for profile in profiles where profile.cardCount > 0 {
                let id = home(profile).id
                let file = profile.folder.appending(path: "Web Data")
                let cards: [(card: SavedCard, number: String, code: String?)]
                if !profile.cards.isEmpty {
                    cards = profile.cards
                } else if let key {
                    cards = await Task.detached(operation: { ChromiumData.cards(file, key: key) }).value
                } else {
                    continue
                }
                expected += profile.cardCount
                for found in cards {
                    var card = found.card
                    card.profileID = id == Profile.defaultID ? nil : id
                    if store.cards(in: id).contains(where: {
                        $0.last4 == card.last4 && $0.expiryMonth == card.expiryMonth && $0.expiryYear == card.expiryYear
                    }) {
                        here += 1
                    } else if store.save(card, number: found.number, code: found.code) {
                        receipt?.cards += store.cards.filter { $0.id == card.id }
                        added += 1
                    }
                }
            }
            let missing = expected - added - here
            if added > 0 { landed.append(.ok("\(Self.count(added, "card")) for AutoFill")) }
            if missing > 0 {
                landed.append(.warning("\(Self.count(missing, "card")) didn't come in"))
            } else if added == 0, expected > 0 {
                landed.append(.ok("Its cards were already here"))
            }
        }

        if taking.contains(.permissions) {
            if stopped(before: .permissions) { return }
            var refused = Set<String>(), asking = Set<String>(), kinds = Set<SitePermission>(), wide = 0
            for profile in profiles {
                let home = home(profile), store = home.sitePermissions
                wide += profile.widePermissions
                for (origin, answers) in profile.permissions {
                    for (kind, allowed) in answers {
                        // an allow is the user's to give again; only a refusal is stored
                        guard store.decision(for: origin, kind, ephemeral: false) == nil else { continue }
                        if allowed {
                            asking.insert(origin)
                            kinds.insert(kind)
                        } else {
                            store.set(.deny, for: origin, kind, ephemeral: false)
                            receipt?.permissions[home.id, default: []].append((origin, kind))
                            refused.insert(origin)
                        }
                    }
                }
            }
            if !refused.isEmpty { landed.append(.ok("\(Self.count(refused.count, "site")) you refused stay refused")) }
            if !asking.isEmpty {
                let what = SitePermission.allCases.filter(kinds.contains).map { $0.label.lowercased() }
                landed.append(.note("\(Self.count(asking.count, "site")) will ask again for \(what.formatted(.list(type: .or)))"))
            }
            if wide > 0 { landed.append(.note("\(Self.count(wide, "answer")) for more than one site stayed behind")) }
            receipt?.refusedAt = .now
            if refused.isEmpty, asking.isEmpty, wide == 0 { landed.append(.ok("Its site permissions were already here")) }
        }

        if taking.contains(.unblocked) {
            if stopped(before: .unblocked) { return }
            let blocker = ContentBlocker.shared
            var sites: [String] = []
            for site in Set(profiles.flatMap(\.unblocked).map(ContentBlocker.site(of:))).sorted() {
                let kinds = BlockingKind.allCases.filter { blocker.blocks($0, on: site, ephemeral: false) }
                guard !kinds.isEmpty else { continue }
                for kind in kinds { blocker.setBlocks(kind, false, on: site, ephemeral: false) }
                receipt?.unblocked[site] = (kinds, blocker.siteChoices[site] ?? [:])
                sites.append(site)
            }
            let wide = profiles.reduce(0) { $0 + $1.wideUnblocked }
            let shown = sites.count > 4 ? sites.prefix(3) + ["\(sites.count - 3) more"] : sites[...]
            landed.append(
                sites.isEmpty ? .ok("Those sites already had blocking off here")
                    : .ok("Blocking stays off on \(shown.formatted(.list(type: .and)))"))
            if wide > 0 { landed.append(.note("\(Self.count(wide, "Shields setting")) for more than one site stayed behind")) }
        }

        if !source.leftBehind.isEmpty, !taking.isDisjoint(with: [.cookies, .history]) {
            let list = source.leftBehind.joined(separator: ", ")
            landed.append(.warning("\(name) kept the cookies and history of profiles with no spaces: \(list)"))
        }
        let pageless = routed.reduce(0) { $0 + $1.pageless }
        if pageless > 0, taking.contains(.spaces) {
            landed.append(.note("\(Self.count(pageless, "sidebar item")) with no web page, such as easels and notes, stayed in \(name)"))
        }
        phase = .done(landed)
    }

    /// into Artemis Passwords per profile
    private func importLogins(
        _ profiles: [ImportedProfile], key: Data?, home: (ImportedProfile) -> Profile
    ) async -> Line {
        let store = PasswordStore.shared
        var taken = 0
        var skipped = 0
        var kept = 0
        var failed = false
        var unopened = 0
        /// the profiles and files that gave nothing
        var shut: [String] = []
        var reason: String?
        var extras: [String] = []
        /// an export that holds passwords in plain text was read
        var plain = false
        var (written, passkeyIDs) = (Set<UUID>(), Set<String>())
        func count(_ summary: PasswordStore.ImportSummary) {
            taken += summary.added + summary.updated
            written.formUnion(summary.written)
            skipped += summary.skipped + summary.appOnly
            kept += summary.kept.count
        }
        func land(_ text: String, into profile: ImportedProfile) async {
            guard let summary = await store.importCSV(text, into: home(profile).id) else {
                failed = true
                shut.append(profile.name)
                return
            }
            count(summary)
        }
        for profile in profiles {
            switch profile.logins {
            case .chromium(let files):
                guard let key else { continue }
                let (logins, sealed) = await Task.detached { ChromiumData.logins(files, key: key) }.value
                unopened += sealed
                if !logins.isEmpty { await land(Self.csv(logins), into: profile) } else if profile.loginCount > 0 { failed = true }
            case .atelier(let file):
                guard let key else { continue }
                guard let logins = await Task.detached(operation: { AtelierImport.logins(file, key: key) }).value else {
                    failed = true
                    shut.append(profile.name)
                    reason = "Atelier's password vault didn't open"
                    continue
                }
                if !logins.isEmpty { await land(Self.csv(logins), into: profile) }
            case .csv(let file):
                if let text = Self.text(file) {
                    await land(text, into: profile)
                    plain = true
                } else {
                    failed = true
                    shut.append(profile.name)
                }
            case .csvOnly, nil:
                break
            }
        }
        if let passwordFile, let target = profiles.first(where: \.isDefault) ?? profiles.first {
            let into = home(target).id
            do {
                let report = try await ApplePasswordsImport.apply(ApplePasswordsImport.read(passwordFile, into: into), into: into)
                count(report.counts)
                kept += report.keptPasskeys.count
                passkeyIDs = Set(report.passkeys.map(\.id))
                if !report.passkeys.isEmpty { extras.append(Self.count(report.passkeys.count, "passkey")) }
                if !report.cards.isEmpty { extras.append(Self.count(report.cards.count, "card")) }
                receipt?.cards += AutofillStore.shared.cards.filter { card in report.cards.contains { $0.id == card.id } }
                plain = true
            } catch {
                failed = true
                shut.append(passwordFile.lastPathComponent)
                reason = (error as? ApplePasswordsImport.Failure)?.message
            }
        }
        // only what this step wrote, as it leaves them: a later source may update a login an earlier one added
        receipt?.logins = store.logins.filter { written.contains($0.id) }
        receipt?.passkeys = store.passkeys.filter { passkeyIDs.contains($0.id) }
        if failed, taken + skipped + kept == 0, extras.isEmpty { return .failed(reason ?? "No passwords came in") }
        var line = ([Self.count(taken, "password")] + extras).joined(separator: ", ") + " into Artemis Passwords"
        if skipped > 0 { line += " (\(skipped) already there or unusable)" }
        if kept > 0 { line += ", \(kept) kept as is where yours differ" }
        if unopened > 0 { line += ", \(unopened) couldn't be opened" }
        if !shut.isEmpty { line += ", none from \(shut.formatted(.list(type: .and)))" }
        if plain, taken + skipped + kept > 0 || !extras.isEmpty { line += ". Now delete the exported file" }
        return unopened > 0 || !shut.isEmpty ? .warning(line) : .ok(line)
    }

    private static func text(_ file: URL) -> String? {
        (try? String(contentsOf: file, encoding: .utf8)) ?? (try? String(contentsOf: file, encoding: .isoLatin1))
    }

    private static func csv(_ logins: [ImportedLogin]) -> String {
        PasswordStore.csv(
            logins.map { (name: $0.title, url: $0.url, username: $0.username, password: $0.password, code: "", notes: $0.notes) })
    }

    /// where a cookie lives, whatever its value: domain without its leading dot, name, path
    static func slot(_ cookie: HTTPCookie) -> String {
        "\(cookie.domain.trimmingPrefix("."))\u{1}\(cookie.name)\u{1}\(cookie.path)"
    }

    static func count(_ n: Int, _ noun: String) -> String {
        let plural = noun.hasSuffix("s") || noun.hasSuffix("ch") ? "es" : "s"
        return "\(n.formatted(.number.grouping(.automatic))) \(noun)\(n == 1 ? "" : plural)"
    }

    /// into the custom search engines, where a keyword already taken keeps its engine
    private static func land(_ searches: [ImportedSearch]) -> Line {
        var custom = Bangs.custom
        var added: [String] = []
        for search in searches {
            guard let bang = Bangs.make(trigger: search.keyword, name: search.name, template: search.template, suggest: ""),
                !custom.contains(where: { $0.trigger == bang.trigger })
            else { continue }
            custom.append(bang)
            added.append(bang.trigger)
        }
        guard !added.isEmpty else { return .ok("Its site searches were already here") }
        Bangs.setCustom(custom)
        let keys = added.count <= 3 ? added.formatted(.list(type: .or)) : "its keyword"
        return .ok("\(count(added.count, "site search")): type \(keys), then ⇥")
    }

    private static func same(_ a: SavedAddress, _ b: SavedAddress) -> Bool {
        [a.givenName, a.familyName, a.organization, a.street, a.city, a.region, a.postalCode, a.country, a.phone, a.email]
            == [b.givenName, b.familyName, b.organization, b.street, b.city, b.region, b.postalCode, b.country, b.phone, b.email]
    }
}
