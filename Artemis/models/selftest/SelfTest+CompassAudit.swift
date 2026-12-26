// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Compass data folder written from Compass's and chromium/chromium's own writers: Chromium's profiles straight
    /// under "Compass", Compass's own space list and sidebar store beside them, sealed with Compass's own Keychain item
    static func testCompassAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/Compass"
        let us = (Int64(Date().timeIntervalSince1970) + 11_644_473_600) * 1_000_000

        lab.put(
            """
            {"profile":{"info_cache":{
             "Default":{"name":"Me","is_using_default_name":false,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_26"},
             "Profile 1":{"name":"Work","is_using_default_name":false,"avatar_icon":"chrome://theme/IDR_PROFILE_AVATAR_27"}}}}
            """, "\(root)/Local State")
        // space_directory.cc and space_service.cc: the switcher's order, then each listed profile's spaces
        lab.put(#"{"version":1,"profiles":["Default"]}"#, "\(root)/Compass Spaces.json")
        lab.put(
            #"{"version":2,"active":"5A000000-0000-4000-8000-000000000001","spaces":[{"id":"5A000000-0000-4000-8000-000000000001","name":"Home","pinned":[],"today":[]}]}"#,
            "\(root)/Default/Compass Sidebar.json")
        lab.put("{}", "\(root)/Default/Compass Sync/state.json")
        let passphrase = Data("lab fixture passphrase".utf8)
        for (folder, host) in [("Default", "compass-home.example"), ("Profile 1", "compass-work.example")] {
            lab.put("{}", "\(root)/\(folder)/Preferences")
            lab.chromiumHistory("\(root)/\(folder)/History", now: us, [(host, 2, 60, false)])
            lab.chromiumCookies("\(root)/\(folder)/Cookies", now: us, passphrase: passphrase, [(".\(host)", "sid", "1", "", false)])
        }

        let truth = ImportManifest.Truth.writerCode(
            link: "github.com/Compass-Browser/Compass@d04e289: common/user_data_dir_mac.mm, BRANDING.patch, "
                + "components/os_crypt/legacy_keychain_password.h, browser/window_sync/space_service.cc; "
                + "github.com/chromium/chromium@main: profile_manager.cc, url_database.cc, sqlite_persistent_cookie_store.cc")
        let manifest = ImportManifest(
            browser: "Compass", truth: truth,
            profiles: [
                .init(
                    name: "Me", history: ["compass-home.example 2"], cookies: ["compass-home.example sid=1"], notImported: []),
                .init(name: "Work", history: ["compass-work.example 2"], cookies: ["compass-work.example sid=1"], notImported: []),
            ])

        guard let browser = ChromiumImport.detect(home: lab.home).first(where: { $0.name == "Compass" }) else {
            record("compass audit: a Compass data folder is found", false, "\(ChromiumImport.detect(home: lab.home).map(\.name))")
            return
        }
        // the lab passphrase stands in for the Keychain, so the item is checked by name
        record(
            "compass audit: found as Compass's own app, unlocked with its own Keychain item",
            browser.bundleID == "it.cipi1965.compass" && browser.keychain == [KeychainItem(service: "Compass Safe Storage", account: "Compass")],
            "\(browser.bundleID) \(browser.keychain)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(
            manifest, browser: browser, passphrase: passphrase, manager: manager, taking: [.history, .cookies])
        await landed.model.reviewTakeBack(in: manager)
        await landed.model.takeBack(in: manager)
        record("compass audit: the import is taken back", landed.model.tookBack, "\(landed.model.phase)")
    }
}
#endif
