// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import SQLite3
import WebKit

/// What a fixture put into a source browser, as canonical text, written by hand from the source's format and never
/// from a reader. A nil kind is one the fixture doesn't hold, and isn't compared.
struct ImportManifest {
    enum Truth: CustomStringConvertible {
        case realApp(version: String), writerCode(link: String), observedOnly
        nonisolated var description: String {
            switch self {
            case .realApp(let version): "real app \(version)"
            case .writerCode(let link): "writer code \(link)"
            case .observedOnly: "observed only"
            }
        }
    }
    /// tabs are hosts, `[Name* a b]` a folder (`*` open), `(a|b)` a split
    struct Space: Equatable { var name: String, pinned = "", today = "" }
    struct Profile: Equatable {
        var name: String
        var spaces: [Space]?
        var favourites: [String]?
        /// as a space's tree, every folder written closed
        var bookmarks: String?
        /// "host visits", newest first
        var history: [String]?
        /// "domain name=value", sorted, domain without its leading dot
        var cookies: [String]?
        /// "keyword template", lowercased keyword without `!`, `%s` for the query, sorted
        var searches: [String]?
        /// "origin kind allowed", sorted, kind as `SitePermission.rawValue`
        var permissions: [String]?
        /// what the source holds that no reader brings, as the sheet names it
        var notImported: [String]?
    }
    var browser: String
    var truth: Truth
    var profiles: [Profile]
    /// every space by name, across profiles, in the order the sidebar takes them
    var order: [String]?
}

@MainActor
enum ImportAudit {
    static func host(_ url: String) -> String { URL(string: url)?.host() ?? url }

    /// a tab shows its home, as a landed tab shows its pinned address
    static func items(_ list: [ImportedItem], open: Bool = true) -> String {
        list.map { item in
            switch item {
            case .tab(let tab): host(tab.home ?? tab.url)
            case .split(let tabs, _): "(" + tabs.map { host($0.home ?? $0.url) }.joined(separator: "|") + ")"
            case .folder(let name, let expanded, let children):
                "[" + name + (open && expanded ? "*" : "") + (children.isEmpty ? "" : " " + items(children, open: open)) + "]"
            }
        }.joined(separator: " ")
    }

    /// pinned rows less the bookmarks folder, which renders as bookmarks
    fileprivate static func pinned(_ space: Space, skipping mark: TabFolder.ID) -> String {
        sidebar(space.pinnedEntries.filter { $0 != .folder(mark) }, in: space)
    }

    private static func sidebar(_ entries: [SidebarEntry], in space: Space, open: Bool = true) -> String {
        var seen = Set<BrowserTab.ID>()
        func tabHost(_ tab: BrowserTab) -> String { (tab.pinnedURL ?? tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL)?.host() ?? "?" }
        func walk(_ entries: [SidebarEntry]) -> String {
            entries.compactMap { entry -> String? in
                switch entry {
                case .tab(let id):
                    guard !seen.contains(id), let tab = space.tabs.first(where: { $0.id == id }) else { return nil }
                    if let group = space.splitGroup(containing: id) {
                        let panes = space.tabs(in: group)
                        seen.formUnion(panes.map(\.id))
                        return "(" + panes.map(tabHost).joined(separator: "|") + ")"
                    }
                    return tabHost(tab)
                case .folder(let id):
                    guard let folder = space.folder(id) else { return "[?]" }
                    let inner = walk(folder.children)
                    return "[" + folder.name + (open && folder.isExpanded ? "*" : "") + (inner.isEmpty ? "" : " " + inner) + "]"
                }
            }.joined(separator: " ")
        }
        return walk(entries)
    }

