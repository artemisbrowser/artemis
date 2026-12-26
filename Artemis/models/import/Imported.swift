// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation

// What every browser reader hands over. Spaces, favourites, bookmarks and the
// archive are read in full; history, cookies and logins stay as file locations
// until the user ticks them.

nonisolated struct ImportedTab: Sendable, Equatable {
    /// the page the tab is on
    var url: String
    var title: String? = nil
    /// the name the user gave the tab
    var name: String? = nil
    /// a pin's home page; nil when it is `url`
    var home: String? = nil
}

nonisolated indirect enum ImportedItem: Sendable, Equatable {
    case tab(ImportedTab)
    case folder(name: String, expanded: Bool, [ImportedItem])
    case split([ImportedTab], SplitOrientation)

    /// a bookmarks file's node; `named` keeps each link's filed name over the page's own title
    init(_ node: BookmarkImport.Node, named: Bool) {
        switch node {
        case .link(let link):
            let filed = link.title.isEmpty ? nil : link.title
            self = .tab(ImportedTab(url: link.url.absoluteString, title: named ? nil : filed, name: named ? filed : nil))
        case .folder(let name, let children):
            self = .folder(name: name, expanded: false, children.map { ImportedItem($0, named: named) })
        }
    }
}

nonisolated struct ImportedSpace: Sendable, Equatable {
    /// `Importers.stableID("<bundleID>/<profileKey>/space/<key>")`
    var id: UUID
    var name: String
    /// an emoji or an SF Symbol name
    var icon: String? = nil
    /// sRGB, at most 3 used; empty takes a preset
    var colors: [RGBA] = []
    /// 0…1
    var grain: Double = 0
    var pinned: [ImportedItem] = []
    var today: [ImportedItem] = []
}

nonisolated struct ImportedArchive: Sendable, Equatable {
    var url: String
    var title: String
    var name: String? = nil
    var archivedAt: Date
    var spaceName: String
}

nonisolated struct ImportedVisit: Sendable, Equatable {
    var url: String
    var title: String
    var lastVisited: Date
    var visitCount: Int
    var typedCount: Int = 0
}

/// held only until it reaches the Keychain
nonisolated struct ImportedLogin: Sendable {
    var title: String
    var url: String
    var username: String
    var password: String
    var notes = ""
}

/// `rows` counts every cookie row read and `unsealed` those that needed the key:
/// a Chromium jar with rows and nothing unsealed means the key was wrong
nonisolated struct ImportedCookies: Sendable {
    var cookies: [HTTPCookie] = []
    var rows = 0
    /// the rows whose value the browser key seals, and those of them it opened
    var sealed = 0
    var unsealed = 0
}

nonisolated struct ImportedProfile: Sendable {
    /// the id a "New profile" destination gets; never `Profile.defaultID`
    var id: UUID
    /// stable within its browser: the folder name, store id or uuid the source uses
    var key: String
    /// the profile whose key names the bookmarks folder, so a shared set keeps one id wherever it lands
    var bookmarksKey: String? = nil
    var name: String
    var icon: String? = nil
    var isDefault = false
    var folder: URL
    var spaces: [ImportedSpace] = []
    var favourites: [ImportedTab] = []
    /// one collapsed folder per bookmark root
    var bookmarks: [ImportedItem] = []
    var archive: [ImportedArchive] = []
    var history: HistorySource? = nil
    var cookies: [CookieSource] = []
    var logins: LoginSource? = nil
    var searches: [ImportedSearch] = []
    /// `profileID` is set where they land
    var addresses: [SavedAddress] = []
    /// cards an export file holds in plain text; sealed ones stay in `Web Data` until the key opens them
    var cards: [(card: SavedCard, number: String, code: String?)] = []
    /// the user's own answers for single sites: origin → kind → allowed
    var permissions: [String: [SitePermission: Bool]] = [:]
    /// answers for patterns wider than one site, left behind
    var widePermissions = 0
    /// hosts where the user turned Brave Shields down
    var unblocked: [String] = []
    var wideUnblocked = 0
    /// its Chrome Web Store extensions, as their store pages
    var extensions: [ImportedTab] = []
    /// counted without the key, so the sheet can hide what is empty
    var historyCount = 0
    var cookieCount = 0
    var loginCount = 0
    var cardCount = 0
    /// read by `Importers.unlock` once the key is in hand
    var locked: Set<Locked> = []
    /// what was there but couldn't be read, as the sheet names it
    var unreadable: [String] = []
    /// sidebar rows with no web page, such as Arc's easels and notes, which stay behind
    var pageless = 0
    /// what no reader brings, each with where it stays, as the sheet names it: "passkeys (the Passwords app keeps them)"
    var notImported: [String] = []
    /// how the import changes what the browser kept, one sentence each, as the sheet says it
    var caveats: [String] = []
}

