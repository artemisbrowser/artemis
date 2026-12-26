// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import CommonCrypto
import CryptoKit
import Foundation

extension SelfTest {
    /// a Chrome user-data folder written from chromium/chromium's own writers: two profiles, the pinned-tabs fallback, a
    /// session log with groups, a split, a titled window and a popup, closed tabs, bookmarks, history, sealed cookies,
    /// site searches and site settings
    static func testChromeAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Google/Chrome"
        // base::Time internal values: µs since 1601
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        func put(_ bytes: [UInt8], _ path: String) { try? Data(bytes).write(to: lab.url(path)) }

        // chrome/browser/profiles/profile_attributes_entry.cc; a default-named profile shows its GAIA given name
        lab.put(
            """
            {"profile":{"profiles_order":["Default","Profile 1"],"info_cache":{
             "Default":{"name":"Person 1","is_using_default_name":true,"gaia_name":"Lab Person","gaia_given_name":"Lab",
              "avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26","active_time":1.7e9},
             "Profile 1":{"name":"Work","is_using_default_name":false,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_12"}}}}
            """, "\(root)/Local State")

        // Default: no session log, so Chrome's pinned_tab_codec list stands in; content_settings_pref.cc exceptions,
        // chrome_zoom_level_prefs.cc zoom levels and session_startup_pref.cc startup pages
        let main = "\(root)/Default"
        lab.put(
            """
            {"pinned_tabs":[{"url":"https://cr-pin.example/"}],
             "session":{"restore_on_startup":4,"startup_urls":["https://cr-start.example/"]},
             "partition":{"per_host_zoom_levels":{"x":{"cr-zoom.example":{"last_modified":"\(us)","zoom_level":2.0}}}},
             "profile":{"content_settings":{"exceptions":{
              "geolocation":{"https://cr-maps.example:443,*":{"last_modified":"\(us)","setting":1}},
              "notifications":{"https://cr-news.example:443,*":{"last_modified":"\(us)","setting":2}},
              "popups":{"https://cr-pop.example:443,*":{"last_modified":"\(us)","setting":1}}}}}}
            """, "\(main)/Preferences")
        // components/bookmarks/browser/bookmark_codec.cc, one page filed in two folders
        func mark(_ id: Int, _ host: String) -> String {
            #"{"date_added":"\#(us)","date_last_used":"0","guid":"00000000-0000-4000-8000-\#(String(format: "%012d", id))","id":"\#(id)","name":"\#(host)","type":"url","url":"https://\#(host)/"}"#
        }
        func folder(_ id: Int, _ name: String, _ children: [String]) -> String {
            #"{"children":[\#(children.joined(separator: ","))],"date_added":"\#(us)","date_last_used":"0","date_modified":"\#(us)","guid":"00000000-0000-4000-9000-\#(String(format: "%012d", id))","id":"\#(id)","name":"\#(name)","type":"folder"}"#
        }
        lab.put(
            #"{"checksum":"0","roots":{"bookmark_bar":\#(folder(1, "Bookmarks bar", [folder(4, "A", [mark(5, "cr-dup.example")]), folder(6, "B", [mark(7, "cr-dup.example")]), mark(8, "cr-bar.example")])),"#
                + #""other":\#(folder(2, "Other bookmarks", [mark(9, "cr-other.example")])),"synced":\#(folder(3, "Mobile bookmarks", []))},"version":1}"#,
            "\(main)/Bookmarks")
        lab.chromiumHistory(
            "\(main)/History", now: us,
            [("cr-news.example", 5, 60, false), ("cr-docs.example", 2, 3_600, false), ("cr-frame.example", 1, 30, true)])

