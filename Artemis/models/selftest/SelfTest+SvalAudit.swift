// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import CryptoKit
import Foundation

extension SelfTest {
    /// a Sval data folder: two workspaces with a group and a split, Favorites with a folder, one pin for every
    /// workspace and one scoped to Work, and an archive holding one tab still put away and one restored
    static func testSvalAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let data = "Library/Application Support/Sval/Data"
        let key = SymmetricKey(size: .bits256)
        let closed = Date().timeIntervalSince1970 * 1000
        func profile(_ home: LabHome) {
            try? key.withUnsafeBytes { Data($0) }.write(to: home.url("\(data)/sval-local-key"))
            home.put(#"{"deviceId":"d1"}"#, "\(data)/sval-identity.json")
            // netwerk/cookie/CookiePersistentStorage.cpp
            home.sql(
                "\(data)/cookies.sqlite",
                """
                CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
                  host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER,
                  inBrowserElement INTEGER DEFAULT 0, sameSite INTEGER DEFAULT 0, schemeMap INTEGER DEFAULT 0,
                  isPartitionedAttributeSet INTEGER DEFAULT 0, CONSTRAINT moz_uniqueid UNIQUE (name, host, path, originAttributes));
                INSERT INTO moz_cookies (name, value, host, path, expiry, lastAccessed, creationTime, isSecure, isHttpOnly)
                  VALUES ('sc', '1', 's.example', '/', \(Int64(closed) + 86_400_000 * 30), 0, 0, 1, 0);
                """)
        }
        profile(lab)
        // engine/src/crypto.rs seal and hashed_name
        func seal(_ document: String, _ nodes: [String: [String: Any]], in home: LabHome? = nil) {
            let naming = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("sval name v1".utf8), outputByteCount: 32)
            let dir = HMAC<SHA256>.authenticationCode(for: Data(document.utf8), using: naming).map { String(format: "%02x", $0) }.joined()
            let path = "sval/ws/\(dir)/d1.json", header = Data("svl\u{1}".utf8)
            let sealing = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("sval seal v1".utf8), outputByteCount: 32)
            let plain = try! JSONSerialization.data(withJSONObject: ["schema": ["major": 2, "minor": 1], "nodes": nodes])
            let box = try! AES.GCM.seal(plain, using: sealing, authenticating: header + Data(path.utf8))
            try? (header + box.combined!).write(to: (home ?? lab).url("\(data)/\(path)"))
        }
        func node(_ kind: String, _ name: String, url: String? = nil, parent: String? = nil, _ order: String, guid: String? = nil,
            icon: String? = nil, lifecycle: [String: Any] = [:], archived: [String: Any]? = nil) -> [String: Any]
        {
            var content: [String: Any] = ["name": name]
            content["url"] = url
            content["guid"] = guid
            content["icon"] = icon
            content["archived"] = archived
            var placement: [String: Any] = ["order": order]
            placement["parent"] = parent
            return ["kind": kind, "content": content, "placement": placement, "lifecycle": lifecycle]
        }
        // types.rs Node; SvalTree.sys.mjs "workspaces", SvalFavoritesStore.sys.mjs "favorites", SvalArchive.sys.mjs "archive"
        seal("workspaces", [
            "w2": node("workspace", "Work", "8180"),
            "w1": node("workspace", "Home", "80", icon: "🏠"),
            "g": node("group", "Reading", parent: "w1", "80"),
            "r2": node("tab", "r2", url: "https://r2.example/", parent: "g", "8180"),
            "r1": node("tab", "r1", url: "https://r1.example/", parent: "g", "80"),
            "p": node("tab", "plain", url: "https://plain.example/", parent: "w1", "8180"),
            "s": node("split", "", parent: "w1", "8280"),
            "f1": node("tab", "f1", url: "https://f1.example/", parent: "s", "80"),
            "f2": node("tab", "f2", url: "https://f2.example/", parent: "s", "8180"),
            "wk": node("tab", "work", url: "https://work.example/", parent: "w2", "80"),
        ])
        seal("favorites", [
            "tb": node("folder", "", "80", guid: "toolbar_____"),
            "mn": node("folder", "", "8180", guid: "menu________"),
            "pr": node("folder", "", "8380", guid: "pins________"),
            "fa": node("folder", "Folder A", parent: "tb", "80"),
            "fx": node("favorite", "fa", url: "https://fa.example/", parent: "fa", "80"),
            "es": node("favorite", "ess", url: "https://ess.example/", parent: "tb", "8180"),
            "pn": node("favorite", "pin", url: "https://pin.example/", parent: "pr", "80"),
            "wp": node("favorite", "workpin", url: "https://workpin.example/", parent: "pr", "8180", lifecycle: ["pin_scope": ["w2"]]),
        ])
        seal("archive", [
            "a1": node("archived", "old", url: "https://old.example/", "80", archived: ["workspace_name": "Home", "closed_at": closed]),
            "a2": node("archived", "back", url: "https://back.example/", "8180", lifecycle: ["restored": true],
                archived: ["workspace_name": "Home", "closed_at": closed]),
        ])

        let manifest = ImportManifest(
            browser: "Sval",
            truth: .writerCode(link: "gitlab.com/sval-browser/sval@8b835cff (AGPL-3.0): engine/src/crypto.rs, engine/src/types.rs"),
            profiles: [
                .init(
                    name: "Sval",
                    spaces: [
                        .init(name: "Home", today: "[Reading r1.example r2.example] plain.example (f1.example|f2.example)"),
                        .init(name: "Work", pinned: "workpin.example", today: "work.example"),
                    ],
                    favourites: ["pin.example"], bookmarks: "[Favorites [Folder A fa.example] ess.example]", history: [],
                    cookies: ["s.example sc=1"], permissions: [], notImported: []),
            ],
            order: ["Home", "Work"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Sval" }) else {
            record("sval audit: a Sval data folder with no profiles.ini is found", false, "nothing detected")
            return
        }
        let archive = browser.profiles.first?.archive.map { "\($0.spaceName) \(ImportAudit.host($0.url))" } ?? []
        record("sval audit: the archive brings the tab still put away, not the restored one", archive == ["Home old.example"], "\(archive)")
        // a chain of groups past the reader's bound of 32 lands up to it and leaves the rest out
        let deep = LabHome()
        defer { deep.remove() }
        profile(deep)
        var chain = ["w": node("workspace", "Deep", "80")]
        for level in 1...40 { chain["g\(level)"] = node("group", "\(level)", parent: level == 1 ? "w" : "g\(level - 1)", "80") }
        chain["near"] = node("tab", "near", url: "https://near.example/", parent: "g3", "8180")
        chain["far"] = node("tab", "far", url: "https://far.example/", parent: "g40", "8180")
        seal("workspaces", chain, in: deep)
        func depth(_ items: [ImportedItem]) -> Int {
            items.map { if case .folder(_, _, let inside) = $0 { 1 + depth(inside) } else { 0 } }.max() ?? 0
        }
        let today = GeckoImport.detect(home: deep.home).first { $0.name == "Sval" }?.profiles.first?.spaces.first?.today ?? []
        let hosts = ImportAudit.items(today)
        record(
            "sval audit: a chain of 40 groups lands 32 deep and leaves what lies past that out",
            depth(today) == 32 && hosts.contains("near.example") && !hosts.contains("far.example"),
            "depth \(depth(today)), near \(hosts.contains("near.example")), far \(hosts.contains("far.example"))")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, manager: manager, taking: [.spaces, .bookmarks, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
