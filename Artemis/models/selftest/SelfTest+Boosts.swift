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
    /// a Boost's style is in place before first paint and leaves without a reload; a script runs only once
    /// this Mac's owner approved it, never in incognito, never on a store page; a planted public-suffix
    /// Boost applies nowhere; Boost changes leave the controllers' other scripts alone
    static func testBoosts(manager: TabManager) async {
        let host = "boost.selftest.example"
        UserDefaults.standard.removeObject(forKey: BoostInjection.darkKey)
        record("boosts: Dark recolours unless the filter is chosen", BoostInjection.dark == .recolour, "\(BoostInjection.dark)")
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        defer { UserDefaults.standard.removeObject(forKey: BoostInjection.darkKey) }
        let boost = Boost(host: host, css: "body { margin: 31px }", js: "document.title = 'planted'")
        BoostStore.shared.merge([boost])
        BoostStore.shared.setEnabled(boost, true)
        func same(_ other: Boost?, on: Bool = true) -> Bool {
            other?.host == host && other?.css == boost.css && other?.js == boost.js && other?.isEnabled == on
        }
        func create(_ site: String) -> Boost? {
            let made = BoostStore.shared.create(host: site)
            if made == nil { record("boosts: a Boost for \(site) can be made", false) }
            return made
        }
        let usable = BoostStore.isUsable
        record(
            "boosts: only every site or a plain dotted host name may hold a Boost",
            usable("example.com") && usable(Boost.everySite)
                && ["", "*.com", "a/b", "1", "0.1", "168.0.1", "localhost", "Example.com", "example.com.", "com", "co.uk"]
                    .allSatisfy { !usable($0) })
        let saved = AppStorageLocation.loadDurable([Boost].self, from: AppStorageLocation.file("boosts.json"))
        record("boosts: a scripted Boost is saved to disk as it was", same(saved?.first { $0.id == boost.id }))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        let exported = (try? encoder.encode(BackupArchive.make(from: manager)))
            .flatMap { try? decoder.decode(BackupArchive.self, from: $0) }
        record("boosts: an exported backup carries it unchanged", same(exported?.boosts.first { $0.id == boost.id }))
        BoostStore.shared.remove(boost)
        if let exported { BackupIO.restore(exported, options: .init(spaces: false, preferences: false), into: manager) }
        record(
            "boosts: restoring that backup brings it back switched off, otherwise unchanged",
            same(BoostStore.shared.boosts.first { $0.id == boost.id }, on: false))
        BoostStore.shared.setEnabled(boost, true)
        if let stored = BoostStore.shared.boosts.first(where: { $0.id == boost.id }) {
            BoostStore.shared.edit(stored, unsaved: true) {
                $0.zaps = ["#private"]
                $0.zapNames = ["#private": "Private page text"]
            }
        }
        do {
            let onDisk = AppStorageLocation.loadDurable([Boost].self, from: AppStorageLocation.file("boosts.json"))?
                .first { $0.id == boost.id }
            let held = BoostStore.shared.boosts.first { $0.id == boost.id }
            record(
                "boosts: an incognito edit leaves a saved Boost as it is, on disk and in this run",
                onDisk != nil && onDisk?.zaps == nil && held?.zaps == nil && same(held),
                "\(onDisk?.zaps ?? []) \(held?.zaps ?? [])")
        }
        if let incognito = await Scripting.openWindow(incognito: true), let window = BrowserWindows.shared.window(of: incognito) {
            let made = Boost(host: "incognito-" + host)
            BoostStore.shared.put(made, unsaved: true)
            var kept = Boost(host: "kept-incognito-" + host)
            BoostStore.shared.put(kept, unsaved: true)
            kept.css = "p { color: red }"
            BoostStore.shared.put(kept, unsaved: false)
            window.close()
            await settle { incognito.privateSpace == nil }
            record(
                "boosts: a Boost made in incognito is gone once the last incognito window closes",
                !BoostStore.shared.boosts.contains { $0.id == made.id } && BoostStore.shared.unsaved.isEmpty,
                "\(BoostStore.shared.boosts.map(\.host))")
            let stored = AppStorageLocation.loadRows([Boost].self, from: AppStorageLocation.file("boosts.json")) ?? []
            record(
                "boosts: a Boost made in incognito and then changed in a normal window is kept",
                [stored, BoostStore.shared.boosts].allSatisfy { $0.first { $0.id == kept.id }?.css == kept.css })
            BoostStore.shared.remove(kept)
        } else {
            record("boosts: an incognito window opens", false)
        }
        BoostStore.shared.merge([Boost(host: "arrived-" + host, js: "document.title = 'arrived'")])
        let typed = BoostStore.shared.create(host: "typed-" + host)
        for site in ["arrived-", "typed-"] {
            guard var open = BoostStore.shared.boosts.first(where: { $0.host == site + host }) else { continue }
            if site == "typed-" { open.js = "document.title = 'typed'" }
            BoostStore.shared.save(open)
        }
        let arrived = BoostStore.shared.boosts.first { $0.host == "arrived-" + host }
        let written = BoostStore.shared.boosts.first { $0.host == "typed-" + host }
        record(
            "boosts: the editor's Save approves code typed there, never code that arrived unapproved",
            typed != nil && written.map(BoostInjection.isTrusted) == true && arrived.map(BoostInjection.isTrusted) == false,
            "typed \(written.map(BoostInjection.isTrusted) ?? false) arrived \(arrived.map(BoostInjection.isTrusted) ?? true)")
        [arrived, written].compactMap { $0 }.forEach(BoostStore.shared.remove)
        var titled = Boost(host: "named-" + host)
        (titled.zaps, titled.zapNames) = (["#inbox"], ["#inbox": "“Private page text”"])
        let bare = BoostStore.file(of: titled), whole = try? JSONEncoder().encode(titled)
        for (file, what) in [(bare, "a Boost's file leaves out the page text its zaps are named by, and imports"), (whole, "a file with zap names still imports")] {
            let took = file.map(BoostStore.shared.importFile) == true
            let landed = BoostStore.shared.boosts.first { $0.host == titled.host }
            let quotes = file.map { String(decoding: $0, as: UTF8.self).contains("Private page text") } ?? true
            record("boosts: \(what)", took && landed?.zaps == ["#inbox"] && landed?.isEnabled == false && quotes == (file == whole), "took \(took) quotes \(quotes)")
            landed.map(BoostStore.shared.remove)
        }
        BoostStore.shared.merge([Boost(host: Boost.everySite, css: "p { margin: 1px }", js: "document.title = 'hidden'")])
        if var every = BoostStore.shared.boosts.first(where: { $0.host == Boost.everySite }) {
            BoostInjection.trust(every)
            every.css = "p { margin: 2px }"
            BoostStore.shared.save(every)
            let stays = BoostStore.shared.boosts.first { $0.id == every.id }.map(BoostInjection.isTrusted) == true
            every.host = "moved-" + host
            BoostStore.shared.save(every)
            let moved = BoostStore.shared.boosts.first { $0.id == every.id }
            record(
                "boosts: moving every site's Boost to one site asks for a review of the script it came with",
                stays && moved?.host == "moved-" + host && moved.map(BoostInjection.isTrusted) == false,
                "CSS edit kept approval \(stays), then \(moved?.host ?? "nil") approved \(moved.map(BoostInjection.isTrusted) ?? true)")
            BoostStore.shared.remove(every)
        } else {
            record("boosts: every site's Boost to move", false)
        }

        // `parsed`: the body's margin as the page's own parser-time script saw it, before first paint
        func load(_ tab: BrowserTab, _ site: String) async -> (title: String?, margin: String?, parsed: String?) {
            tab.webView.loadHTMLString(
                "<html><head><title>Clean</title></head><body><script>window.parsed = getComputedStyle(document.body).marginTop"
                    + "</script>b<p class=ad>ad</p></body></html>", baseURL: URL(string: "https://\(site)/"))
            await settle(.seconds(6)) { tab.url?.host() == site && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(300))
            return await probe(tab)
        }
        func probe(_ tab: BrowserTab) async -> (title: String?, margin: String?, parsed: String?) {
            let read = (try? await tab.webView.evaluateJavaScript(
                "[document.title, getComputedStyle(document.body).marginTop, String(window.parsed)]")) as? [String]
            return (read?[0], read?[1], read?[2])
        }

        // Boosts apply only while their add-on is installed, served here from loopback
        let (manifest, base) = (Addons.manifest, Addons.base)
        let payload = Data("window.BoostEditor = {}".utf8)
        var tampered = payload
        tampered[0] ^= 1
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let path = "/boosts/editor-\(sha.prefix(8)).js"
        let pin = AddonDownload.Entry(sha256: sha, size: payload.count)
        let editor = Addons.file(.boosts, "editor.js", pin)
        guard let good = serveFiles([path: payload]), let bad = serveFiles([path: tampered]),
            let gone = serveFiles([:])
        else { return record("boosts: the loopback servers start", false) }
        close(gone.socket)
        defer {
            close(good.socket)
            close(bad.socket)
            Addons.shared.uninstall(.boosts)
            (Addons.manifest, Addons.base) = (manifest, base)
        }
        Addons.manifest[.boosts] = ["editor.js": pin]
        Addons.shared.uninstall(.boosts)
        let tab = BrowserTab()
        var seen = await load(tab, "www." + host)
        record(
            "boosts: until the add-on is installed no Boost applies and Boosts' settings stay hidden",
            seen.margin == "8px" && !SettingID.boosts.isAvailable && SettingID.boostsAddon.isAvailable, "\(seen)")
        Addons.base = URL(string: "http://127.0.0.1:\(gone.port)/")!
        await Addons.shared.install(.boosts)
        let offline = Addons.shared.failed[.boosts] != nil && !Addons.shared.installed.contains(.boosts)
        Addons.base = URL(string: "http://127.0.0.1:\(bad.port)/")!
        await Addons.shared.install(.boosts)
        record(
            "boosts: offline, or with a file whose hash doesn't match, the add-on fails cleanly and stores nothing",
            offline && Addons.shared.failed[.boosts] != nil && !Addons.shared.installed.contains(.boosts)
                && !FileManager.default.fileExists(atPath: editor.path))
        Addons.base = URL(string: "http://127.0.0.1:\(good.port)/")!
        await Addons.shared.install(.boosts)
        record(
            "boosts: installing the add-on stores its verified files",
            Addons.shared.installed.contains(.boosts) && Addons.data(.boosts, "editor.js") == payload)

        func review(_ edit: (inout Boost) -> Void) -> String {
            var boost = Boost(host: "example.com")
            edit(&boost)
            let shown = BoostReview(boost: boost) {}
            return shown.power + " " + shown.reach
        }
        let told = [
            review { $0.js = "1" }, review { ($0.css, $0.js) = ("p {}", "1") }, review { ($0.js, $0.inPrivate) = ("1", true) },
            review { $0.css = "p {}" }, review { ($0.host, $0.css, $0.js) = (Boost.everySite, "p {}", "1") },
        ]
        let frames = "It also runs where another site shows example.com inside its own page."
        record(
            "boosts: a review names the subdomains, the frames and the incognito windows its code reaches",
            told[0].hasPrefix("It can read and change everything on example.com and its subdomains, including what you type there.") && told[0].hasSuffix(frames)
                && told[1].hasSuffix(frames + " Its CSS also applies in incognito windows, but its script doesn't.")
                && told[2].hasSuffix(frames + " Also runs in incognito windows.")
                && told[3...].allSatisfy { $0.hasSuffix(" It also applies in incognito windows.") && !$0.contains("inside its own page") },
            told.joined(separator: " | "))

        if let exported {
            let asked = BackupIO.restoreAlert(for: exported).informativeText
            record(
                "boosts: the restore dialog says how many Boosts arrive, that they arrive switched off, and where to turn them on",
                asked.contains("\(exported.boosts.count) Boost") && asked.contains("switched off") && asked.contains("in Settings › Boosts."),
                asked)
        }

        seen = await load(tab, "www." + host)
        record(
            "boosts: a restored Boost, once switched on, applies neither its CSS nor its script until approved here",
            seen.margin == "8px" && seen.title == "Clean", "\(seen)")
        BoostInjection.trust(boost)
        seen = await load(tab, "www." + host)
        record(
            "boosts: once approved here, its CSS styles its site and subdomains before first paint and its script runs",
            seen.parsed == "31px" && seen.margin == "31px" && seen.title == "planted", "\(seen)")
        seen = await load(tab, "other-" + host)
        record("boosts: a site that only ends in the Boost's host is untouched", seen.margin == "8px" && seen.title == "Clean", "\(seen)")
        let incognito = BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()))
        seen = await load(incognito, host)
        record("boosts: incognito takes the style, never the script", seen.margin == "31px" && seen.title == "Clean", "\(seen)")
        var edited = boost
        edited.js = "document.title = 'edited elsewhere'"
        BoostStore.shared.update(edited)
        seen = await load(tab, host)
        record("boosts: a script changed since approval is held back again", seen.title == "Clean", "\(seen)")

        var moved = edited
        moved.js = boost.js
        BoostStore.shared.update(moved)
        BoostInjection.trust(moved)
        let approved = await load(tab, host)
        moved.host = "moved-" + host
        BoostStore.shared.update(moved)
        seen = await load(tab, moved.host)
        BoostStore.shared.update(edited)
        let copies = BoostStore.shared.merge([Boost(id: edited.id, host: "copied-" + host, js: boost.js)])
        let copy = BoostStore.shared.boosts.first { $0.host == "copied-" + host }
        record(
            "boosts: an approved script moved to another site is held back, and a restored Boost never takes a taken id",
            approved.title == "planted" && seen.title == "Clean" && copies == 1 && copy != nil && copy?.id != edited.id,
            "\(approved) \(seen) \(copies)")
        if let copy { BoostStore.shared.remove(copy) }

        let keeper = WKUserScript(source: "window.kept = 1", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        let controller = tab.webView.configuration.userContentController
        controller.addUserScript(keeper)
        BoostInjection.trust(edited)
        let styledPage = await load(tab, host)
        BoostStore.shared.setEnabled(edited, false)
        seen = await probe(tab)
        record(
            "boosts: turning a Boost off unstyles open pages without a reload",
            styledPage.margin == "31px" && seen.margin == "8px", "\(styledPage) \(seen)")
        BoostStore.shared.setEnabled(edited, true)
        _ = await load(tab, host)
        let kept = (try? await tab.webView.evaluateJavaScript("window.kept")) as? Int
        record("boosts: Boost changes leave the controller's other scripts in place", kept == 1)
        controller.perform(NSSelectorFromString("_removeUserScript:"), with: keeper)

        UserDefaults.standard.set(false, forKey: BoostInjection.enabledKey)
        BoostInjection.refresh()
        seen = await load(tab, host)
        record("boosts: with Boosts off in Settings no Boost applies", seen.margin == "8px", "\(seen)")
        UserDefaults.standard.removeObject(forKey: BoostInjection.enabledKey)
        BoostStore.shared.remove(edited)

        var stores = ""
        for (site, store) in [("google.com", "chromewebstore.google.com"), ("mozilla.org", "x.addons.mozilla.org")] {
            guard var planted = create(site) else { continue }
            planted.js = "document.title = 'planted'"
            BoostStore.shared.update(planted)
            BoostInjection.trust(planted)
            let elsewhere = await load(tab, "www." + site)
            seen = await load(tab, store)
            stores += elsewhere.title == "planted" && seen.title == "Clean" ? "ok " : "\(site): \(elsewhere) \(seen) "
            BoostStore.shared.remove(planted)
        }
        record("boosts: an approved script never runs on an extension store page or a subdomain of one", stores == "ok ok ", stores)
        do {
            let planted = Boost(host: "co.uk", css: "body { margin: 31px }")
            BoostStore.shared.put(planted, unsaved: false)
            BoostInjection.trust(planted)
            seen = await load(tab, "planted.co.uk")
            record("boosts: a Boost on a public suffix applies nowhere", seen.margin == "8px", "\(seen)")
            BoostStore.shared.remove(planted)
        }
        do {
            var moving = Boost(host: "from-" + host, js: "document.title = 'planted'")
            moving.zaps = ["p.ad"]
            BoostStore.shared.put(moving, unsaved: false)
            BoostInjection.trust(moving)
            func shown(_ site: String) async -> String {
                let seen = await load(tab, site)
                let ad = (try? await tab.webView.evaluateJavaScript("getComputedStyle(document.querySelector('.ad')).display")) as? String
                return "\(seen.title ?? "-") \(ad ?? "-")"
            }
            let before = await shown(moving.host)
            BoostStore.shared.edit(moving, unsaved: false) { $0.host = "to-" + host }
            let left = await shown("from-" + host)
            let arrived = await shown("to-" + host)
            record(
                "boosts: a Boost moved to another site by hand takes its zaps and approved script there and leaves the old site clean",
                before == "planted none" && left == "Clean block" && arrived == "planted none", "\(before) | \(left) | \(arrived)")
            BoostStore.shared.boosts.first { $0.id == moving.id }.map(BoostStore.shared.remove)
        }
        do {
            final class Saved { var brightness: [Double?] = [] }
            let saved = Saved()
            let stepped = Boost(host: "step-" + host)
            let pane = NSHostingView(
                rootView: BoostStylePane(boost: stepped) { saving, edit in
                    var after = stepped
                    edit(&after)
                    if saving { saved.brightness.append(after.style?.brightness) }
                }
                .environment(manager)
                .frame(width: 320, height: 600))
            pane.frame = NSRect(x: 0, y: 0, width: 320, height: 600)
            let window = NSWindow(contentRect: pane.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = pane
            window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            func labelled(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
                if ax(e, "accessibilityLabel") as? String == label { return e }
                guard depth < 60 else { return nil }
                return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                    .compactMap { ($0 as? NSObject).flatMap { labelled(label, in: $0, depth: depth + 1) } }.first
            }
            var slider: NSObject?
            await settle { slider = labelled("Brightness", in: pane); return slider != nil }
            _ = slider?.perform(Selector(("accessibilityPerformIncrement")))
            try? await Task.sleep(for: .milliseconds(150))
            let stored = saved.brightness.last ?? nil
            record(
                "boosts: VoiceOver's increment on a style slider saves the stepped value",
                slider != nil && stored.map { abs($0 - 1.05) < 0.001 } == true, "\(slider != nil) \(saved.brightness)")
        }
        if let first = create("one." + host), var second = create("two." + host) {
            let store = BoostStore.shared
            let refused = ["https://ONE.\(host)/page", "co.uk", "localhost", ""].allSatisfy { store.create(host: $0) == nil }
            for taken in ["one." + host, "com"] {
                second.host = taken
                store.update(second)
            }
            let kept = store.boosts.first { $0.id == second.id }?.host
            record(
                "boosts: Add Boost and the editor's Save never put a second Boost on a site, or one on a site no Boost can use",
                refused && kept == "two." + host && store.boosts.filter { $0.host == "one." + host }.count == 1,
                "\(refused) \(kept ?? "nil")")
            var snapshot = first
            store.edit(first, unsaved: false) { $0.zaps = ["p.ad"] }
            snapshot.css = "p { color: red }"
            store.save(snapshot)
            let saved = store.boosts.first { $0.id == first.id }
            record(
                "boosts: Settings' Save keeps the zaps and style the panel added while the editor was open",
                saved?.zaps == ["p.ad"] && saved?.css == "p { color: red }", "\(String(describing: saved))")
            store.remove(first)
            store.remove(second)
            let www = store.create(host: "https://www.three.\(host)/")
            let found = BoostStore.site(of: URL(string: "https://www.three.\(host)/a")).flatMap(store.covering)
            record(
                "boosts: a Boost added for a www. site is the one its pages find",
                www != nil && www?.host == "three." + host && found?.id == www?.id, "\(www?.host ?? "nil")")
            www.map(store.remove)
        }

        let other = manager.createProfile(name: "SelfTest Boosts", icon: "person")
        if var scoped = create(host) {
            scoped.css = "body { margin: 31px }"
            scoped.js = "document.title = 'planted'"
            scoped.profile = other.id
            BoostStore.shared.update(scoped)
            BoostInjection.trust(scoped)
            let there = await load(
                BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: ProfileStore.dataStore(for: other.id))),
                host)
            let here = await load(tab, host)
            let hereIncognito = await load(
                BrowserTab(
                    configuration: BrowserTab.defaultConfiguration(
                        dataStore: ProfileStore.makePrivate(parent: Profile.defaultID))), host)
            record(
                "boosts: a Boost kept to one profile applies there, never in another profile or its incognito",
                there.margin == "31px" && there.title == "planted" && here.margin == "8px" && here.title == "Clean"
                    && hereIncognito.margin == "8px", "\(there) \(here) \(hereIncognito)")

            scoped.profile = nil
            scoped.inPrivate = true
            scoped.zaps = ["p.ad", "p[[unparsed"]
            BoostStore.shared.update(scoped)
            BoostInjection.trust(scoped)
            let incognito = BrowserTab(
                configuration: BrowserTab.defaultConfiguration(dataStore: ProfileStore.makePrivate(parent: other.id)))
            seen = await load(incognito, host)
            record("boosts: a Boost allowed in incognito runs its script there", seen.title == "planted", "\(seen)")
            let zapped = (try? await tab.webView.evaluateJavaScript(
                "getComputedStyle(document.querySelector('.ad')).display")) as? String
            seen = await probe(tab)
            record(
                "boosts: zapped elements stay hidden, and a selector that doesn't parse costs only itself",
                zapped == "none" && seen.margin == "31px", "\(zapped ?? "nil") \(seen)")
            BoostStore.shared.remove(scoped)
        }
        manager.deleteProfile(other)

        func page(_ tab: BrowserTab, _ js: String) async -> String? {
            (try? await tab.webView.evaluateJavaScript(js)) as? String
        }
        if var reaching = create(host) {
            reaching.js = "window.boosted = 'yes'; document.title = 'planted'"
            BoostStore.shared.update(reaching)
            BoostInjection.trust(reaching)
            let apart = await load(tab, host)
            let hidden = await page(tab, "String(window.boosted)")
            reaching.pageAccess = true
            BoostStore.shared.update(reaching)
            let held = await load(tab, host)
            BoostInjection.trust(reaching)
            seen = await load(tab, host)
            let shared = await page(tab, "String(window.boosted)")
            record(
                "boosts: a script keeps to its own world until given page access, which needs approving again",
                apart.title == "planted" && hidden == "undefined" && held.title == "Clean" && seen.title == "planted"
                    && shared == "yes", "\(apart) \(hidden ?? "nil") \(held) \(seen) \(shared ?? "nil")")
            BoostStore.shared.remove(reaching)
        }

        if var all = create(Boost.everySite) {
            all.css = "body { margin: 31px }"
            all.js = "document.title = 'planted'"
            all.zaps = ["p.ad"]
            BoostStore.shared.update(all)
            let before = await load(tab, host)
            let zapped = await page(tab, "getComputedStyle(document.querySelector('.ad')).display")
            BoostInjection.trust(all)
            let here = await load(tab, host)
            let there = await load(tab, "unrelated.selftest.example")
            let store = await load(tab, "chromewebstore.google.com")
            record(
                "boosts: the every-site Boost hides its zaps at once, its CSS only once approved here, and never runs a script",
                before.margin == "8px" && zapped == "none" && here.margin == "31px" && there.margin == "31px"
                    && there.title == "Clean" && store.margin == "8px", "\(before) \(zapped ?? "nil") \(here) \(there) \(store)")
            all.css = "body { margin: 32px }"
            BoostStore.shared.update(all)
            seen = await load(tab, host)
            record("boosts: every-site CSS changed since approval is held back again", seen.margin == "8px", "\(seen)")
            BoostStore.shared.remove(all)
        }
        if var site = create(host), var all = create(Boost.everySite) {
            site.css = "body { margin: 31px }"
            BoostStore.shared.update(site)
            BoostInjection.trust(site)
            all.css = "body { margin: 5px }"
            BoostStore.shared.update(all)
            BoostInjection.trust(all)
            let added = await load(tab, host)
            all.css = "body { margin: 6px }"
            BoostStore.shared.update(all)
            BoostInjection.trust(all)
            let edited = await load(tab, host)
            let elsewhere = await load(tab, "unrelated.selftest.example")
            record(
                "boosts: a site's Boost wins over the every-site Boost, whichever was added or edited last",
                added.margin == "31px" && edited.margin == "31px" && elsewhere.margin == "6px", "\(added) \(edited) \(elsewhere)")
            BoostStore.shared.remove(all)
            BoostStore.shared.remove(site)
        }

        if var styled = create(host) {
            styled.style = BoostStyle(
                tint: 128, tintAmount: 0.4, dark: true, font: "Georgia", contrast: 1.2, brightness: 0.9, saturation: 1.1, grey: 0.5, sepia: 0.2,
                lineSpacing: 2, letterSpacing: 0.1, width: 60, textCase: "uppercase")
            BoostStore.shared.update(styled)
            func computed() async -> [String] {
                tab.webView.loadHTMLString(
                    "<html><body><p style='font-size:16px'>text</p><a href='/'>link</a><code>code</code><img><picture><img></picture></body></html>",
                    baseURL: URL(string: "https://\(host)/styled"))
                await settle(.seconds(6)) { tab.url?.path() == "/styled" && !tab.webView.isLoading }
                try? await Task.sleep(for: .milliseconds(300))
                return (try? await tab.webView.evaluateJavaScript(
                    """
                    (() => { const s = q => getComputedStyle(document.querySelector(q)); const p = s('p');
                    return [s('html').filter, s('img').filter, '', '', p.fontFamily, p.lineHeight,
                    p.letterSpacing, p.textTransform, s('body').maxWidth, s('code').fontFamily, s('body').marginTop] })()
                    """)) as? [String] ?? []
            }
            var got = await computed()
            record(
                "boosts: each quick control reaches the page as the style it names, leaving code alone",
                got.count == 11
                    && got[0]
                        == "invert(1) hue-rotate(180deg) brightness(0.9) contrast(1.2) saturate(1.1) grayscale(0.5) sepia(0.2)"
                    && got[1] == "invert(1) hue-rotate(180deg)"
                    && got[4].contains("Georgia") && got[5] == "32px" && got[6] == "1.6px" && got[7] == "uppercase" && got[8] != "none"
                    && !got[9].contains("Georgia"), "\(got)")
            let nested = await page(
                tab, "[getComputedStyle(document.querySelector('picture')).filter, getComputedStyle(document.querySelector('picture img')).filter].join('|')")
            record(
                "boosts: in Dark an image inside a picture is turned back once, and the picture keeps no filter",
                got.count == 11 && nested == "none|" + got[1], nested ?? "nil")
            styled.style = BoostStyle(
                tint: .infinity, font: #"x"; } body { margin: 31px } p { font-family: "y"#, brightness: 99, width: 1e9,
                textCase: "none; } body { margin: 31px } p { color: red")
            styled.zaps = ["x {} body { margin: 31px } y", "@import url(//elsewhere.selftest.example/); z", "code"]
            BoostStore.shared.update(styled)
            got = await computed()
            let codeHidden = await page(tab, "getComputedStyle(document.querySelector('code')).display")
            record(
                "boosts: a style or zap from elsewhere can't carry CSS of its own, and its numbers are kept in range",
                got.count == 11 && got[0] == "brightness(1.5)" && got[7] == "none" && styled.quickCSS.contains("200.00ch") && got[10] == "8px"
                    && codeHidden == "none" && !styled.quickCSS.contains("@import"), "\(got) \(codeHidden ?? "nil")")
            let leaky = [
                "p[x", "a /* x", "p:is(.y", "a[title='x", "b\\", "p]", "q\nr", #"url(x"y)[")"#, #"URL(x"y)[")"#, #"\75rl(x"y)[")"#,
            ]
            let closed = [
                #"a[title="x]y"]"#, "p:not(.a, .b)", #"[data-testid="a\"b"]"#, "nav > ul li:nth-of-type(2)", #"a[href="url(x)"]"#,
            ]
            (styled.style, styled.zaps) = (nil, leaky + ["code"])
            BoostStore.shared.update(styled)
            _ = await computed()
            let codeAfter = await page(tab, "getComputedStyle(document.querySelector('code')).display")
            let judged = !leaky.contains(where: Boost.isContained) && closed.allSatisfy(Boost.isContained)
            record(
                "boosts: a zap that leaves a bracket, quote or comment open, or opens a url(, is dropped, so the zaps after it still hide",
                codeAfter == "none" && judged, "\(codeAfter ?? "nil") \(judged)")
            var usable = Boost(host: "dark.selftest.example"), suffix = Boost(host: "co.uk")
            usable.style = BoostStyle(dark: true)
            suffix.style = BoostStyle(dark: true)
            for boost in [usable, suffix] { BoostStore.shared.put(boost, saving: false, unsaved: true) }
            let usableDark = BoostInjection.darkens(URL(string: "https://dark.selftest.example/"), profile: tab.loginProfile)
            let suffixDark = BoostInjection.darkens(URL(string: "https://www.example.co.uk/"), profile: tab.loginProfile)
            for boost in [usable, suffix] { BoostStore.shared.remove(boost) }
            record(
                "boosts: a stored Boost on a host Boosts can't use, such as a public suffix, darkens no page",
                usableDark && !suffixDark, "usable \(usableDark) suffix \(suffixDark)")
            BoostStore.shared.remove(styled)
        }

        await testBoostMedia(manager: manager, host: host)
        await testBoostRecolour(manager: manager, host: host)
        await testBoostDarkJudge(manager: manager, host: host)
        await testBoostDormantPin(manager: manager)
        await testBoostDarkScopes(manager: manager, host: host)
        // only when named: it holds a page open for minutes
        if groups.contains("boostsrest") { await testBoostRecolourRest(manager: manager, host: host) }
        if groups.contains("boostsdarklive") { await testBoostDarkJudgeLive(manager: manager) }

        if let parent = create(host) {
            let deep = URL(string: "https://www.deep.\(host)/a")
            var draft = Boost(host: "deep." + host)
            draft.style = BoostStyle(brightness: 0.8)
            BoostStore.shared.put(draft, saving: false, unsaved: false)
            let onDisk = AppStorageLocation.loadDurable([Boost].self, from: AppStorageLocation.file("boosts.json"))
            seen = await load(tab, "deep." + host)
            let previewed = await page(tab, "getComputedStyle(document.documentElement).filter")
            BoostStore.shared.put(draft, unsaved: false)
            let kept = AppStorageLocation.loadDurable([Boost].self, from: AppStorageLocation.file("boosts.json"))
            record(
                "boosts: the panel edits the closest Boost for the page's site, previews without saving, then saves",
                BoostStore.site(of: deep) == "deep." + host && BoostStore.site(of: URL(string: "artemis://settings")) == nil
                    && BoostStore.shared.covering("deep." + host)?.id == draft.id
                    && BoostStore.shared.covering("other." + host)?.id == parent.id && previewed == "brightness(0.8)"
                    && onDisk?.contains { $0.id == draft.id } == false && kept?.contains { $0.id == draft.id } == true,
                "\(previewed ?? "nil")")
            BoostStore.shared.remove(draft)
            BoostStore.shared.remove(parent)
            manager.isAgentPanelVisible = true
            manager.toggleBoostPanel()
            let swapped = manager.isBoostPanelVisible && !manager.isAgentPanelVisible
            manager.toggleBoostPanel()
            record("boosts: the Boost panel takes the agent panel's place", swapped && !manager.isBoostPanelVisible)
            if var shared = create(host) {
                shared.css = "body { margin: 31px }"
                shared.js = "document.title = 'shared'"
                shared.profile = UUID()
                shared.inPrivate = true
                BoostStore.shared.update(shared)
                BoostInjection.trust(shared)
                let file = BoostStore.file(of: shared) ?? Data()
                let refused = BoostStore.shared.importFile(file)
                BoostStore.shared.remove(shared)
                let taken = BoostStore.shared.importFile(file) && !BoostStore.shared.importFile(Data("{}".utf8))
                let arrived = BoostStore.shared.boosts.first { $0.host == host }
                record(
                    "boosts: an exported Boost comes back switched off under a new id with no profile, incognito reach or approval, and never over a site's own Boost",
                    !refused && taken && arrived?.id != shared.id && arrived?.isEnabled == false && arrived?.profile == nil
                        && arrived?.inPrivate == nil && arrived?.js == shared.js && arrived.map(BoostInjection.isTrusted) == false
                        && !String(decoding: file, as: UTF8.self).contains(shared.profile?.uuidString ?? "-"))
                arrived.map(BoostStore.shared.remove)
            }
            var named = Boost(host: "named." + host)
            named.name = String(repeating: "n", count: 300)
            let incoming = [
                Boost(host: "big." + host, css: String(repeating: "a", count: (64 << 10) + 1)),
                Boost(host: "crowded." + host, zaps: Array(repeating: "p", count: 501)), named,
            ]
            let took = incoming.compactMap(BoostStore.file(of:)).map(BoostStore.shared.importFile)
            let cut = BoostStore.shared.boosts.first { $0.host == "named." + host }
            record(
                "boosts: a file or backup past 64 KB of code or 500 zaps is refused, and a long name is cut to 100 characters",
                took == [false, false, true] && cut?.name?.count == 100, "\(took) \(cut?.name?.count ?? -1)")
            cut.map(BoostStore.shared.remove)
            if var owned = create(host) {
                owned.js = "document.title = 'owned'"
                BoostStore.shared.update(owned)
                BoostInjection.trust(owned)
                BoostStore.shared.edit(owned, unsaved: false) { $0.js = "document.title = 'mine'" }
                let edited = BoostStore.shared.boosts.first { $0.id == owned.id }
                BoostStore.shared.update(owned)
                record(
                    "boosts: a change made by hand keeps the Boost's approval; the same change arriving any other way holds its script back",
                    edited.map(BoostInjection.isTrusted) == true && edited?.js.contains("mine") == true && !BoostInjection.isTrusted(owned))
                BoostStore.shared.remove(owned)
            }
        }

        final class Picks { var all: [String] = [] }
        let picks = Picks()
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        _ = await load(tab, host)
        /// waits for the picker, then clicks the page's ad
        func clickAd(in tab: BrowserTab) async {
            await settle {
                (try? await tab.webView.evaluateJavaScript("typeof window.zapStop", in: nil, contentWorld: BoostInjection.world))
                    as? String == "function"
            }
            _ = try? await tab.webView.evaluateJavaScript(
                """
                (() => { const box = document.querySelector('.ad').getBoundingClientRect();
                for (const type of ['mousemove', 'click']) window.dispatchEvent(new MouseEvent(type,
                  { clientX: box.left + 2, clientY: box.top + 2, bubbles: true, cancelable: true })) })()
                """, in: nil, contentWorld: BoostInjection.world)
        }
        func zap(keep: Bool) async -> String? {
            let before = picks.all.count
            let picking = Task { await BoostZap.pick(in: tab, keep: keep) { picks.all.append($0.selector) } }
            await clickAd(in: tab)
            await settle {
                if keep { return picks.all.count > before }
                return await page(tab, "document.querySelector('.ad').style.display") == "none"
            }
            BoostZap.stop()
            await picking.value
            return await page(tab, "document.querySelector('.ad').style.display + '|' + typeof window.zapStop")
        }
        let zapKept = await zap(keep: true)
        let zapOnce = await zap(keep: false)
        record(
            "boosts: Zap reports a selector for the element clicked, or hides it on this page alone, and leaves nothing behind",
            picks.all == ["p.ad", "p.ad"] && zapKept == "|undefined" && zapOnce == "none|undefined" && BoostZap.picking == nil,
            "\(picks.all) \(zapKept ?? "nil") \(zapOnce ?? "nil")")

        var busy = Boost(host: host)
        busy.zaps = (0..<199).map { "div.z\($0)" } + ["p.ad"]
        busy.style = BoostStyle(lineSpacing: 1.7, width: 60)
        BoostStore.shared.put(busy, unsaved: false)
        let rows = String(repeating: "<div><span>row</span><p>text</p></div>", count: 10_000)
        tab.webView.loadHTMLString(
            "<html><body><main><section><span>target</span></section>\(rows)<p class=ad>ad</p></main></body></html>",
            baseURL: URL(string: "https://\(host)/huge"))
        await settle(.seconds(10)) { tab.url?.path() == "/huge" && !tab.webView.isLoading }
        let rerendered = await page(
            tab,
            """
            (() => { history.pushState({}, '', '/next'); const fresh = document.createElement('p'); fresh.className = 'ad';
            document.querySelector('main').append(fresh); const ads = [...document.querySelectorAll('.ad')];
            return ads.length + ':' + ads.every(e => getComputedStyle(e).display === 'none') + ':' + (document.querySelectorAll('*').length > 30000) })()
            """)
        let pickedBefore = picks.all.count
        let picking = Task { await BoostZap.pick(in: tab, keep: true) { picks.all.append($0.selector) } }
        await settle {
            (try? await tab.webView.evaluateJavaScript("typeof window.zapStop", in: nil, contentWorld: BoostInjection.world))
                as? String == "function"
        }
        _ = try? await tab.webView.evaluateJavaScript(
            """
            (() => { const old = document.querySelector('section span'), box = old.getBoundingClientRect();
            const at = { clientX: box.left + 2, clientY: box.top + 2, bubbles: true, cancelable: true };
            window.dispatchEvent(new MouseEvent('mousemove', at));
            old.replaceWith(Object.assign(document.createElement('span'), { textContent: 'target' }));
            window.dispatchEvent(new MouseEvent('click', at)) })()
            """, in: nil, contentWorld: BoostInjection.world)
        await settle { picks.all.count > pickedBefore }
        BoostZap.stop()
        await picking.value
        let repicked: String? = picks.all.count > pickedBefore ? picks.all[pickedBefore] : nil
        let lands = try? await tab.webView.callAsyncJavaScript(
            "return document.querySelector(s) === document.querySelector('section span')",
            arguments: ["s": repicked ?? ""], in: nil, contentWorld: .page) as? Bool
        record(
            "boosts: on a 30,000-element page that re-renders and moves to a new URL, 200 zaps and a style hold, and Zap picks an element the page just replaced",
            rerendered == "2:true:true" && lands == true && repicked.map(Boost.isContained) == true,
            "\(rerendered ?? "nil") \(repicked ?? "nil") \(String(describing: lands))")
        BoostStore.shared.remove(busy)

        let live = manager.newTab(url: nil, select: true)
        _ = await load(live, host)
        BoostStore.shared.put(Boost(host: host, isEnabled: false), unsaved: false)
        manager.isBoostPanelVisible = false
        manager.zap()
        let opened = manager.isBoostPanelVisible && manager.boostPane == .zap && manager.isZapping
        await clickAd(in: live)
        var adShown: String?
        await settle {
            adShown = await page(live, "getComputedStyle(document.querySelector('.ad')).display")
            return adShown == "none"
        }
        let zapped: Boost? = BoostStore.shared.covering(host)
        let zappedList: [String] = zapped?.zaps ?? []
        manager.zap()
        await settle { !manager.isZapping }
        let stillZapping: Bool = manager.isZapping
        let hidden: Bool = adShown == "none"
        let savedAd: Bool = zappedList == ["p.ad"]
        let zapWorked: Bool = opened && savedAd && hidden && !stillZapping
        let zapDetail: String = "\(opened) \(zappedList) \(adShown ?? "nil") \(stillZapping)"
        record(
            "boosts: Hide Elements opens the panel on Zap, a click there saves the element to the site's Boost and hides it at once, and asking again ends it",
            zapWorked, zapDetail)
        record("boosts: a Zap kept into a switched-off Boost turns it on", zapped?.isEnabled == true && hidden, zapDetail)

        let oldFile = Data(#"{"id":"\#(UUID())","host":"old.example","css":"","js":"","isEnabled":true,"zaps":["div.cookie-banner"]}"#.utf8)
        let old = try? JSONDecoder().decode(Boost.self, from: oldFile)
        let carried = zapped.flatMap(BoostStore.file).flatMap { try? JSONDecoder().decode(Boost.self, from: $0) }
        let names = [
            zapped?.zapTitle("p.ad"), carried?.zapTitle("p.ad"), old?.zapTitle("div.cookie-banner"),
            Boost.zapName("body > div:nth-of-type(3) > aside"), Boost.zapName(#"button[aria-label="Close"]"#),
        ]
        record(
            "boosts: a zap is listed by a name read off the element, and one from an .artemisboost file or without a name is named from its selector",
            names == ["Ad “ad”", "Ad", "Cookie banner", "Sidebar", "“Close”"], "\(names)")

        func display() async -> String? { await page(live, "getComputedStyle(document.querySelector('.ad')).display") }
        func rings() async -> Int? {
            try? await live.webView.evaluateJavaScript("window.zapRings?.length ?? 0", in: nil, contentWorld: BoostInjection.world) as? Int
        }
        /// the ad's display and outline count while its row is hovered, then after
        func peek() async -> String {
            var during: String?, after: String?
            BoostZap.peek("p.ad", on: true, in: live)
            await settle { during = await display(); return during != "none" }
            let ringsOn = await rings()
            BoostZap.peek("p.ad", on: false, in: live)
            await settle { after = await display(); return after == "none" }
            return "\(during ?? "nil") \(ringsOn ?? -1) \(after ?? "nil") \(await rings() ?? -1)"
        }
        let peekedSaved = await peek()

        BoostStore.shared.edit(BoostStore.shared.covering(host) ?? Boost(host: host), unsaved: false) { ($0.zaps, $0.zapNames) = (nil, nil) }
        await settle { await display() == "block" }
        manager.zap(keep: false)
        await clickAd(in: live)
        await settle { live.onceZaps.count == 1 }
        manager.endZap()
        let listed = live.onceZaps.map(\.selector)
        let savedOnce = BoostStore.shared.covering(host)?.zaps ?? []
        let peekedOnce = await peek()
        live.reload()
        await settle(.seconds(10)) { live.onceZaps.isEmpty && !live.webView.isLoading }
        if !live.onceZaps.isEmpty { _ = await load(live, host) }
        let reloaded = await display()
        record(
            "boosts: hovering a zap's row shows it outlined on the page, and leaving hides it again",
            peekedSaved == "block 1 none 0" && peekedOnce == "block 1 none 0", "\(peekedSaved) | \(peekedOnce)")
        record(
            "boosts: Hide Until Reload lists its pick under Until Reload and saves nothing, and a reload clears both the list and the hiding",
            listed == ["p.ad"] && savedOnce.isEmpty && live.onceZaps.isEmpty && reloaded == "block",
            "\(listed) \(savedOnce) \(live.onceZaps.map(\.selector)) \(reloaded ?? "nil")")

        let content: NSView? = BrowserWindows.shared.window(of: manager)?.contentView
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func marks(in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            let id: String = ax(e, "accessibilityIdentifier") as? String ?? ""
            let own: [String] = id.hasPrefix("site-settings") ? [id] : []
            let children: [NSObject] = ax(e, "accessibilityChildren") as? [NSObject] ?? []
            return own + children.flatMap { marks(in: $0, depth: depth + 1) }
        }
        func shownMarks(_ want: String) async -> Set<String> {
            var found: Set<String> = []
            await settle {
                found = Set(content.map { marks(in: $0) } ?? [])
                return found == [want]
            }
            return found
        }
        let defaults = UserDefaults.standard
        let priorLook: Any? = defaults.object(forKey: BoostInjection.indicatorKey)
        var looks: [String] = []
        for look in BoostInjection.Indicator.allCases {
            defaults.set(look.rawValue, forKey: BoostInjection.indicatorKey)
            let want: String = "site-settings-boost-\(look.rawValue)"
            let found: Set<String> = await shownMarks(want)
            looks.append(found == [want] ? look.rawValue : "\(look.rawValue)≠\(found.sorted())")
        }
        defaults.set(priorLook, forKey: BoostInjection.indicatorKey)

        /// the median grey of the opaque pixels `face` draws over light and dark chrome
        func inks(_ face: some View) -> [CGFloat] {
            [(Color.black, NSAppearance.Name.darkAqua), (Color.white, .aqua)].map { ink, appearance in
                let host = NSHostingView(rootView: face.environment(\.chromeInk, ink))
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(x: 0, y: 0, width: 22, height: 22)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return -1 }
                host.cacheDisplay(in: host.bounds, to: rep)
                let greys = (0..<rep.pixelsWide).flatMap { x in
                    (0..<rep.pixelsHigh).compactMap { y in
                        rep.colorAt(x: x, y: y).flatMap { $0.alphaComponent >= 0.5 ? $0.usingColorSpace(.deviceGray)?.whiteComponent : nil }
                    }
                }.sorted()
                return greys.isEmpty ? -1 : greys[greys.count / 2]
            }
        }
        let neighbour = inks(Image(systemName: "link").modifier(ChromeButtonFace(isHovering: false, boxSize: 22, inUrlBar: true)))
        let faces: [(String, [CGFloat])] = ([nil] + BoostInjection.Indicator.allCases).map { mark in
            (mark?.rawValue ?? "none", inks(SiteSettingsGlyph(mark: mark)))
        }
        let matched = faces.allSatisfy { name, greys in
            name == BoostInjection.Indicator.tint.rawValue || zip(greys, neighbour).allSatisfy { $0 >= 0 && abs($0 - $1) < 0.15 }
        }
        record(
            "boosts: the site-settings glyph wears its neighbours' ink over light and dark chrome with no Boost, Dot or Bolt",
            matched && neighbour.allSatisfy { $0 >= 0 } && neighbour[0] < 0.3 && neighbour[1] > 0.7,
            "link \(neighbour) " + faces.map { "\($0.0) \($0.1)" }.joined(separator: " "))

        if var away = BoostStore.shared.covering(host) {
            away.profile = UUID()
            BoostStore.shared.put(away, unsaved: false)
        }
        let scopedAway: Set<String> = await shownMarks("site-settings")
        record(
            "boosts: the indicator stays off where the site's Boost is kept to another profile",
            scopedAway == ["site-settings"], "\(scopedAway.sorted())")
        zapped.map(BoostStore.shared.remove)
        let cleared: Set<String> = await shownMarks("site-settings")
        let allLooks: [String] = BoostInjection.Indicator.allCases.map(\.rawValue)
        let lookWorked: Bool = looks == allLooks && cleared == ["site-settings"]
        record(
            "boosts: the address bar's indicator follows Settings' Dot, Bolt or Tint while a Boost is on, and goes when it's gone",
            lookWorked, "\(looks) \(cleared.sorted())")

        manager.zap()
        let pickingLive: Bool = manager.isZapping
        let elsewhereTab = manager.newTab(url: nil, select: true)
        await settle { !manager.isZapping }
        let switchedOff: Bool = !manager.isZapping && BoostZap.picking == nil
        manager.close(elsewhereTab)
        manager.selectedTabID = live.id
        UserDefaults.standard.set(false, forKey: BoostInjection.enabledKey)
        manager.isBoostPanelVisible = false
        manager.zap()
        let offZap: Bool = manager.isBoostPanelVisible && !manager.isZapping
        UserDefaults.standard.removeObject(forKey: BoostInjection.enabledKey)
        record(
            "boosts: switching tabs ends a Zap under way, and with Boosts off Zap opens the panel without picking",
            pickingLive && switchedOff && offZap, "\(pickingLive) \(switchedOff) \(offZap)")

        final class Flag { var on = false }
        let otherEnded = Flag()
        Task {
            await BoostZap.pick(in: live, keep: true) { _ in }
            otherEnded.on = true
        }
        await settle {
            (try? await live.webView.evaluateJavaScript("typeof window.zapStop", in: nil, contentWorld: BoostInjection.world))
                as? String == "function"
        }
        manager.endZap()
        let leftAlone: Bool = BoostZap.picking === live && !manager.isZapping
        BoostZap.stop()
        await settle(.seconds(5)) { otherEnded.on }
        record(
            "boosts: a Zap started after one ended in a hidden tab, and ending a Zap with none under way, leave the picker under way alone",
            leftAlone && otherEnded.on, "\(leftAlone) \(otherEnded.on)")

        let privateTab = manager.newTab(
            configuration: BrowserTab.defaultConfiguration(dataStore: ProfileStore.makePrivate(parent: Profile.defaultID)), select: true)
        _ = await load(privateTab, host)
        manager.zap()
        await clickAd(in: privateTab)
        await settle { BoostStore.shared.covering(host)?.zaps?.isEmpty == false }
        manager.endZap()
        let secret: Boost? = BoostStore.shared.covering(host)
        let onDisk = AppStorageLocation.loadDurable([Boost].self, from: AppStorageLocation.file("boosts.json")) ?? []
        let backedUp = BackupArchive.make(from: manager).boosts
        var leaks: [String] = []
        if onDisk.contains(where: { $0.host == host }) { leaks.append("disk") }
        if backedUp.contains(where: { $0.host == host }) { leaks.append("backup") }
        record(
            "boosts: a Boost made by a Zap in incognito applies but never reaches boosts.json, a backup or sync",
            secret?.zaps == ["p.ad"] && leaks.isEmpty, "\(String(describing: secret?.zaps)) \(leaks)")
        secret.map(BoostStore.shared.remove)
        manager.close(privateTab)
        manager.selectedTabID = live.id

        func shownValues(_ label: String, in e: NSObject, depth: Int = 0) -> [String] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            let described = (ax(e, "accessibilityValueDescription") as? String).flatMap { $0.isEmpty ? nil : $0 }
            let own: [String] = ax(e, "accessibilityLabel") as? String == label ? [described ?? ax(e, "accessibilityValue").map { "\($0)" } ?? ""] : []
            let children: [NSObject] = ax(e, "accessibilityChildren") as? [NSObject] ?? []
            return own + children.flatMap { shownValues(label, in: $0, depth: depth + 1) }
        }
        var odd = Boost(host: host)
        odd.style = BoostStyle(font: "Selftest Sans", width: 80)
        let imported: Bool = BoostStore.file(of: odd).map(BoostStore.shared.importFile) ?? false
        (manager.boostPane, manager.isBoostPanelVisible) = (.style, true)
        var widthShown: [String] = []
        var fontShown: [String] = []
        await settle {
            widthShown = content.map { shownValues("Reading width", in: $0) } ?? []
            fontShown = content.map { shownValues("Font", in: $0) } ?? []
            return widthShown.contains("80 ch") && fontShown.contains("Selftest Sans")
        }
        let storedWidth: Double? = BoostStore.shared.covering(host)?.style?.width
        let keptWidth: Bool = storedWidth == 80
        let labelled: Bool = imported && widthShown.contains("80 ch") && fontShown.contains("Selftest Sans")
        record(
            "boosts: an imported Boost's reading width and font outside the panel's choices show by name, stored as they came",
            labelled && keptWidth, "\(imported) \(widthShown) \(fontShown) \(storedWidth.map { "\($0)" } ?? "nil")")
        func control(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
            guard depth < 60, !(e is WKWebView) else { return nil }
            if ax(e, "accessibilityLabel") as? String == label { return e }
            let children: [NSObject] = ax(e, "accessibilityChildren") as? [NSObject] ?? []
            return children.lazy.compactMap { control(label, in: $0, depth: depth + 1) }.first
        }
        _ = content.flatMap { control("Dark", in: $0) }?.perform(Selector(("accessibilityPerformPress")))
        await settle { BoostStore.shared.covering(host)?.style?.dark == true }
        let darkened: Boost? = BoostStore.shared.covering(host)
        record(
            "boosts: a style change in the panel turns a switched-off Boost on",
            darkened?.style?.dark == true && darkened?.isEnabled == true, "\(String(describing: darkened?.isEnabled))")
        UserDefaults.standard.set(false, forKey: BoostInjection.enabledKey)
        var turnOn: NSObject?
        await settle {
            turnOn = content.flatMap { control("Turn On", in: $0) }
            return turnOn != nil
        }
        _ = turnOn?.perform(Selector(("accessibilityPerformPress")))
        await settle { UserDefaults.standard.object(forKey: BoostInjection.enabledKey) as? Bool == true }
        record(
            "boosts: with Boosts off in Settings the panel says so and turns them back on",
            turnOn != nil && UserDefaults.standard.object(forKey: BoostInjection.enabledKey) as? Bool == true)
        UserDefaults.standard.removeObject(forKey: BoostInjection.enabledKey)
        if var arrived = BoostStore.shared.covering(host) {
            arrived.css = "body { margin: 31px }"
            BoostStore.shared.put(arrived, unsaved: false)
            manager.boostPane = .code
            try? await Task.sleep(for: .milliseconds(500))
            arrived.css = ""
            BoostStore.shared.update(arrived)
            try? await Task.sleep(for: .milliseconds(800))
            let after: Boost? = BoostStore.shared.covering(host)
            record(
                "boosts: CSS from elsewhere deleted in Review stays deleted while the panel's Code is open",
                after?.css == "", after?.css ?? "nil")
            manager.boostPane = .style
        }
        BoostStore.shared.covering(host).map(BoostStore.shared.remove)
        manager.isBoostPanelVisible = false

        let bar = CommandBarEngine(manager: manager)
        func barRows(_ input: String) -> [String] {
            bar.items(input: input, scope: input.isEmpty ? .actions : nil, textHits: [], suggestions: []).compactMap { item in
                if case .action(let action) = item.kind, action.id.hasPrefix("boost") { return action.id }
                return nil
            }
        }
        let rowsOn: Set<String> = Set(barRows(""))
        let named: Bool = barRows("manage boosts").contains("boosts")
        record(
            "boosts: ⌘T offers Manage Boosts, and Boost This Site on a web page",
            rowsOn.isSuperset(of: ["boosts", "boost-site"]) && named, "\(rowsOn.sorted()) \(named)")

        BoostStore.shared.put(Boost(host: host), unsaved: false)
        let toggle = bar.items(input: "", scope: .actions, textHits: [], suggestions: []).lazy.compactMap { item -> CommandAction? in
            if case .action(let action) = item.kind, action.id == "boost-toggle" { return action }
            return nil
        }.first
        BoostStore.shared.covering(host).map { BoostStore.shared.edit($0, unsaved: false) { $0.zaps = ["p.late"] } }
        toggle?.run()
        let toggled: Boost? = BoostStore.shared.covering(host)
        record(
            "boosts: ⌘T's Turn Off Boost keeps a change made after the bar opened",
            toggle != nil && toggled?.isEnabled == false && toggled?.zaps == ["p.late"], "\(String(describing: toggled))")
        toggled.map(BoostStore.shared.remove)
        manager.close(live)

        let folder = FileManager.default.temporaryDirectory.appending(path: "boostfile-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let goodFile = folder.appending(path: "Site.artemisboost"), plainFile = folder.appending(path: "Site.json")
        let hugeFile = folder.appending(path: "Huge.artemisboost")
        let shipped = BoostStore.file(of: Boost(host: "file." + host, css: "body { margin: 31px }", js: "document.title = 'filed'"))
        try? shipped?.write(to: goodFile)
        try? shipped?.write(to: plainFile)
        try? Data(count: (1 << 20) + 1).write(to: hugeFile)
        let declared: Bool = (Bundle.main.infoDictionary?["UTExportedTypeDeclarations"] as? [[String: Any]])?
            .contains { $0["UTTypeIdentifier"] as? String == "app.artemisbrowser.boost" } == true
        let routed: Bool = BoostFile.claims(goodFile) && !BoostFile.claims(plainFile) && BoostFile.read(hugeFile) == nil
        let filed: Bool = BoostFile.read(goodFile).map { BoostStore.shared.importFile($0.data) } == true
        let landed: Boost? = BoostStore.shared.boosts.first { $0.host == "file." + host }
        let held: Bool = landed?.isEnabled == false && landed.map(BoostInjection.isTrusted) == false
        record(
            "boosts: a double-clicked .artemisboost is Artemis's own type, read under Import's 1 MB cap and taken in switched off and unapproved",
            declared && routed && filed && held, "\(declared) \(routed) \(filed) \(held)")
        landed.map(BoostStore.shared.remove)
        try? FileManager.default.removeItem(at: folder)

        let bundle = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "tools/addons/boosts/out")
        let built = (try? FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil))?
            .first { $0.pathExtension == "js" }.flatMap { try? Data(contentsOf: $0) }
        if let built, manifest[.boosts]?["editor.js"]?.matches(built) == true {
            let editor = BoostEditorHost(source: String(decoding: built, as: UTF8.self), language: "css", text: "a { color: red }")
            var typed: String?
            editor.changed = { typed = $0 }
            editor.webView.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            func shown() async -> String? {
                (try? await editor.webView.evaluateJavaScript("document.querySelector('.cm-content')?.textContent ?? ''")) as? String
            }
            var first: String?
            await settle(.seconds(8)) {
                first = await shown()
                return first == "a { color: red }"
            }
            _ = try? await editor.webView.evaluateJavaScript(
                "BoostEditor.set('css', 'b { }')")
            await settle(.seconds(3)) { typed != nil }
            editor.set("p { margin: 0 }")
            var second: String?
            await settle(.seconds(3)) {
                second = await shown()
                return second == "p { margin: 0 }"
            }
            let highlighted = (try? await editor.webView.evaluateJavaScript("document.querySelectorAll('.cm-line span').length")) as? Int
            record(
                "boosts: the Code editor is the shipped CodeMirror bundle: it shows the Boost's text coloured, reports a change and takes new text",
                first == "a { color: red }" && typed == "b { }" && second == "p { margin: 0 }" && (highlighted ?? 0) > 0,
                "\(first ?? "nil") | \(typed ?? "nil") | \(second ?? "nil") | \(highlighted ?? -1)")
            editor.close()
        } else {
            record("boosts: the built editor bundle in tools/addons/boosts/out matches the manifest", false)
        }

        if var last = create(host) {
            last.css = "body { margin: 31px }"
            BoostStore.shared.update(last)
            BoostInjection.trust(last)
            let before = await load(tab, host)
            manager.isBoostPanelVisible = true
            Addons.shared.uninstall(.boosts)
            seen = await probe(tab)
            await settle { !manager.isBoostPanelVisible }
            record("boosts: removing the add-on closes an open Boost panel", !manager.isBoostPanelVisible)
            record(
                "boosts: removing the add-on deletes its files, hides Boosts' settings and unstyles open pages",
                before.margin == "31px" && seen.margin == "8px" && !FileManager.default.fileExists(atPath: editor.path)
                    && !SettingID.boosts.isAvailable, "\(before) \(seen)")
            BoostStore.shared.remove(last)
        }
    }
}
#endif