        let passphrase = Data("lab fixture passphrase".utf8)
        // neither partitioned cookie has an unpartitioned twin
        lab.chromiumCookies(
            "\(main)/Cookies", now: us, passphrase: passphrase,
            [
                (".cr-news.example", "sid", "abc", "", false),
                (".cr-embed.example", "chip", "xyz", "https://cr-top.example", true),
                (".cr-app.example", "sess", "1", "https://cr-app.example", false),
            ])
        // components/search_engines/keyword_table.cc; template_url_data_util.cc writes starter-pack rows safe_for_autoreplace
        lab.sql(
            "\(main)/Web Data",
            """
            CREATE TABLE keywords (id INTEGER PRIMARY KEY,short_name VARCHAR NOT NULL,keyword VARCHAR NOT NULL,
              favicon_url VARCHAR NOT NULL,url VARCHAR NOT NULL,safe_for_autoreplace INTEGER,originating_url VARCHAR,
              date_created INTEGER DEFAULT 0,usage_count INTEGER DEFAULT 0,input_encodings VARCHAR,suggest_url VARCHAR,
              prepopulate_id INTEGER DEFAULT 0,created_by_policy INTEGER DEFAULT 0,last_modified INTEGER DEFAULT 0,
              sync_guid VARCHAR,alternate_urls VARCHAR,image_url VARCHAR,search_url_post_params VARCHAR,
              suggest_url_post_params VARCHAR,image_url_post_params VARCHAR,new_tab_url VARCHAR,last_visited INTEGER DEFAULT 0,
              created_from_play_api INTEGER DEFAULT 0,is_active INTEGER DEFAULT 0,starter_pack_id INTEGER DEFAULT 0,
              enforced_by_policy INTEGER DEFAULT 0,featured_by_policy INTEGER DEFAULT 0,url_hash BLOB);
            INSERT INTO keywords (id, short_name, keyword, favicon_url, url, safe_for_autoreplace, prepopulate_id, is_active,
              starter_pack_id, sync_guid) VALUES
              (2, 'Google', 'google.com', '', '{google:baseURL}search?q={searchTerms}', 1, 1, 1, 0, 'g'),
              (3, 'Bookmarks', '@bookmarks', '', 'chrome://bookmarks/?q={searchTerms}', 1, 0, 1, 1, 'b'),
              (4, 'Wiki', 'crw', '', 'https://cr-wiki.example/?q={searchTerms}', 0, 0, 1, 0, 'w'),
              (5, 'Off', 'off', '', 'https://cr-off.example/?q={searchTerms}', 0, 0, 2, 0, 'o');
            """)