    private static func search(_ keyword: String, _ template: String) -> String {
        keyword.lowercased().trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "!")) + " "
            + template.replacingOccurrences(of: "{q}", with: "%s")
    }

    private static func visits(_ list: [(url: URL?, last: Date, count: Int)]) -> [String] {
        list.sorted { ($0.last, $1.url?.absoluteString ?? "") > ($1.last, $0.url?.absoluteString ?? "") }
            .map { "\($0.url?.host() ?? "?") \($0.count)" }
    }

    private static func cookie(_ cookie: HTTPCookie) -> String {
        "\(cookie.domain.trimmingPrefix(".")) \(cookie.name)=\(cookie.value)"
    }

    /// the reader's output in the manifest's shape, every kind filled; `key` unseals what needs the browser's key
    private static func read(_ browser: ImportedBrowser, key: Data?) -> [ImportManifest.Profile] {
        browser.profiles.map { profile in
            ImportManifest.Profile(
                name: profile.name,
                spaces: profile.spaces.map { ImportManifest.Space(name: $0.name, pinned: items($0.pinned), today: items($0.today)) },
                favourites: profile.favourites.map { host($0.home ?? $0.url) },
                bookmarks: items(profile.bookmarks, open: false),
                history: visits((profile.history.map(Importers.history) ?? []).map { (url: URL(string: $0.url), last: $0.lastVisited, count: $0.visitCount) }),
                cookies: profile.cookies.flatMap { Importers.cookies($0, key: key).cookies }.map(cookie).sorted(),
                searches: profile.searches.map { search($0.keyword, $0.template) }.sorted(),
                permissions: profile.permissions.flatMap { origin, kinds in kinds.map { "\(origin) \($0.key.rawValue) \($0.value)" } }
                    .sorted(),
                notImported: profile.notImported)
        }
    }

    /// What landed in Artemis from `browser`, profile by profile, limited to what its reader found: spaces in sidebar
    /// order, favourites, its bookmarks folder, and the history, cookies, searches and refusals of its destination.
    fileprivate static func landed(_ manager: TabManager, from browser: ImportedBrowser, key: Data?, into destinations: [UUID: UUID]) async
        -> [ImportManifest.Profile]
    {
        let source = read(browser, key: key)
        var out: [ImportManifest.Profile] = []
        for (profile, found) in zip(browser.profiles, source) {
            let ids = Set(profile.spaces.map(\.id))
            let target = manager.core.profile(destinations[profile.id] ?? profile.id)
            let favourites = Set(found.favourites ?? [])
            let pages = Set((found.history ?? []).map { $0.prefix { $0 != " " } }.map(String.init))
            let cookies = Set((found.cookies ?? []).map { $0.prefix { $0 != "=" } })
            let keywords = Set((found.searches ?? []).map { $0.prefix { $0 != " " } }.map(String.init))
            let mark = Importers.stableID("\(browser.bundleID)/\(profile.key)/bookmarks")
            let holder = manager.spaces.first { $0.folder(mark) != nil && $0.profileID == target?.id }
            let jar = await target?.dataStore.httpCookieStore.allCookies() ?? []
            let spaces: [ImportManifest.Space] = manager.spaces.filter { ids.contains($0.id) }.map {
                ImportManifest.Space(name: $0.name, pinned: pinned($0, skipping: mark), today: sidebar($0.todayEntries, in: $0))
            }
            let essentials: [String] = (target?.essentials ?? []).compactMap { ($0.pinnedURL ?? $0.url ?? $0.lastAttemptedURL ?? $0.pendingURL)?.host() }
            // a folder held under another profile renders as the space and profile holding it
            let stray = manager.spaces.first { $0.folder(mark) != nil }.map { "(in \($0.name) of \(manager.core.profile($0.profileID)?.name ?? "\($0.profileID)"), not \(target?.name ?? "none"))" }
            let bookmarks: String = holder.flatMap { space in space.folder(mark).map { sidebar($0.children, in: space, open: false) } } ?? stray ?? ""
            let entries: [HistoryEntry] = (target?.history.entries ?? []).filter { pages.contains($0.url.host() ?? "") }
            let history: [String] = visits(entries.map { (url: $0.url as URL?, last: $0.lastVisited, count: $0.visitCount) })
            let landedCookies: [String] = jar.map(cookie).filter { cookies.contains($0.prefix { $0 != "=" }) }.sorted()
            let bangs: [String] = target == nil ? [] : Bangs.custom.map { search($0.trigger, $0.template) }
            // an origin still asking stands for the source's allow, so allows go unverified
            var permissions: [String] = []
            for (origin, kinds) in profile.permissions {
                for (kind, allowed) in kinds {
                    switch target?.sitePermissions.decision(for: origin, kind, ephemeral: false) {
                    case .deny: permissions.append("\(origin) \(kind.rawValue) false")
                    case .allow: permissions.append("\(origin) \(kind.rawValue) stored-allow")
                    case nil: if allowed, target != nil { permissions.append("\(origin) \(kind.rawValue) true") }
                    }
                }
            }
            out.append(
                ImportManifest.Profile(
                    name: profile.name, spaces: spaces, favourites: essentials.filter(favourites.contains), bookmarks: bookmarks,
                    history: history, cookies: landedCookies,
                    searches: bangs.filter { keywords.contains(String($0.prefix { $0 != " " })) }.sorted(), permissions: permissions.sorted()))
        }
        return out
    }

    /// one line per difference, naming profile and kind; kinds the manifest holds but `actual` doesn't render are
    /// "unchecked"; with `taking`, only the kinds of those categories are compared
    static func diff(_ expected: [ImportManifest.Profile], _ actual: [ImportManifest.Profile], taking: Set<ImportCategory>? = nil)
        -> (differences: [String], unchecked: [String])
    {
        var differences: [String] = [], unchecked: [String] = []
        if expected.map(\.name) != actual.map(\.name) {
            differences.append("profiles: expected \(expected.map(\.name)), got \(actual.map(\.name))")
        }
        for (want, got) in zip(expected, actual) {
            func compare<T: Equatable>(_ kind: String, _ path: KeyPath<ImportManifest.Profile, T?>, _ category: ImportCategory? = nil) {
                if let taking, !(category.map(taking.contains) ?? false) { return }
                guard let wanted = want[keyPath: path] else { return }
                guard let found = got[keyPath: path] else { return unchecked.append("\(want.name) \(kind)") }
                if wanted != found { differences.append("\(want.name) \(kind): expected \(wanted), got \(found)") }
            }
            compare("spaces", \.spaces, .spaces)
            compare("favourites", \.favourites, .favourites)
            compare("bookmarks", \.bookmarks, .bookmarks)
            compare("history", \.history, .history)
            compare("cookies", \.cookies, .cookies)
            compare("searches", \.searches, .searches)
            compare("permissions", \.permissions, .permissions)
            compare("not imported", \.notImported)
        }
        return (differences, unchecked)
    }

    /// The audit records for one source, all against the manifest: the reader, the sheet naming what isn't imported,
    /// `taking` landed through the import sheet's own path, and a second import adding nothing. `passphrase` stands
    /// in for the browser's keychain item. Returns what landed and the first import's model, for cleanup.
    @discardableResult
    static func check(
        _ manifest: ImportManifest, browser sealed: ImportedBrowser, passphrase: Data? = nil, manager: TabManager,
        taking: Set<ImportCategory> = [.spaces, .favourites]
    ) async -> (spaces: [Space], profiles: [Profile], model: ImportModel) {
        let name = manifest.browser.lowercased()
        BrowserKeychain.labPassphrase = passphrase
        defer { BrowserKeychain.labPassphrase = nil }
        let key = passphrase == nil ? nil : try? BrowserKeychain.key(for: [], browser: sealed.name)
        let browser = key.map { Importers.unlock(sealed, key: $0) } ?? sealed
        let reader = diff(manifest.profiles, read(browser, key: key))
        SelfTest.record(
            "\(name) audit: the reader brings what the manifest holds (\(manifest.truth))", reader.differences.isEmpty,
            reader.differences.joined(separator: "; "))
        let missing = manifest.profiles.flatMap { $0.notImported ?? [] }
        if !missing.isEmpty {
            let sheet = ImportSheet.notImported(browser.profiles) ?? ""
            SelfTest.record("\(name) audit: the sheet names everything not imported", missing.allSatisfy { sheet.contains($0) }, sheet)
        }

        func land() async -> ImportModel {
            let model = ImportModel(browsers: [sealed])
            model.choose(sealed)
            model.selection = taking
            model.run(into: manager)
            // until the import leaves .working; the cap only ends a hang
            await SelfTest.settle(.seconds(120)) {
                if case .working = model.phase { return false }
                return true
            }
            return model
        }
        let kinds = taking.map { "\($0)" }.sorted()
        // history keeps the larger count, so a visit another audit left on these hosts would hide this one's
        let hosts = Set(manifest.profiles.flatMap { $0.history ?? [] }.map { String($0.prefix { $0 != " " }) })
        for profile in manager.profiles { profile.history.forget { hosts.contains($0.url.host() ?? "") } }
        let spacesBefore = Set(manager.spaces.map(\.id)), profilesBefore = Set(manager.profiles.map(\.id))
        let first = await land()
        let landing = await landed(manager, from: browser, key: key, into: first.destinations)
        let found = diff(manifest.profiles, landing, taking: taking)
        SelfTest.record(
            "\(name) audit: Artemis holds what the manifest holds of \(kinds)",
            first.taking == taking && found.differences.isEmpty && found.unchecked.isEmpty,
            "took \(first.taking.map { "\($0)" }.sorted()), \(first.phase); "
                + (found.differences + found.unchecked.map { "unchecked: \($0)" }).joined(separator: "; "))
        if let order = manifest.order {
            let ids = Set(browser.profiles.flatMap(\.spaces).map(\.id))
            let names = manager.spaces.filter { ids.contains($0.id) }.map(\.name)
            SelfTest.record("\(name) audit: the sidebar takes the spaces in the source's order", names == order, "\(names)")
        }
        let spaces = manager.spaces.filter { !spacesBefore.contains($0.id) }
        let profiles = manager.profiles.filter { !profilesBefore.contains($0.id) }

        let again = await land()
        let after = await landed(manager, from: browser, key: key, into: first.destinations)
        let added = again.receipt.map { receipt -> Int in
            let stored: Int = receipt.cookies.values.map { $0.count }.reduce(0, +) + receipt.permissions.values.map { $0.count }.reduce(0, +)
            let pages: Int = receipt.history.values.map { $0.fresh.count }.reduce(0, +)
            let rows: Int = receipt.spaces.count + receipt.folders.count + receipt.tabs.count + receipt.archive.count + receipt.searches.count
            let secrets: Int = receipt.profiles.count + receipt.logins.count + receipt.passkeys.count + receipt.addresses.count
            return stored + pages + rows + secrets + receipt.cards.count + receipt.unblocked.count
        }
        SelfTest.record(
            "\(name) audit: importing again adds nothing",
            added == 0 && after == landing && manager.spaces.count == spacesBefore.count + spaces.count
                && manager.profiles.count == profilesBefore.count + profiles.count,
            "added \(String(describing: added)); \(diff(landing, after).differences)")
        if added != 0 {
            await again.reviewTakeBack(in: manager)
            await again.takeBack(in: manager)
        }
        return (spaces, profiles, first)
    }
}

