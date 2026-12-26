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
    /// one switch for all of a site's blocking, on public hosts so the real lists apply
    static func testSiteBlockingSwitch(manager: TabManager) async {
        let blocker = ContentBlocker.shared, defaults = UserDefaults.standard, key = "siteBlockingOffV1"
        let hosts = ["www.example.com", "example.org", "alice.github.io"], wasEnabled = blocker.isEnabled
        func settle() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }
        defer {
            for host in hosts { blocker.forgetSite(ContentBlocker.site(of: host)) }
            blocker.forgetEphemeral()
            blocker.isEnabled = wasEnabled
        }
        for host in hosts { blocker.forgetSite(ContentBlocker.site(of: host)) }

        let owners = [
            "www.bbc.co.uk": "bbc.co.uk", "alice.github.io": "alice.github.io", "x.alice.github.io": "alice.github.io",
            "me.blogspot.com": "me.blogspot.com", "me.blogspot.co.uk": "me.blogspot.co.uk", "www.me.blogspot.co.uk": "me.blogspot.co.uk",
            "me.substack.com": "me.substack.com", "www.substack.com": "substack.com", "substack.com": "substack.com",
            "me.tumblr.com": "me.tumblr.com", "me.wordpress.com": "me.wordpress.com", "127.0.0.1": "127.0.0.1", "localhost": "localhost",
        ]
        let wrong = owners.filter { ContentBlocker.site(of: $0.key) != $0.value }.map { "\($0.key) is \(ContentBlocker.site(of: $0.key))" }
        record("siteswitch: blogs that share a domain are sites of their own", wrong.isEmpty, "\(wrong)")

        blocker.isEnabled = true
        await settle()
        blocker.setBlocksAnything(false, on: "alice.github.io", ephemeral: false)
        record(
            "siteswitch: turning one github.io site off leaves the next one on",
            !blocker.blocksAnything(on: "alice.github.io", ephemeral: false) && blocker.blocksAnything(on: "bob.github.io", ephemeral: false))

        blocker.setBlocks(.ads, false, on: "www.example.com", ephemeral: false)
        let choice = blocker.siteChoices["example.com"]
        blocker.setBlocksAnything(false, on: "www.example.com", ephemeral: false)
        let offAll = BlockingKind.allCases.allSatisfy { !blocker.blocks($0, on: "example.com", ephemeral: false) }
        let stored = defaults.stringArray(forKey: key) ?? []
        blocker.setBlocksAnything(true, on: "www.example.com", ephemeral: false)
        record(
            "siteswitch: off stops every kind and is kept; on goes back to the site's own choices",
            offAll && stored.contains("example.com") && choice == [.ads: false] && blocker.siteChoices["example.com"] == choice
                && blocker.blocks(.trackers, on: "example.com", ephemeral: false) && !blocker.blocks(.ads, on: "example.com", ephemeral: false)
                && defaults.stringArray(forKey: key)?.contains("example.com") == false,
            "all off \(offAll), stored \(stored), choice \(String(describing: choice))")
        blocker.forgetSite("example.com")

        await blocker.updateLists(force: false)
        await settle()
        let tab = BrowserTab()
        func requests() async -> String {
            let probed = await probe(tab.webView, urls: [
                "tracker": "https://sb.scorecardresearch.com/beacon.js?\(UUID().uuidString)",
                "ad": "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?\(UUID().uuidString)",
            ])
            return "\(probed["tracker"] ?? "?"),\(probed["ad"] ?? "?")"
        }
        var seen: [String] = []
        for on in [true, false, true] {
            blocker.setBlocksAnything(on, on: "www.example.com", ephemeral: false)
            _ = await loadRemote(tab, "https://www.example.com/")
            seen.append(await requests())
        }
        blocker.setBlocksAnything(false, on: "www.example.com", ephemeral: false)
        _ = await loadRemote(tab, "https://example.org/")
        seen.append(await requests())
        record(
            "siteswitch: a live page blocks, stops blocking and blocks again; another site never stops",
            seen == ["blocked,blocked", "ok,ok", "blocked,blocked", "blocked,blocked"], "\(seen)")
        blocker.forgetSite("example.com")
        _ = await loadRemote(tab, "https://www.example.com/")
        let forgotten = await requests()
        record("siteswitch: forgetting a site that is only off brings its blocking back", forgotten == "blocked,blocked", forgotten)

        blocker.isEnabled = false
        blocker.setBlocksAnything(true, on: "example.org", ephemeral: false)
        record(
            "siteswitch: turned on where nothing blocks, it turns on trackers and ads for that site only",
            blocker.siteChoices["example.org"] == [.trackers: true, .ads: true] && !blocker.blocksAnything(on: "example.com", ephemeral: false),
            "\(String(describing: blocker.siteChoices["example.org"]))")
        blocker.forgetSite("example.org")
        blocker.isEnabled = true
        await settle()

        func disk() -> String { "\(defaults.stringArray(forKey: key) ?? []) \(defaults.dictionary(forKey: "siteBlockingV1") ?? [:])" }
        blocker.setBlocksAnything(false, on: "example.org", ephemeral: false)
        let before = disk()
        let incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: manager.currentProfile)
        blocker.setBlocksAnything(false, on: "example.com", ephemeral: true)
        blocker.setBlocksAnything(true, on: "example.org", ephemeral: true)
        let inside = !blocker.blocksAnything(on: "example.com", ephemeral: true) && blocker.blocksAnything(on: "example.org", ephemeral: true)
        let outside = blocker.blocksAnything(on: "example.com", ephemeral: false) && !blocker.blocksAnything(on: "example.org", ephemeral: false)
        let during = disk()
        incognito.windowWillClose()
        let gone = blocker.blocksAnything(on: "example.com", ephemeral: true) && !blocker.blocksAnything(on: "example.org", ephemeral: true)
        record(
            "siteswitch: an incognito switch reaches incognito only, never disk, and goes with the last incognito window",
            inside && outside && gone && during == before && disk() == before, "inside \(inside), outside \(outside), gone \(gone), disk \(before) then \(during)")
    }
}
#endif