/// a site search the user made: its keyword, then ⇥, searches `template`, `{q}` standing for the query
nonisolated struct ImportedSearch: Sendable, Hashable {
    var name: String
    var keyword: String
    var template: String
}

nonisolated struct ImportedBrowser: Sendable, Identifiable {
    var name: String
    var bundleID: String
    var family: Family
    /// the data root detection found
    var root: URL
    var profiles: [ImportedProfile] = []
    /// tried in order; when every one is missing, `BrowserKeychain` searches by `name`
    var keychain: [KeychainItem] = []
    var wall: Wall? = nil
    /// other bundle ids that draw the icon when `bundleID` isn't installed
    var aliases: [String] = []
    /// space ids in the source's sidebar order across profiles; empty keeps profile order
    var spaceOrder: [UUID] = []
    /// names of source profiles whose cookies and history have nowhere to land
    var leftBehind: [String] = []

    var id: String { bundleID + "|" + root.path }
}

nonisolated struct KeychainItem: Sendable, Equatable {
    var service: String
    /// nil matches any account
    var account: String?
}

nonisolated enum Family: Sendable { case arc, atelier, browsa, chromium, dia, duckDuckGo, gecko, kudium, nook, refrax, safari, orion, search, tacet, yab, zephium, zigzag }

/// `exportOnly`: nothing is readable in place, only the files the browser's own Export menu writes
nonisolated enum Wall: Sendable { case fullDiskAccess, exportOnly }

nonisolated enum Locked: Sendable { case spaces, favourites, bookmarks, archive }

nonisolated enum HistorySource: Sendable {
    case chromium(URL), gecko(URL), safari(URL), orion(URL), safariExport(URL), ressac(URL)
    /// rows of `profile`, plus rows with no profile when `includeUnowned`
    case nook(URL, profile: UUID, includeUnowned: Bool)
    /// rows of these spaces; with `excluding`, every row but theirs
    case refrax(URL, spaces: [UUID], excluding: Bool)
    /// a Search-format history.json: Yab's, Search's or a fork's
    case yab(URL)
    case browsa(URL)
    /// a Zigzag profile's History.sqlite
    case zigzag(URL)
    /// Tacet's history.sqlite
    case tacet(URL)
    /// a Zephium profile-<ULID>.sqlite
    case zephium(URL)
    /// an Atelier profile's history.json
    case atelier(URL)
    /// Kudium's browsing-history.json, one row per visit
    case kudium(URL)
}

nonisolated enum CookieSource: Sendable {
    case chromium(URL), binary(URL), cookiePlist(URL)
    /// several Chromium jars landing in one profile, in a fixed order that breaks ties
    case chromiumMerged([URL])
    /// a Search store's session cookies, `session-cookies-<store>.json`
    case searchSession(URL)
    /// `container` 0 is the default; n is `userContextId=n`
    case gecko(URL, container: Int)

    /// values sealed with the browser key
    var sealed: Bool {
        switch self {
        case .chromium, .chromiumMerged: true
        case .binary, .cookiePlist, .searchSession, .gecko: false
        }
    }
}

nonisolated enum LoginSource: Sendable {
    /// `Login Data` files, sealed with the browser key
    case chromium([URL])
    /// Atelier's passwords/vault.bin, sealed whole with the browser key
    case atelier(URL)
    /// a CSV already in hand
    case csv(URL)
    /// the browser exports a CSV; `hint` says where
    case csvOnly(hint: String)
}