extension SelfTest {
    /// The comparer and each landing renderer: a moved tab, a lost folder and a missing kind must each show, and so
    /// must a change to each of bookmarks, history, cookies, searches and refusals after a real import.
    static func testImportAudit(manager: TabManager) async {
        let want = ImportManifest.Profile(
            name: "P", spaces: [.init(name: "S", pinned: "a.example [F* b.example]")], favourites: ["f.example"], history: ["h.example 2"],
            notImported: ["passkeys (the Passwords app keeps them)"])
        var moved = want
        moved.spaces = [.init(name: "S", pinned: "[F* b.example] a.example")]
        var flat = want
        flat.spaces = [.init(name: "S", pinned: "a.example b.example")]
        var partial = want
        partial.history = nil
        let caught = [moved, flat].map { ImportAudit.diff([want], [$0]).differences.count }
        record("import audit: a moved tab and a lost folder each show as a difference", caught == [1, 1], "\(caught)")
        let missing = ImportAudit.diff([want], [partial])
        record(
            "import audit: a kind one side doesn't render is unchecked, never a pass",
            missing.differences.isEmpty && missing.unchecked == ["P history"], "\(missing)")
        var bare = ImportedProfile(id: UUID(), key: "p", name: "P", folder: URL(fileURLWithPath: "/"))
        bare.notImported = want.notImported ?? []
        let sheet = ImportSheet.notImported([bare])
        record(
            "import audit: the sheet names what isn't imported",
            sheet == "Not imported: passkeys (the Passwords app keeps them)." && ImportSheet.notImported([]) == nil,
            sheet ?? "nil")

        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "importaudit-\(UUID().uuidString)")
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let history = root.appending(path: "history.json"), jar = root.appending(path: "cookies.sqlite")
        try? Data(
            #"[{"url":"https://ha.example/","key":"ha","title":"A","last":700000000,"count":2},{"url":"https://hb.example/","key":"hb","title":"B","last":700000100,"count":5}]"#
                .utf8
        ).write(to: history)
        var db: OpaquePointer?
        if sqlite3_open(jar.path, &db) == SQLITE_OK {
            let expiry = Int(Date().timeIntervalSince1970) + 86_400 * 3650
            sqlite3_exec(
                db,
                """
                CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT,
                  value TEXT, host TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER);
                INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, isSecure, isHttpOnly)
                  VALUES ('', 'audit', 'one', '.ca.example', '/', \(expiry), 1, 0), ('', 'other', 'two', 'cb.example', '/', \(expiry), 1, 0);
                """, nil, nil, nil)
        }
        sqlite3_close(db)
        let source = ImportedProfile(
            id: UUID(), key: "audit", name: "Audit", isDefault: true, folder: root,
            bookmarks: [.folder(name: "Bar", expanded: true, [.tab(.init(url: "https://ba.example/", title: "A")),
                .folder(name: "Sub", expanded: false, [.tab(.init(url: "https://bb.example/", title: "B"))])]),
                .tab(.init(url: "https://bc.example/", title: "C"))],
            history: .yab(history), cookies: [.gecko(jar, container: 0)],
            searches: [ImportedSearch(name: "Audit", keyword: "!Aud", template: "https://s.example/?q=%s")],
            permissions: ["https://pa.example": [.camera: false], "https://pb.example": [.microphone: true]],
            historyCount: 2, cookieCount: 2)
        let browser = ImportedBrowser(name: "Audit", bundleID: "lab.importaudit", family: .gecko, root: root, profiles: [source])
        let manifest = ImportManifest(
            browser: "Audit", truth: .observedOnly,
            profiles: [
                .init(
                    name: "Audit", bookmarks: "[Bar ba.example [Sub bb.example]] bc.example", history: ["hb.example 5", "ha.example 2"],
                    cookies: ["ca.example audit=one", "cb.example other=two"], searches: ["aud https://s.example/?q=%s"],
                    permissions: ["https://pa.example camera false", "https://pb.example microphone true"])
            ])
        let searchesBefore = Bangs.custom
        let landed = await ImportAudit.check(
            manifest, browser: browser, manager: manager, taking: [.bookmarks, .history, .cookies, .searches, .permissions])

