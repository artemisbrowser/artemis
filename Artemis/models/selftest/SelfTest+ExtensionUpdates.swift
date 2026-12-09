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
        let background = """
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
        // a CRX3 of the probe at `version`, its one ECDSA proof by `key`, whose hash is the id
        func crx(_ name: String, version: String, more: [String] = [], key: P256.Signing.PrivateKey = publisher) -> URL? {
            let source = folder.appendingPathComponent(name, isDirectory: true)
            try? fm.createDirectory(at: source, withIntermediateDirectories: true)
            let manifest: [String: Any] = [
                "manifest_version": 3, "name": "Artemis Update Probe", "version": version,
                "permissions": ["declarativeNetRequest", "storage"] + more,
                "background": ["service_worker": "background.js"], "options_page": "options.html",
            ]
            try? JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent("manifest.json"))
            try? background.write(to: source.appendingPathComponent("background.js"), atomically: true, encoding: .utf8)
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
        // an update2 answer offering `package`, served until the returned socket closes
        func feed(_ package: URL?, version: String) -> (socket: Int32, url: URL)? {
            guard let package, let digest = try? Data(contentsOf: package) else { return nil }
            let sha = SHA256.hash(data: digest).map { String(format: "%02x", $0) }.joined()
            let answer = """
                <?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">\
                <app appid="probe" status="ok"><updatecheck codebase="\(package.absoluteString)" hash_sha256="\(sha)" \
                status="ok" version="\(version)"/></app></gupdate>
                """
            return serveLoopback(answer, type: "text/xml").map { ($0.socket, URL(string: "http://127.0.0.1:\($0.port)/crx")!) }
        }
        let report = { (version: String) in
            ExtensionProxyBridge.shared.probeReports.last { $0["where"] as? String == "updates" && $0["version"] as? String == version }
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let first = crx("v1", version: "1.0"), let ext = try? await manager.installFromDisk(first) else {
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
            ("another publisher's package", crx("stranger", version: "3.0", key: P256.Signing.PrivateKey())),
            ("a package asking for more", crx("greedy", version: "3.0", more: ["history"])),
        ] {
            guard let served = feed(package, version: "3.0") else { record("updates: \(label) is served", false); continue }
            let outcome = await manager.update(ext, feed: served.url)
            close(served.socket)
            record("updates: \(label) is refused and leaves nothing behind",
                outcome != .updated && outcome != .deferred && manager.installed.contains { $0 === ext } && stored() == before,
                "\(outcome)")
        }

        guard let served = feed(crx("v2", version: "2.0"), version: "2.0") else { return record("updates: v2 is served", false) }
        defer { close(served.socket) }
        manager.openOptionsPage(for: ext)
        let ownPage = { tabs.allTabs.first { $0.url?.host == ext.context.baseURL.host } }
        for _ in 0..<50 where ownPage() == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let waiting = await manager.update(ext, feed: served.url)
        record("updates: an update waits while the extension's page is open",
            ownPage() != nil && waiting == .deferred && ExtensionInstaller.hasStaged(for: ext.id) && ext.version == "1.0",
            "\(waiting)")
        if let page = ownPage() { tabs.close(page) }
        let outcome = await manager.update(ext)
        let next = manager.installed.first { $0.id == ext.id }
        record("updates: once the page closes the newer package replaces it under the same id",
            outcome == .updated && next?.version == "2.0" && next !== ext && !ExtensionInstaller.hasStaged(for: ext.id), "\(outcome)")
        record("updates: the update keeps its profiles, pin and incognito allow",
            next?.profiles == [Profile.defaultID] && next?.isPinned == true && next?.allowsIncognito == true)
        for _ in 0..<100 where report("2.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let after = report("2.0")
        record("updates: the newer version finds the storage and dynamic rules the old one left",
            after?["mark"] as? String == "kept" && after?["rules"] as? String == "7", "\(after ?? [:])")

        let live = next ?? ext
        guard let late = feed(crx("v3", version: "3.0"), version: "3.0") else {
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
    }
}
#endif