        // Profile 1: SNSS v3 logs, command_storage_backend.cc framing: u16 size, u8 id, body; 255 marks the initial state
        let work = "\(root)/Profile 1"
        lab.put(#"{"browser":{"theme":{"user_color2":-12417548}},"pinned_tabs":[{"url":"https://cr-ignored.example/"}]}"#, "\(work)/Preferences")
        lab.chromiumHistory("\(work)/History", now: us, [("cr-work.example", 1, 120, false)])
        func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
        // base::Pickle: u32 payload size, each field padded to 4 bytes
        struct Pickle {
            var body: [UInt8] = []
            mutating func add<T: FixedWidthInteger>(_ value: T) {
                withUnsafeBytes(of: value.littleEndian) { body += $0 }
                while body.count % 4 != 0 { body.append(0) }
            }
            mutating func string(_ text: String) {
                add(Int32(text.utf8.count))
                body += text.utf8
                while body.count % 4 != 0 { body.append(0) }
            }
            mutating func string16(_ text: String) {
                add(Int32(text.utf16.count))
                for unit in text.utf16 { withUnsafeBytes(of: unit.littleEndian) { body += $0 } }
                while body.count % 4 != 0 { body.append(0) }
            }
            var bytes: [UInt8] { withUnsafeBytes(of: UInt32(body.count).littleEndian, Array.init) + body }
        }
        func snss(_ commands: [(UInt8, [UInt8])]) -> [UInt8] {
            (commands + [(255, [])]).reduce(Array("SNSS".utf8) + le(Int32(3))) { $0 + le(UInt16($1.1.count + 1)) + [$1.0] + $1.1 }
        }
        // serialized_navigation_entry.cc WriteToPickle, behind the tab id
        func navigation(_ tab: Int32, _ index: Int32, _ host: String) -> [UInt8] {
            var p = Pickle()
            p.add(tab); p.add(index); p.string(host.contains(":") ? host : "https://\(host)/"); p.string16(host); p.string("")
            p.add(Int32(0)); p.add(Int32(0)); p.string(""); p.add(Int32(2)); p.string(""); p.add(Int32(0)); p.add(us)
            p.string16(""); p.add(Int32(200)); p.add(Int32(0)); p.add(Int32(0)); p.add(Int64(-1)); p.add(Int64(-1)); p.add(Int64(-1))
            p.add(Int32(0))
            return p.bytes
        }
        func pair(_ a: Int32, _ b: Int32) -> [UInt8] { le(a) + le(b) }
        // session_service_commands.cc: TabGroupPayload and SplitTabPayload are {id, pad, u64 high, u64 low, bool, pad}
        func token(_ tab: Int32, _ high: UInt64) -> [UInt8] { le(tab) + [0, 0, 0, 0] + le(high) + le(UInt64(1)) + [1] + Array(repeating: 0, count: 7) }
        func titled(_ window: Int32, _ title: String) -> [UInt8] {
            var p = Pickle()
            p.add(window); p.string(title)
            return p.bytes
        }
        func groupData(_ high: UInt64, _ title: String, colour: UInt32, collapsed: Bool) -> [UInt8] {
            var p = Pickle()
            p.add(high); p.add(UInt64(1)); p.string16(title); p.add(colour); p.add(Int32(collapsed ? 1 : 0)); p.add(Int32(0))
            return p.bytes
        }
        func splitData(_ high: UInt64) -> [UInt8] {
            var p = Pickle()
            p.add(high); p.add(UInt64(1)); p.add(Double(0.5).bitPattern); p.string("Vertical")
            return p.bytes
        }
        // BuildCommandsForBrowser: bounds, type, title, then each tab's window, pin, group, split, history, index
        typealias Tab = (id: Int32, pages: [String], pinned: Bool, group: UInt64?, split: UInt64?)
        func window(_ id: Int32, type: Int32, title: String?, selected: Int32, _ tabs: [Tab]) -> [(UInt8, [UInt8])] {
            var out: [(UInt8, [UInt8])] = [(14, le(id) + le(Int32(0)) + le(Int32(0)) + le(Int32(1200)) + le(Int32(800)) + le(Int32(1))), (9, pair(id, type))]
            if let title { out.append((31, titled(id, title))) }
            for (index, tab) in tabs.enumerated() {
                out.append((0, pair(id, tab.id)))
                out.append((21, le(tab.id) + [0, 0, 0, 0] + le(us)))
                if tab.pinned { out.append((12, le(tab.id) + [1, 0, 0, 0])) }
                if let group = tab.group { out.append((25, token(tab.id, group))) }
                if let split = tab.split { out.append((36, token(tab.id, split))) }
                for (n, page) in tab.pages.enumerated() { out.append((6, navigation(tab.id, Int32(n), page))) }
                out.append((7, pair(tab.id, Int32(tab.pages.count - 1))))
                out.append((2, pair(tab.id, Int32(index))))
            }
            out.append((8, pair(id, selected)))
            return out
        }
        var session: [(UInt8, [UInt8])] = window(
                1, type: 0, title: nil, selected: 1,
                [
                    (10, ["cr-old.example", "cr-pin1.example"], true, nil, nil), (11, ["cr-mail.example"], false, nil, nil),
                    (12, ["cr-r1.example"], false, 7, nil), (13, ["cr-r2.example"], false, 7, nil),
                    (14, ["cr-sa.example"], false, nil, 9), (15, ["cr-sb.example"], false, nil, 9),
                    (16, ["cr-l1.example"], false, 8, nil),
                ])
        session += [(27, groupData(7, "Read", colour: 2, collapsed: false)), (27, groupData(8, "Later", colour: 5, collapsed: true)), (37, splitData(9))]
        session += window(2, type: 0, title: "Trip", selected: 0, [(20, ["cr-trip.example"], false, nil, nil), (21, ["about:blank"], false, nil, nil)])
        session += window(3, type: 1, title: nil, selected: 0, [(30, ["cr-popup.example"], false, nil, nil)])
        session.append((20, le(Int32(1))))
        put(snss(session), "\(work)/Sessions/Session_\(us)")
        // tab_restore_service_impl.cc: SelectedNavigationInTabPayload2 {id, index among persisted, close time}, then pages
        let closed: [(UInt8, [UInt8])] = [
            (4, pair(40, 1) + le(us - 5_000_000)), (1, navigation(40, 0, "cr-prev.example")), (1, navigation(40, 1, "cr-gone.example")),
        ]
        put(snss(closed), "\(work)/Sessions/Tabs_\(us)")

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/chromium/chromium@main: profile_attributes_entry.cc, session_service_commands.cc, "
                + "command_storage_backend.cc, tab_restore_service_impl.cc, bookmark_codec.cc, url_database.cc, "
                + "sqlite_persistent_cookie_store.cc, keyword_table.cc, content_settings_pref.cc")
        let manifest = ImportManifest(
            browser: "Chrome", truth: truth,
            profiles: [
                .init(
                    name: "Lab", spaces: [.init(name: "Lab", pinned: "cr-pin.example")], favourites: [],
                    bookmarks: "[Bookmarks bar [A cr-dup.example] [B cr-dup.example] cr-bar.example] [Other bookmarks cr-other.example]",
                    history: ["cr-news.example 5", "cr-docs.example 2"], cookies: ["cr-app.example sess=1", "cr-news.example sid=abc"],
                    searches: ["crw https://cr-wiki.example/?q=%s"],
                    permissions: ["https://cr-maps.example location true", "https://cr-news.example notifications false"],
                    notImported: ["cookies of embedded sites", "startup pages", "zoom levels per site", "pop-up exceptions"]),
                .init(
                    name: "Work",
                    spaces: [
                        .init(
                            name: "Work", pinned: "cr-pin1.example",
                            today: "cr-mail.example [Read* cr-r1.example cr-r2.example] (cr-sa.example|cr-sb.example) [Later cr-l1.example]"),
                        .init(name: "Trip", today: "cr-trip.example"),
                    ],
                    favourites: [], bookmarks: "", history: ["cr-work.example 1"], cookies: [], searches: [], permissions: []),
            ],
            order: ["Lab", "Work", "Trip"])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Chrome" }) else {
            record("chrome audit: a Chrome data folder is found", false, "nothing detected")
            return
        }
        let archived = browser.profiles.flatMap(\.archive).map { ImportAudit.host($0.url) }
        record("chrome audit: the archive holds the closed tab's last page", archived == ["cr-gone.example"], "\(archived)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager,
            taking: [.spaces, .bookmarks, .history, .cookies, .searches, .permissions])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}