        let home = manager.core.defaultProfile
        let mark = Importers.stableID("lab.importaudit/audit/bookmarks")
        let bar = manager.spaces.lazy.compactMap { space -> TabFolder? in
            guard case .folder(let id)? = space.folder(mark)?.children.first else { return nil }
            return space.folder(id)
        }.first
        if let holder = manager.spaces.first(where: { $0.folder(mark) != nil }),
            let real = manager.newFolder(named: "Real", in: .section(.pinned), space: holder)
        {
            let rendered = ImportAudit.pinned(holder, skipping: mark)
            record(
                "import audit: pinned rows skip the bookmarks folder, a real pinned folder still renders",
                rendered.contains("[Real") && !rendered.contains(holder.folder(mark)?.name ?? "?"), rendered)
            manager.closeFolder(real)
        } else {
            record("import audit: pinned rows skip the bookmarks folder, a real pinned folder still renders", false, "no holder")
        }
        bar?.name = "Moved"
        home.history.forget { $0.url.host() == "ha.example" }
        for cookie in await home.dataStore.httpCookieStore.allCookies() where cookie.name == "audit" {
            await home.dataStore.httpCookieStore.deleteCookie(cookie)
        }
        Bangs.setCustom(Bangs.custom.filter { $0.trigger != "aud" })
        home.sitePermissions.forget("https://pa.example", .camera)
        let changed = ImportAudit.diff(
            manifest.profiles, await ImportAudit.landed(manager, from: browser, key: nil, into: landed.model.destinations))
        let kinds = changed.differences.map { $0.prefix { $0 != ":" } }.map(String.init)
        record(
            "import audit: a change to each landed kind shows",
            kinds == ["Audit bookmarks", "Audit history", "Audit cookies", "Audit searches", "Audit permissions"] && changed.unchecked.isEmpty,
            "\(changed.differences)")

        bar?.name = "Bar"
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("import audit: the audit's import is taken back", landed.model.tookBack, "\(landed.model.phase)")
        Bangs.setCustom(searchesBefore)
        home.sitePermissions.forget("https://pa.example")
        home.history.forget { ["ha.example", "hb.example"].contains($0.url.host() ?? "") }
    }
}
#endif