nonisolated enum Importers {
    /// a row that won't read is passed over, as one bad row shouldn't cost its neighbours
    struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(_ value: T?) { self.value = value }
        init(from decoder: Decoder) { value = try? T(from: decoder) }
    }

    /// a hue in degrees at saturation and lightness 0.55, as the Browsa and Zigzag palettes paint
    static func hsl(_ hue: Double, saturation: Double = 0.55, lightness l: Double = 0.55) -> RGBA {
        let a = saturation * min(l, 1 - l)
        func f(_ n: Double) -> Double {
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            return l - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return RGBA(f(0), f(8), f(4))
    }

    /// newest first, per profile
    static let historyLimit = 4000

    /// `file` as `decode` reads it; nil when missing, and also when it won't read, which adds `name` to `unread`
    static func read<T>(_ file: URL, as name: String, unread: inout [String], _ decode: (Data) -> T?) -> T? {
        if let data = try? Data(contentsOf: file), let out = decode(data) { return out }
        if FileManager.default.fileExists(atPath: file.path) { unread.append(name) }
        return nil
    }

    /// app bundles in ~/Applications, then /Applications
    static func apps(home: URL) -> [URL] {
        [home.appending(path: "Applications"), URL(filePath: "/Applications")].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".app") }
                .map { folder.appending(path: $0) }
        }
    }

    /// a version 8 UUID over SHA-256 of `namespace`, so a re-import finds what the last one made
    static func stableID(_ namespace: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(namespace.utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    /// every browser with data under `home`; never touches the keychain or sends Apple Events
    static func detect(home: URL, inContainers: Bool = true) -> [ImportedBrowser] {
        ArcImport.detect(home: home) + ChromiumImport.detect(home: home) + GeckoImport.detect(home: home)
            + SafariImport.detect(home: home)
            + OrionImport.detect(home: home) + NookImport.detect(home: home) + RefraxImport.detect(home: home)
            + YabImport.detect(home: home) + SearchImport.detect(home: home) + BrowsaImport.detect(home: home, inContainer: inContainers) + ZigzagImport.detect(home: home)
            + TacetImport.detect(home: home) + ZephiumImport.detect(home: home) + AtelierImport.detect(home: home) + KudiumImport.detect(home: home)
            + duckDuckGo(home: home)
    }

    /// DuckDuckGo, found by its app alone: its data sits sealed in its container
    private static func duckDuckGo(home: URL) -> [ImportedBrowser] {
        let ids: Set<String> = ["com.duckduckgo.macos.browser", "com.duckduckgo.mobile.ios"]
        guard let app = apps(home: home).first(where: { Bundle(url: $0)?.bundleIdentifier.map(ids.contains) == true })
        else { return [] }
        let profile = ImportedProfile(
            id: stableID("com.duckduckgo.macos.browser/default"), key: "default", name: "DuckDuckGo", folder: app,
            logins: .csvOnly(hint: "In DuckDuckGo, choose File > Export > Passwords."))
        return [
            ImportedBrowser(
                name: "DuckDuckGo", bundleID: "com.duckduckgo.macos.browser", family: .duckDuckGo, root: app,
                profiles: [profile], wall: .exportOnly, aliases: ["com.duckduckgo.mobile.ios"])
        ]
    }

    /// re-reads each profile's `locked` parts with the browser key
    static func unlock(_ browser: ImportedBrowser, key: Data) -> ImportedBrowser {
        switch browser.family {
        case .chromium, .dia: ChromiumImport.unlock(browser, key: key)
        case .arc, .atelier, .browsa, .duckDuckGo, .gecko, .kudium, .nook, .refrax, .safari, .orion, .search, .tacet, .yab, .zephium, .zigzag: browser
        }
    }

    static func history(_ source: HistorySource) -> [ImportedVisit] {
        switch source {
        case .chromium(let file): ChromiumData.history(file)
        case .gecko(let places): GeckoImport.history(places)
        case .safari(let file): SafariImport.history(file)
        case .safariExport(let json): SafariImport.exportedHistory(json)
        case .orion(let file): OrionImport.history(file)
        case .nook(let store, let profile, let unowned):
            NookImport.history(store, profile: profile, includeUnowned: unowned)
        case .refrax(let store, let spaces, let excluding): RefraxImport.history(store, spaces: spaces, excluding: excluding)
        case .yab(let file): YabImport.history(file) ?? []
        case .browsa(let file): BrowsaImport.history(file) ?? []
        case .zigzag(let file): ZigzagImport.history(file)
        case .tacet(let file): TacetImport.history(file)
        case .zephium(let file): ZephiumImport.history(file)
        case .atelier(let file): AtelierImport.history(file)
        case .kudium(let file): KudiumImport.history(file)
        case .ressac(let file): GeckoSession.ressacHistory(file)
        }
    }

    /// `key` unseals Chromium values; without it only plaintext Chromium cookies come back
    static func cookies(_ source: CookieSource, key: Data?) -> ImportedCookies {
        switch source {
        case .chromium(let file): ChromiumData.cookies(file, key: key)
        case .chromiumMerged(let files): ChromiumData.cookies(files, key: key)
        case .gecko(let file, let container): GeckoImport.cookies(file, container: container)
        case .binary(let file): ImportedCookies(cookies: BinaryCookies.read(file), rows: BinaryCookies.count(file))
        case .cookiePlist(let file): ImportedCookies(cookies: BinaryCookies.readPlist(file), rows: BinaryCookies.count(file))
        case .searchSession(let file): SearchImport.sessionCookies(file)
        }
    }
}

nonisolated extension RGBA {
    /// `RRGGBB` or `RRGGBBAA`, with or without a leading `#`
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6 || digits.count == 8, let value = UInt32(digits, radix: 16) else { return nil }
        let rgba = digits.count == 8 ? value : value << 8 | 0xFF
        self.init(
            Double(rgba >> 24) / 255, Double(rgba >> 16 & 0xFF) / 255, Double(rgba >> 8 & 0xFF) / 255,
            Double(rgba & 0xFF) / 255)
    }
}
