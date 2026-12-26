// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Bay data folder written from Bay's and chromium/chromium's own writers: Chromium's folder under the bundle id,
    /// Default for the default space and "Profile <space id>" for another, sealed with Bay's own Keychain item
    static func testBayAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/in.krishkalaria.bay/Chromium"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000
        let space = "Profile p-mk2a9-1"

        // Bay never sets profile.name, so Chromium's default names stand
        lab.put(
            """
            {"profile":{"info_cache":{
             "Default":{"name":"Person 1","is_using_default_name":true,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
             "\(space)":{"name":"Person 2","is_using_default_name":true,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_27"}}}}
            """, "\(root)/Local State")
        let passphrase = Data("lab fixture passphrase".utf8)
        for (folder, host) in [("Default", "bay-home.example"), (space, "bay-work.example")] {
            lab.put("{}", "\(root)/\(folder)/Preferences")
            lab.chromiumHistory("\(root)/\(folder)/History", now: us, [(host, 2, 60, false)])
            lab.chromiumCookies("\(root)/\(folder)/Cookies", now: us, passphrase: passphrase, [(".\(host)", "sid", "1", "", false)])
        }

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/krishkalaria12/bay@main: NNCoreHost.mm, chromium-safe-storage-name.patch, spaces.rs; "
                + "github.com/chromium/chromium@main: profile_manager.cc, url_database.cc, sqlite_persistent_cookie_store.cc")
        let manifest = ImportManifest(
            browser: "Bay", truth: truth,
            profiles: [
                .init(name: "Person 1", history: ["bay-home.example 2"], cookies: ["bay-home.example sid=1"]),
                .init(name: "Person 2", history: ["bay-work.example 2"], cookies: ["bay-work.example sid=1"]),
            ])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Bay" }) else {
            let names = ChromiumImport.detect(home: lab.home).map(\.name)
            record("bay audit: a Bay data folder is found", false, "\(names)")
            return
        }
        // the lab passphrase stands in for the Keychain, so the item is checked by name
        record(
            "bay audit: unlocked with Bay's own Keychain item",
            browser.keychain == [KeychainItem(service: "Bay Safe Storage", account: "Bay")], "\(browser.keychain)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager, taking: [.history, .cookies])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
