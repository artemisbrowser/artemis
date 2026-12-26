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
    /// an installed CRX updates in place from an update2 feed on loopback: its publisher's newer
    /// package replaces it and keeps its storage, dynamic rules, profiles, pin and incognito allow;
    /// one in use waits, and another publisher's or one asking for more is refused
    static func testExtensionUpdates() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let tabs = manager.tabManager else { return record("updates: a browser window", false) }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("selftest-updates-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let publisher = P256.Signing.PrivateKey()
        let report = { (version: String) in
            ExtensionProxyBridge.shared.probeReports.last { $0["where"] as? String == "updates" && $0["version"] as? String == version }
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let first = probeCRX("v1", version: "1.0", versionName: "Version 9", key: publisher, in: folder), let ext = try? await manager.installFromDisk(first) else {
            return record("updates: the first version installs", false)
        }
        manager.setEnabled(ext, true, in: Profile.defaultID)
        manager.setAllowsIncognito(ext, true)
        manager.togglePin(ext)
        for _ in 0..<100 where report("1.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
        record("updates: the first version stores its mark and rule", report("1.0") != nil, "\(report("1.0") ?? [:])")

        let stored = { Set((try? fm.contentsOfDirectory(atPath: ExtensionInstaller.storageRoot.path)) ?? []) }
        let before = stored()
        for (label, package) in [
            ("another publisher's package", probeCRX("stranger", version: "3.0", key: P256.Signing.PrivateKey(), in: folder)),
            ("a package asking for more", probeCRX("greedy", version: "3.0", more: ["history"], key: publisher, in: folder)),
        ] {
            guard let served = updateFeed(package, version: "3.0") else { record("updates: \(label) is served", false); continue }
            let outcome = await manager.update(ext, feed: served.url)
            close(served.socket)
            record("updates: \(label) is refused and leaves nothing behind",
                outcome != .updated && outcome != .deferred && manager.installed.contains { $0 === ext } && stored() == before,
                "\(outcome)")
        }

        guard let served = updateFeed(probeCRX("v2", version: "2.0", key: publisher, in: folder), version: "2.0") else { return record("updates: v2 is served", false) }
        defer { close(served.socket) }
        manager.openOptionsPage(for: ext)
        let ownPage = { tabs.allTabs.first { $0.url?.host == ext.context.baseURL.host } }
        for _ in 0..<50 where ownPage() == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let waiting = await manager.update(ext, feed: served.url)
        record("updates: an update waits while the extension's page is open",
            ownPage() != nil && waiting == .deferred && ExtensionInstaller.hasStaged(for: ext.id) && ext.webExtension.version == "1.0",
            "\(waiting)")
        if let page = ownPage() { tabs.close(page) }
        let outcome = await manager.update(ext)
        let next = manager.installed.first { $0.id == ext.id }
        record("updates: once the page closes the newer package replaces it under the same id, whatever version name it shows",
            outcome == .updated && next?.version == "2.0" && next !== ext && !ExtensionInstaller.hasStaged(for: ext.id), "\(outcome)")
        record("updates: the update keeps its profiles, pin and incognito allow",
            next?.profiles == [Profile.defaultID] && next?.isPinned == true && next?.allowsIncognito == true)
        for _ in 0..<100 where report("2.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let after = report("2.0")
        record("updates: the newer version finds the storage and dynamic rules the old one left",
            after?["mark"] as? String == "kept" && after?["rules"] as? String == "7", "\(after ?? [:])")

        guard let current = next, let package = probeCRX("v2.5", version: "2.5", key: publisher, in: folder),
            let id = try? await ExtensionInstaller.install(from: package, fromStore: true),
            (try? ExtensionInstaller.stage(id, for: current.id)) != nil
        else { return record("updates: v2.5 is staged", false) }
        let reports = { (version: String) in
            ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "updates" && $0["version"] as? String == version }
        }
        let other = tabs.createProfile(name: "SelfTest Updates", icon: "person")
        defer { tabs.deleteProfile(other) }
        _ = WebExtensionRuntime.controller(for: other.id)
        let started = reports("2.0").count
        manager.setEnabled(current, true, in: other.id)
        await settle(.seconds(20)) { reports("2.0").count > started }
        // started again in both within 1.5 s and 4 s of being turned on, so the writes below fall in each load's
        // held first 5 s
        var (together, on) = (false, ContinuousClock.now)
        for _ in 0..<3 where !together {
            for profile in [Profile.defaultID, other.id] { manager.setEnabled(current, false, in: profile) }
            await settle(.seconds(15)) { !current.contexts.values.contains { $0.isLoaded } }
            let woke = reports("2.0").count
            on = .now
            for profile in [Profile.defaultID, other.id] { manager.setEnabled(current, true, in: profile) }
            await settle(.seconds(20)) { reports("2.0").count > woke }
            let first = ContinuousClock.now
            await settle(.seconds(20)) { reports("2.0").count >= woke + 2 }
            together = ContinuousClock.now - first < .milliseconds(1500) && ContinuousClock.now - on < .seconds(4)
        }
        // update() visits contexts in this order: the first is idle when it starts and writes while the last lands
        let order = Array(current.contexts.values)
        guard together, order.count == 2 else {
            return record("updates: the probe starts in two profiles within 1.5 s and 4 s", false, "\(order.count)")
        }
        let background = { (context: WKWebExtensionContext, js: String) async in
            _ = try? await (context.value(forKey: "_backgroundWebView") as? WKWebView)?.callAsyncJavaScript("""
                const dnr = chrome.declarativeNetRequest, rule = (id) => ({ id, priority: 1, action: { type: "block" },
                  condition: { urlFilter: "||u" + id + ".selftest.invalid^" } });
                const write = (from, to, gap) => (async () => { for (let id = from; id < to; id++) {
                  await dnr.updateDynamicRules({ addRules: [rule(id)] });
                  chrome.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "told", id: String(id) });
                  await new Promise((done) => setTimeout(done, gap)); } })();
                \(js)
                """, contentWorld: .page)
        }
        // busy for 1.5 s once 30 is held, so the update's push can't land it before order[0] starts writing
        await background(order[1], """
            await write(30, 31, 0);
            setTimeout(() => { const end = Date.now() + 1500; while (Date.now() < end) {} }, 0);
            write(31, 34, 400);
            """)
        await settle(.seconds(2)) { ExtensionAPIBridge.shared.writesRules(order[1]) }
        let since = Int((ContinuousClock.now - on) / .milliseconds(1))
        guard since < 4500 else {
            return record("updates: the update starts inside both loads' first 5 s", false, "\(since) ms after they came on")
        }
        let (asked, restarts) = (ContinuousClock.now, reports("2.0").count)
        let updating = Task { await manager.update(current) }
        try? await Task.sleep(for: .milliseconds(300))
        await background(order[0], "write(40, 48, 250);")
        let updated = await updating.value
        let took = Int((ContinuousClock.now - asked) / .milliseconds(1))
        await settle(.seconds(20)) { reports("2.5").count >= 2 }
        let refused = ExtensionProxyBridge.shared.consoleLog.filter { $0.hasPrefix("[dnr] \(current.id)") && $0.contains("failed") }
        let stores = reports("2.5").map { Set(($0["rules"] as? String ?? "").split(separator: ",").map(String.init)) }
        // the update may unload the background before it issues the last writes: only those it was told stored count
        let told = Set(ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "told" }.compactMap { $0["id"] as? String })
        record("updates: an update waits for every profile's rule writes at once, keeping those one starts while another's land",
            updated == .updated && told.contains("30") && told.contains("40") && told.isSubset(of: stores.reduce([], { $0.union($1) })),
            "\(updated) after \(took) ms, told \(told.sorted()), stored \(stores.map { $0.sorted() }); "
                + "\(reports("2.0").count - restarts) started again, \(reports("2.5").count) new reports, refused \(refused)")

        guard let waited = manager.installed.first(where: { $0.id == ext.id }),
            let newer = probeCRX("v2.6", version: "2.6", key: publisher, in: folder),
            let staged = try? await ExtensionInstaller.install(from: newer, fromStore: true),
            (try? ExtensionInstaller.stage(staged, for: waited.id)) != nil
        else { return record("updates: v2.6 is staged", false) }
        let third = tabs.createProfile(name: "SelfTest Updates Late", icon: "person")
        defer { tabs.deleteProfile(third) }
        _ = WebExtensionRuntime.controller(for: third.id)
        let busy = { (ms: Int) in "setTimeout(() => { const end = Date.now() + \(ms); while (Date.now() < end) {} }, 0);" }
        manager.setEnabled(waited, false, in: Profile.defaultID)
        await settle(.seconds(15)) { waited.contexts[Profile.defaultID]?.isLoaded != true }
        let woke = reports("2.5").count
        manager.setEnabled(waited, true, in: Profile.defaultID)
        await settle(.seconds(20)) { reports("2.5").count > woke }
        guard let early = waited.contexts[Profile.defaultID] else { return record("updates: v2.5 starts again", false) }
        // busy 12 s once 50 is held, so the update still waits when the late profile holds 60
        await background(early, "await write(50, 51, 0); " + busy(12000))
        await settle(.seconds(2)) { ExtensionAPIBridge.shared.writesRules(early) }
        let deferring = Task { await manager.update(waited) }
        // the update starts waiting on the profiles it has before the third loads
        try? await Task.sleep(for: .milliseconds(300))
        let joined = reports("2.5").count
        manager.setEnabled(waited, true, in: third.id)
        await settle(.seconds(20)) { reports("2.5").count > joined }
        let joiner = waited.contexts[third.id]
        if let joiner {
            await background(joiner, "await write(60, 61, 0); " + busy(20000))
            await settle(.seconds(2)) { ExtensionAPIBridge.shared.writesRules(joiner) }
        }
        let holding = joiner.map(ExtensionAPIBridge.shared.writesRules) == true && manager.installed.contains { $0 === waited }
        let held = await deferring.value
        var retried = held
        if held == .deferred, let joiner {
            await settle(.seconds(40)) { !ExtensionAPIBridge.shared.writesRules(joiner) }
            retried = await manager.update(waited)
        }
        await settle(.seconds(20)) { reports("2.6").count >= 3 }
        let lateTold = Set(ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "told" }
            .compactMap { $0["id"] as? String }).intersection(["50", "60"])
        let lateStores = reports("2.6").map { Set(($0["rules"] as? String ?? "").split(separator: ",").map(String.init)) }
        record("updates: an update defers while a profile that loaded during its wait holds a write, then keeps that write",
            holding && held == .deferred && retried == .updated && lateTold == ["50", "60"]
                && lateTold.isSubset(of: lateStores.reduce([], { $0.union($1) })),
            "held while waiting \(holding); \(held) then \(retried), told \(lateTold.sorted()), stored \(lateStores.map { $0.sorted() })")

        let live = manager.installed.first { $0.id == ext.id } ?? ext
        guard let late = updateFeed(probeCRX("v3", version: "3.0", key: publisher, in: folder), version: "3.0") else {
            manager.remove(live)
            return record("updates: v3 is served", false)
        }
        defer { close(late.socket) }
        // the task starts once this one waits, so the extension is gone before its update is fetched
        let update = Task { await manager.update(live, feed: late.url) }
        manager.remove(live)
        let removed = await update.value
        let left = stored().subtracting(before).union(stored().intersection([live.id]))
        record("updates: an extension removed while its update is fetched stays removed and leaves nothing behind",
            removed != .updated && !live.contexts.values.contains { $0.isLoaded }
                && !manager.installed.contains { $0.id == live.id } && left.isEmpty,
            "\(removed), loaded \(live.contexts.values.contains { $0.isLoaded }), left \(left)")

        // a store answering with no package names no version for Artemis; a package failing its proof still says that
        guard let empty = serveLoopback("", type: "application/x-chrome-extension", status: "204 No Content"),
            let signed = probeCRX("tampered", version: "1.0", key: publisher, in: folder), var bytes = try? Data(contentsOf: signed)
        else { return record("updates: an empty store answer and a tampered package are served", false) }
        defer { close(empty.socket) }
        bytes[bytes.count - 1] ^= 1
        let tampered = folder.appendingPathComponent("tampered.crx")
        try? bytes.write(to: tampered)
        let refusal = { (file: URL?) async -> String in
            guard let file else { return "no download" }
            do { _ = try await ExtensionInstaller.install(from: file, fromStore: true); return "installed" } catch { return error.localizedDescription }
        }
        let nothing = try? await ExtensionStores.download(
            .init(version: "1.0", url: URL(string: "http://127.0.0.1:\(empty.port)/package.crx")!, sha256: nil))
        let (absent, broken) = (await refusal(nothing), await refusal(tampered))
        if let nothing { try? fm.removeItem(at: nothing) }
        record("updates: a store with no package for Artemis says so, and a package failing its signature still says that",
            absent == "The store has no version of this extension for Artemis." && broken.contains("signature doesn't match"),
            "\(absent) / \(broken)")
    }

    /// a saved extension that won't load stays listed as not loaded, with why and on record, while nothing of it
    /// runs and the site setting it made is forgotten; Reinstall asks first and takes back its id and data
    static func testExtensionNotLoaded() async {
        let manager = ExtensionManager.shared
        for _ in 0..<100 where !manager.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("selftest-notloaded-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let publisher = P256.Signing.PrivateKey()
        let report = { (version: String) in
            ExtensionProxyBridge.shared.probeReports.last { $0["where"] as? String == "updates" && $0["version"] as? String == version }
        }
        let saved = { (id: String) in
            UserDefaults.standard.data(forKey: "extensionRecordsV1")
                .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) }?.first { $0.id == id }
        }
        guard let first = probeCRX("v4", version: "4.0", more: ["contentSettings"], key: publisher, in: folder),
            let ext = try? await manager.installFromDisk(first)
        else { return record("not loaded: the probe installs", false) }
        let id = ext.id
        manager.setEnabled(ext, true, in: Profile.defaultID)
        for _ in 0..<100 where report("4.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let site = "https://notloaded.selftest.example"
        let sites = BrowserCore.shared.defaultProfile.sitePermissions
        _ = await ExtensionAPIBridge.shared.handle(
            ["artemisCompat": "contentSettings.set", "type": "automaticDownloads", "primaryPattern": site + "/*", "setting": "allow"],
            for: ext.context)
        let unreachable: [String: Any] = ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": 9]]]
        _ = await ExtensionProxyBridge.shared.handle(
            ["artemisCompat": "setting.set", "name": "proxy", "value": unreachable], from: id, in: Profile.defaultID)
        record("not loaded: the probe runs, with a site setting and a proxy of its own",
            report("4.0") != nil && sites.decision(for: site, .downloads, ephemeral: false) == .allow
                && ExtensionProxyBridge.shared.chromeProxyValue(in: Profile.defaultID) != nil)

        // a manifest WebKit refuses
        let package = ExtensionInstaller.storageRoot.appendingPathComponent(id, isDirectory: true)
        if let manifest = ExtensionInstaller.manifestRoot(under: package)?.appendingPathComponent("manifest.json") {
            try? Data("{".utf8).write(to: manifest)
        }
        await manager.relaunchForTesting(id) { $0.source = .chrome }
        let refused = manager.notLoaded.first { $0.id == id }
        record("not loaded: a saved extension WebKit refuses stays listed as not loaded, with why, and on record",
            refused?.name == "Artemis Update Probe" && refused?.cause.hasPrefix("Artemis couldn't read it") == true
                && saved(id) != nil && !manager.installed.contains { $0.id == id },
            refused?.cause ?? "not listed")
        let held = WebExtensionRuntime.controllers.values.contains { $0.extensionContexts.contains { $0.uniqueIdentifier == id } }
        record("not loaded: nothing of it runs, its proxy is gone and the site setting it made is forgotten",
            refused != nil && !held && ExtensionProxyBridge.shared.chromeProxyValue(in: Profile.defaultID) == nil
                && sites.decision(for: site, .downloads, ephemeral: false) == nil)

        // a package holding a link
        try? fm.createSymbolicLink(at: package.appendingPathComponent("elsewhere"), withDestinationURL: folder)
        await manager.relaunchForTesting(id)
        guard let linked = manager.notLoaded.first(where: { $0.id == id }) else {
            ExtensionInstaller.removeStorage(forID: id)
            return record("not loaded: a saved package holding a link stays listed as not loaded", false)
        }
        record("not loaded: a saved package holding a link stays listed as not loaded, with why",
            linked.cause.hasPrefix("Its files link") && linked.storeID == id, linked.cause)

        let stored = { Set((try? fm.contentsOfDirectory(atPath: ExtensionInstaller.storageRoot.path)) ?? []) }
        let before = stored()
        guard let served = updateFeed(probeCRX("v5", version: "5.0", key: publisher, in: folder), version: "5.0"),
            let stranger = updateFeed(probeCRX("stranger5", version: "5.0", key: P256.Signing.PrivateKey(), in: folder), version: "5.0")
        else { return record("not loaded: the store copies are served", false) }
        defer { close(served.socket); close(stranger.socket) }
        var asked: [String] = []
        let declined = try? await manager.reinstall(linked, feed: served.url) { asked = $0.consentLines; return false }
        var refusal: (any Error)?
        do { _ = try await manager.reinstall(linked, feed: stranger.url) { _ in true } } catch { refusal = error }
        record("not loaded: Reinstall asks first, and a no or another publisher's copy leaves it as it was",
            declined == false && !asked.isEmpty && refusal is ExtensionError && stored() == before
                && manager.notLoaded.contains { $0.id == id }, "\(String(describing: declined)) \(String(describing: refusal))")

        // Remove and a second Reinstall, tried while this one is under way
        var midway: (removed: Bool, second: Task<(any Error)?, Never>?) = (false, nil)
        let agreed = try? await manager.reinstall(linked, feed: served.url) { _ in
            manager.remove(linked)
            midway.removed = !manager.notLoaded.contains { $0.id == id }
            midway.second = Task {
                do { _ = try await manager.reinstall(linked, feed: served.url) { _ in true } } catch { return error }
                return nil
            }
            return true
        }
        let again = await midway.second?.value
        record("not loaded: while a Reinstall is under way, Remove and a second Reinstall leave it alone",
            agreed == true && !midway.removed && again != nil && manager.installed.filter { $0.id == id }.count == 1,
            "agreed \(String(describing: agreed)), removed \(midway.removed), second \(String(describing: again))")
        let back = manager.installed.first { $0.id == id }
        for _ in 0..<100 where report("5.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
        record("not loaded: once agreed, Reinstall brings it back under its id, finding the storage and rules it left",
            agreed == true && back?.version == "5.0" && back?.profiles == [Profile.defaultID] && !manager.notLoaded.contains { $0.id == id }
                && report("5.0")?["mark"] as? String == "kept" && report("5.0")?["rules"] as? String == "7",
            "\(report("5.0") ?? [:])")

        // no package at all
        ExtensionInstaller.removeStorage(forID: id)
        await manager.relaunchForTesting(id)
        let missing = manager.notLoaded.first { $0.id == id }
        record("not loaded: a saved extension whose files are gone stays listed, and on record",
            missing?.cause == "Its files are missing." && saved(id) != nil, missing?.cause ?? "not listed")
        var second: (any Error)?
        do { _ = try await manager.installFromDisk(first) } catch { second = error }
        let records = (UserDefaults.standard.data(forKey: "extensionRecordsV1")
            .flatMap { try? JSONDecoder().decode([ExtensionRecord].self, from: $0) } ?? []).filter { $0.id == id }
        record("not loaded: a fresh install of it is refused while it is listed, leaving its id alone",
            second is ExtensionError && records.count == 1 && !fm.fileExists(atPath: package.path)
                && !manager.installed.contains { $0.id == id },
            "\(String(describing: second)), records \(records.count)")
        if let missing { manager.remove(missing) }
        record("not loaded: Remove takes its record and its package",
            !manager.notLoaded.contains { $0.id == id } && saved(id) == nil && !fm.fileExists(atPath: package.path))

        // a Firefox add-on saved before its gecko id was kept
        guard let fox = probeCRX("gecko", version: "1.0", title: "Artemis Gecko Probe", gecko: "probe@selftest.example",
                key: P256.Signing.PrivateKey(), in: folder),
            let foxExt = try? await manager.installFromDisk(fox)
        else { return record("not loaded: the gecko probe installs", false) }
        await manager.relaunchForTesting(foxExt.id) {
            $0.source = .firefox
            $0.geckoID = nil
        }
        let kept = saved(foxExt.id)?.geckoID
        if let back = manager.installed.first(where: { $0.id == foxExt.id }) { manager.remove(back) }
        record("not loaded: a Firefox add-on saved without its gecko id has it saved once it loads at launch",
            kept == "probe@selftest.example", kept ?? "nil")

        // relaunched straight after its first load reports, the probe's held rule write lands before it unloads
        guard let quit = probeCRX("quit", version: "6.0", key: P256.Signing.PrivateKey(), in: folder),
            let quitExt = try? await manager.installFromDisk(quit)
        else { return record("not loaded: the quit probe installs", false) }
        manager.setEnabled(quitExt, true, in: Profile.defaultID)
        let reports = {
            ExtensionProxyBridge.shared.probeReports.filter { $0["where"] as? String == "updates" && $0["version"] as? String == "6.0" }
                .map { $0["rules"] as? String ?? "-" }
        }
        for _ in 0..<100 where reports().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        let unfinished = quitExt.contexts[Profile.defaultID].map(ExtensionAPIBridge.shared.writesRules) ?? false
        await manager.relaunchForTesting(quitExt.id)
        for _ in 0..<100 where reports().count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
        if let back = manager.installed.first(where: { $0.id == quitExt.id }) { manager.remove(back) }
        guard unfinished else { return record("not loaded: the quit probe's rule write is unfinished when the relaunch starts", false, "\(reports())") }
        record("not loaded: a relaunch, standing for a quit, in a load's first 5 s keeps the rule the extension was told was stored",
            reports() == ["", "7"], "\(reports())")
    }

    /// `notloadedshots`: Settings › Extensions with a loaded extension, a not-loaded store one (long name) and a
    /// not-loaded disk one, Light then Dark, into `ARTEMIS_BENCH_DIR/notloadedshots`
    static func stageNotLoadedShots(manager: TabManager) async {
        let extensions = ExtensionManager.shared, fm = FileManager.default
        for _ in 0..<100 where !extensions.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "notloadedshots")
        let folder = fm.temporaryDirectory.appendingPathComponent("selftest-notloadedshots-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = "Artemis Store Probe With a Name Long Enough to Run Out of Room in Its Row"
        var ids: [String] = []
        defer {
            for id in ids {
                if let ext = extensions.installed.first(where: { $0.id == id }) { extensions.remove(ext) }
                if let lost = extensions.notLoaded.first(where: { $0.id == id }) { extensions.remove(lost) }
            }
            try? fm.removeItem(at: folder)
            NSApp.appearance = nil
        }
        for title in ["Artemis Loaded Probe", store, "Artemis Disk Probe"] {
            guard let crx = probeCRX(title, version: "1.0", title: title, key: P256.Signing.PrivateKey(), in: folder),
                let ext = try? await extensions.installFromDisk(crx)
            else { return record("not loaded shots: \(title) installs", false) }
            ids.append(ext.id)
            extensions.setEnabled(ext, true, in: Profile.defaultID)
        }
        let package = ExtensionInstaller.storageRoot.appendingPathComponent(ids[1], isDirectory: true)
        if let manifest = ExtensionInstaller.manifestRoot(under: package)?.appendingPathComponent("manifest.json") {
            try? Data("{".utf8).write(to: manifest)
        }
        await extensions.relaunchForTesting(ids[1]) { $0.source = .chrome }
        ExtensionInstaller.removeStorage(forID: ids[2])
        await extensions.relaunchForTesting(ids[2])
        record("not loaded shots: one loaded, one not-loaded store extension with Reinstall, one not-loaded disk extension",
            extensions.installed.contains { $0.id == ids[0] } && extensions.notLoaded.first { $0.id == ids[1] }?.storeID != nil
                && extensions.notLoaded.first { $0.id == ids[2] }.map { $0.storeID == nil } == true)

        await yieldScreen(emit)
        SettingsView.open(.extensions)
        await settle(.seconds(10)) { labelled("Remove Artemis Disk Probe") != nil }
        guard let pane = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true })
        else { return record("not loaded shots: Settings opens", false) }
        defer { pane.close() }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: look)
            NSApp.activate(ignoringOtherApps: true)
            pane.makeKeyAndOrderFront(nil)
            await settle(.seconds(20)) { NSApp.isActive }
            try? await Task.sleep(for: .seconds(2))
            let image = imageOwnWindows(in: pane.frame)
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let written = (try? png?.write(to: out.appending(path: "installed-\(name).png"))) != nil
            record("not loaded shots: Installed imaged in \(name)",
                written && NSApp.isActive && labelled("Remove Artemis Disk Probe") != nil, "\(image?.width ?? 0) × \(image?.height ?? 0) px")
        }
    }

    private static let probeBackground = """
        const api = globalThis.browser ?? globalThis.chrome;
        (async () => {
          const { mark } = await api.storage.local.get("mark");
          const rules = (await api.declarativeNetRequest.getDynamicRules()).map((rule) => rule.id).join(",");
          if (!mark) {
            await api.storage.local.set({ mark: "kept" });
            await api.declarativeNetRequest.updateDynamicRules({ addRules: [{ id: 7, priority: 1, action: { type: "block" },
              condition: { urlFilter: "||update-probe.invalid^", resourceTypes: ["main_frame"] } }] });
          }
          api.runtime.sendNativeMessage("app.artemis.compat", { artemisCompat: "probe.report", where: "updates",
            version: api.runtime.getManifest().version, mark: mark ?? "none", rules });
        })();
        """

    /// a CRX3 of the update probe at `version`, its one ECDSA proof by `key`, whose hash is the id
    private static func probeCRX(
        _ name: String, version: String, versionName: String? = nil, more: [String] = [], title: String = "Artemis Update Probe", gecko: String? = nil,
        key: P256.Signing.PrivateKey, in folder: URL
    ) -> URL? {
        let fm = FileManager.default
        let source = folder.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest: [String: Any] = [
            "manifest_version": 3, "name": title, "version": version,
            "permissions": ["declarativeNetRequest", "storage"] + more,
            "background": ["service_worker": "background.js"], "options_page": "options.html",
        ]
        if let versionName { manifest["version_name"] = versionName }
        if let gecko { manifest["browser_specific_settings"] = ["gecko": ["id": gecko]] }
        try? JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent("manifest.json"))
        try? probeBackground.write(to: source.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
        try? "<!doctype html><title>Options</title>".write(
            to: source.appendingPathComponent("options.html"), atomically: true, encoding: .utf8)
        let zip = folder.appendingPathComponent("\(name).zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", source.path, zip.path]
        try? ditto.run()
        ditto.waitUntilExit()
        guard let archive = try? Data(contentsOf: zip) else { return nil }
        func varint(_ value: Int) -> Data {
            var value = value, out = Data()
            while value >= 0x80 { out.append(UInt8(value & 0x7F | 0x80)); value >>= 7 }
            return out + [UInt8(value)]
        }
        func field(_ tag: [UInt8], _ value: Data) -> Data { Data(tag) + varint(value.count) + value }
        let publicKey = key.publicKey.derRepresentation
        let signed = field([0x0A], Data(SHA256.hash(data: publicKey).prefix(16)))
        let message = Data("CRX3 SignedData\0".utf8) + withUnsafeBytes(of: UInt32(signed.count).littleEndian) { Data($0) }
            + signed + archive
        guard let signature = try? key.signature(for: message).derRepresentation else { return nil }
        let header = field([0x1A], field([0x0A], publicKey) + field([0x12], signature)) + field([0x82, 0xF1, 0x04], signed)
        let file = folder.appendingPathComponent("\(name).crx")
        let bytes = Data("Cr24".utf8) + [3, 0, 0, 0]
            + withUnsafeBytes(of: UInt32(header.count).littleEndian) { Data($0) } + header + archive
        return (try? bytes.write(to: file)).map { file }
    }

    /// an update2 answer offering `package`, served until the returned socket closes
    private static func updateFeed(_ package: URL?, version: String) -> (socket: Int32, url: URL)? {
        guard let package, let digest = try? Data(contentsOf: package) else { return nil }
        let sha = SHA256.hash(data: digest).map { String(format: "%02x", $0) }.joined()
        let answer = """
            <?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">\
            <app appid="probe" status="ok"><updatecheck codebase="\(package.absoluteString)" hash_sha256="\(sha)" \
            status="ok" version="\(version)"/></app></gupdate>
            """
        return serveLoopback(answer, type: "text/xml").map { ($0.socket, URL(string: "http://127.0.0.1:\($0.port)/crx")!) }
    }
}
#endif