extension LabHome {
    /// components/history/core/browser/url_database.cc v70; `now` and `age` as in base::Time (µs since 1601) and seconds
    func chromiumHistory(_ path: String, now us: Int64, _ rows: [(host: String, visits: Int, age: Int64, hidden: Bool)]) {
        sql(
            path,
            """
            CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
            INSERT INTO meta VALUES ('version', '70'), ('last_compatible_version', '16');
            CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT,url LONGVARCHAR,title LONGVARCHAR,
              visit_count INTEGER DEFAULT 0 NOT NULL,typed_count INTEGER DEFAULT 0 NOT NULL,last_visit_time INTEGER NOT NULL,
              hidden INTEGER DEFAULT 0 NOT NULL);
            """
                + rows.map {
                    "INSERT INTO urls(url, title, visit_count, typed_count, last_visit_time, hidden) VALUES "
                        + "('https://\($0.host)/', '\($0.host)', \($0.visits), 0, \(us - $0.age * 1_000_000), \($0.hidden ? 1 : 0));"
                }.joined())
    }

    /// os_crypt mac: "v10", then AES-128-CBC with PBKDF2-SHA1("saltysalt", 1003) of the keychain passphrase, IV of spaces
    func osCrypt(_ plain: [UInt8], passphrase: Data) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        _ = passphrase.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), raw.baseAddress?.assumingMemoryBound(to: CChar.self), passphrase.count,
                Array("saltysalt".utf8), 9, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        }
        var out = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128)
        var written = 0
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        _ = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv,
            plain, plain.count, &out, out.count, &written)
        return Array("v10".utf8) + out.prefix(written)
    }

    /// net/extras/sqlite/sqlite_persistent_cookie_store.cc v24, which seals SHA-256(host_key) ahead of the value
    func chromiumCookies(
        _ path: String, now us: Int64, passphrase: Data,
        _ rows: [(host: String, name: String, value: String, partition: String, crossSite: Bool)]
    ) {
        func sealed(_ value: String, host: String) -> String {
            let plain = Array(SHA256.hash(data: Data(host.utf8))) + Array(value.utf8)
            return "X'" + osCrypt(plain, passphrase: passphrase).map { String(format: "%02x", $0) }.joined() + "'"
        }
        let later = us + 86_400 * 30 * 1_000_000
        let values = rows.map {
            "(\(us), '\($0.host)', '\($0.partition)', '\($0.name)', '', \(sealed($0.value, host: $0.host)), '/', \(later), 1, 1, \(us), "
                + "1, 1, 1, \($0.partition.isEmpty ? 1 : 0), 2, 443, \(us), 0, \($0.crossSite ? 1 : 0))"
        }
        sql(
            path,
            """
            CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
            INSERT INTO meta VALUES ('version', '24'), ('last_compatible_version', '24');
            CREATE TABLE cookies(creation_utc INTEGER NOT NULL,host_key TEXT NOT NULL,top_frame_site_key TEXT NOT NULL,
              name TEXT NOT NULL,value TEXT NOT NULL,encrypted_value BLOB NOT NULL,path TEXT NOT NULL,expires_utc INTEGER NOT NULL,
              is_secure INTEGER NOT NULL,is_httponly INTEGER NOT NULL,last_access_utc INTEGER NOT NULL,has_expires INTEGER NOT NULL,
              is_persistent INTEGER NOT NULL,priority INTEGER NOT NULL,samesite INTEGER NOT NULL,source_scheme INTEGER NOT NULL,
              source_port INTEGER NOT NULL,last_update_utc INTEGER NOT NULL,source_type INTEGER NOT NULL,
              has_cross_site_ancestor INTEGER NOT NULL);
            INSERT INTO cookies VALUES \(values.joined(separator: ", "));
            """)
    }
}
#endif
