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
    static func testPlugins() async {
        let addons = Addons.shared
        let plugins = AddonPlugins.shared
        let defaults = UserDefaults.standard
        let (manifest, base, added) = (Addons.manifest, Addons.base, defaults.object(forKey: Addons.addedKey))
        let (catalogueURL, catalogueKey, seen) = (Addons.catalogueURL, Addons.catalogueKey, defaults.object(forKey: Addons.seenKey))
        let (pending, fresh) = (Addons.pending, Addons.freshUntil)
        let stored = AppStorageLocation.directory.appending(path: "Addons/catalogue.json")
        let keys = ["ArtemisAddonKey", "SUPublicEDKey"].compactMap { Bundle.main.object(forInfoDictionaryKey: $0) as? String }
        record("add-on catalogue: signed with a key of its own, not the update key", keys.count == 2 && keys[0] != keys[1], "\(keys)")

        let probe = "plugins-\(UUID().uuidString)", engines = "\(Keychain.owner) Intelligence"
        let (capture, intelligence) = (IntelligenceHosting(.capture), IntelligenceHosting(.intelligence))
        Keychain.put(Keychain.passwords, probe, Data("p".utf8))
        Keychain.put(engines, probe, Data("i".utf8))
        capture.putSecret(Keychain.cards, probe, Data("c".utf8))
        let reach = [
            capture.secret(Keychain.passwords, probe), capture.secret(engines, probe),
            intelligence.secret(Keychain.passwords, probe), intelligence.secret(engines, probe), Keychain.secret(Keychain.cards, probe),
        ].map { $0.map { String(decoding: $0, as: UTF8.self) } ?? "-" }
        for service in [Keychain.passwords, engines, Keychain.cards] { Keychain.delete(service, probe) }
        record(
            "plugins: an add-on reaches no keychain item but the Intelligence add-on's own engine keys",
            reach == ["-", "-", "-", "i", "-"], "\(reach)")
        let work = FileManager.default.temporaryDirectory.appending(path: "plugins-\(UUID().uuidString)")
        defer {
            addons.uninstall(.devTools)
            addons.uninstall(.boosts)
            (Addons.manifest, Addons.base, Addons.pending, Addons.freshUntil) = (manifest, base, pending, fresh)
            (Addons.catalogueURL, Addons.catalogueKey) = (catalogueURL, catalogueKey)
            defaults.set(added, forKey: Addons.addedKey)
            defaults.set(seen, forKey: Addons.seenKey)
            try? FileManager.default.removeItem(at: stored)
            try? FileManager.default.removeItem(at: stored.appendingPathExtension(Addons.signatureExtension))
            for id in Addons.ID.allCases { defaults.removeObject(forKey: Addons.withdrawnKey(id)) }
            for id in [Addons.ID.devTools, .boosts] {
                defaults.removeObject(forKey: Addons.runningKey(id))
                for name in ["running-\(id.rawValue).json", "running-\(id.rawValue).json.\(Addons.signatureExtension)"] {
                    try? FileManager.default.removeItem(at: stored.deletingLastPathComponent().appending(path: name))
                }
            }
            try? FileManager.default.removeItem(at: work)
        }
        addons.uninstall(.devTools)
        func run(_ tool: String, _ arguments: [String]) -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        // the app carries its plug-in and pins it, as local builds do
        let shipped = Bundle.main.urls(forResourcesWithExtension: "zip", subdirectory: "Addons")?
            .first { $0.lastPathComponent.hasPrefix("ArtemisDevTools-") }
        let built = work.appending(path: "ArtemisDevTools.bundle")
        let zip = work.appending(path: "ArtemisDevTools.zip")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        guard let team = AddonPlugins.team, let shipped, let entry = Addons.manifest[.devTools]?["ArtemisDevTools.zip"],
            run("/usr/bin/ditto", ["-x", "-k", shipped.path, work.path]), let cdhash = AddonPlugins.cdhash(built)
        else {
            return record(
                "plugins: a team-signed lab app carrying its plug-in", false,
                "team \(AddonPlugins.team ?? "none"), shipped \(shipped?.lastPathComponent ?? "none")")
        }
        let sha = entry.sha256
        record(
            "plugins: the app's own catalogue pins the plug-in it carries",
            (try? Data(contentsOf: shipped)).map(entry.matches) == true && entry.cdhash == cdhash
                && entry.kit == artemisKitAPI && Addons.serial > 0, "serial \(Addons.serial)")
        // a zip the app doesn't carry, so it must download: same code, newer file date
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: built.appending(path: "Contents/Info.plist").path)
        guard run("/usr/bin/ditto", ["-c", "-k", "--keepParent", built.path, zip.path]), let rezipped = try? Data(contentsOf: zip),
            rezipped != (try? Data(contentsOf: shipped))
        else { return record("plugins: a second zip of the plug-in", false) }
        let rezippedSHA = SHA256.hash(data: rezipped).map { String(format: "%02x", $0) }.joined()
        let key = Curve25519.Signing.PrivateKey()
        let lapse = Int(Date().timeIntervalSince1970) + 86400
        func catalogue(_ serial: Int, _ entry: AddonDownload.Entry, channel: String = "", expires: Int? = lapse) -> Data {
            Data(#"{"serial":\#(serial),\#(channel)\#(expires.map { "\"expires\":\($0)," } ?? "")"addons":{"devtools":{"ArtemisDevTools.zip":\#(String(decoding: try! JSONEncoder().encode(entry), as: UTF8.self))}}}"#.utf8)
        }
        let newer = AddonDownload.Entry(sha256: rezippedSHA, size: rezipped.count, cdhash: cdhash, kit: artemisKitAPI)
        let newerCatalogue = catalogue(Addons.serial + 2, newer)
        var files = [
            "/devtools/ArtemisDevTools-\(rezippedSHA.prefix(8)).zip": rezipped,
            "/newer.json": newerCatalogue,
            "/newer.json.addonsig": Data(try! key.signature(for: newerCatalogue).base64EncodedString().utf8),
            "/forged.json": catalogue(Addons.serial + 5, newer),
            "/forged.json.addonsig": Data(try! Curve25519.Signing.PrivateKey().signature(for: newerCatalogue).base64EncodedString().utf8),
        ]
        let older = catalogue(Addons.serial + 1, newer)
        files["/older.json"] = older
        files["/older.json.addonsig"] = Data(try! key.signature(for: older).base64EncodedString().utf8)
        let equal = catalogue(Addons.serial + 2, entry)
        files["/equal.json"] = equal
        files["/equal.json.addonsig"] = Data(try! key.signature(for: equal).base64EncodedString().utf8)
        let tooNew = Data(
            String(decoding: catalogue(Addons.serial + 3, .init(sha256: rezippedSHA, size: rezipped.count, cdhash: cdhash, kit: artemisKitAPI + 1)), as: UTF8.self)
                .replacingOccurrences(of: #""addons":{"#, with: #""addons":{"webapps":{},"#).utf8)
        files["/toonew.json"] = tooNew
        files["/toonew.json.addonsig"] = Data(try! key.signature(for: tooNew).base64EncodedString().utf8)
        let elsewhere = catalogue(Addons.serial + 6, newer, channel: #""channel":"elsewhere","#)
        files["/elsewhere.json"] = elsewhere
        files["/elsewhere.json.addonsig"] = Data(try! key.signature(for: elsewhere).base64EncodedString().utf8)
        let rebuilt = catalogue(Addons.serial + 4, .init(sha256: rezippedSHA, size: rezipped.count, cdhash: String(repeating: "0", count: 40), kit: artemisKitAPI))
        files["/rebuilt.json"] = rebuilt
        files["/rebuilt.json.addonsig"] = Data(try! key.signature(for: rebuilt).base64EncodedString().utf8)
        let extras = [
            "data": #"{"serial":\#(Addons.serial + 7),"expires":\#(lapse),"addons":{"boosts":{"editor.js":{"sha256":"\#(rezippedSHA)","size":3}}}}"#,
            "expired": String(decoding: catalogue(Addons.serial + 8, newer, expires: 1), as: UTF8.self),
            "undated": String(decoding: catalogue(Addons.serial + 8, newer, expires: nil), as: UTF8.self),
            "lapsed": #"{"serial":\#(Addons.serial + 8),"expires":1,"addons":{"boosts":{}}}"#,
            "withdrawn": #"{"serial":\#(Addons.serial + 9),"expires":\#(lapse),"addons":{"devtools":{}}}"#,
            "later": String(decoding: catalogue(Addons.serial + 100, newer), as: UTF8.self),
            "latest": String(decoding: catalogue(Addons.serial + 110, newer), as: UTF8.self),
            "newkit": String(
                decoding: catalogue(Addons.serial + 200, .init(sha256: rezippedSHA, size: rezipped.count, cdhash: cdhash, kit: artemisKitAPI + 1)), as: UTF8.self
            ).replacingOccurrences(of: #""addons":{"devtools":"#, with: #""addons":{"devtools":{},"boosts":"#),
            "fresh": String(decoding: catalogue(Addons.serial + 10, newer), as: UTF8.self),
        ]
        for (name, text) in extras {
            files["/\(name).json"] = Data(text.utf8)
            files["/\(name).json.addonsig"] = Data(try! key.signature(for: Data(text.utf8)).base64EncodedString().utf8)
        }
        // the same signed bundle with a link beside it that points out of the folder
        let hostile = work.appending(path: "hostile")
        let outside = work.appending(path: "outside")
        try? FileManager.default.createDirectory(at: hostile, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: built, to: hostile.appending(path: "ArtemisDevTools.bundle"))
        try? FileManager.default.createSymbolicLink(at: hostile.appending(path: "escape"), withDestinationURL: outside)
        guard run("/usr/bin/ditto", ["-c", "-k", hostile.path, work.appending(path: "hostile.zip").path]),
            let hostileZip = try? Data(contentsOf: work.appending(path: "hostile.zip"))
        else { return record("plugins: a zip with a link beside the bundle", false) }
        let hostileSHA = SHA256.hash(data: hostileZip).map { String(format: "%02x", $0) }.joined()
        files["/devtools/ArtemisDevTools-\(hostileSHA.prefix(8)).zip"] = hostileZip
        guard let server = serveFiles(files) else { return record("plugins: the loopback server starts", false) }
        defer { close(server.socket) }
        Addons.base = URL(string: "http://127.0.0.1:\(server.port)/")!
        Addons.catalogueKey = key.publicKey.rawRepresentation.base64EncodedString()

        record("plugins: a bundle signed by another team is refused", !AddonPlugins.valid(built, cdhash: cdhash, team: "ZZZZZZZZZZ"))
        let developerID = " and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
        record(
            "plugins: a Developer ID build refuses a plug-in signed with a development certificate, and a revocation check passes a good one",
            AddonPlugins.issuer.isEmpty && AddonPlugins.valid(built, cdhash: cdhash, revocation: true)
                && !AddonPlugins.valid(built, cdhash: cdhash, issuer: developerID))
        let adHoc = work.appending(path: "adhoc/ArtemisDevTools.bundle")
        try? FileManager.default.createDirectory(at: adHoc.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: built, to: adHoc)
        record(
            "plugins: an ad-hoc signed copy is refused",
            run("/usr/bin/codesign", ["--force", "--sign", "-", adHoc.path])
                && !AddonPlugins.valid(adHoc, cdhash: AddonPlugins.cdhash(adHoc) ?? cdhash))

        Addons.manifest[.devTools] = ["ArtemisDevTools.zip": .init(sha256: sha, size: entry.size, cdhash: String(repeating: "0", count: 40))]
        Addons.manifest[.boosts] = ["editor.js": .init(sha256: sha, size: 1)]
        async let plugin: Void = addons.install(.devTools)
        async let file: Void = addons.install(.boosts)
        _ = await (plugin, file)
        record(
            "plugins: a validly signed bundle whose cdhash isn't the pinned one never loads; two add-ons failing at once both say so",
            !addons.installed.contains(.devTools) && Set(addons.failed.keys) == [.devTools, .boosts] && plugins.commands.isEmpty
                && addons.installing.isEmpty, "\(addons.failed)")
        addons.forgive(.boosts)
        Addons.manifest[.boosts] = manifest[.boosts]

        Addons.manifest[.devTools] = ["ArtemisDevTools.zip": .init(sha256: hostileSHA, size: hostileZip.count, cdhash: cdhash)]
        await addons.install(.devTools)
        let devFolder = Addons.folder(.devTools)
        record(
            "plugins: a pinned zip holding anything beside its one bundle is refused and leaves nothing",
            !addons.installed.contains(.devTools) && addons.failed[.devTools] != nil && plugins.commands.isEmpty
                && !FileManager.default.fileExists(atPath: devFolder.path))
        try? FileManager.default.createDirectory(at: work.appending(path: "big"), withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: zip, to: work.appending(path: "big/ArtemisDevTools.zip"))
        let bigRefused = await AddonDownload.unzip(work.appending(path: "big/ArtemisDevTools.zip"), root: "ArtemisDevTools.bundle", cap: 1000) != nil
        try? FileManager.default.copyItem(at: zip, to: work.appending(path: "big/ArtemisDevTools.zip"))
        let misnamed = await AddonDownload.unzip(work.appending(path: "big/ArtemisDevTools.zip"), root: "Other.bundle") != nil
        record(
            "plugins: a zip that unpacks past its size limit, or whose bundle has another name, is refused",
            bigRefused && misnamed && !FileManager.default.fileExists(atPath: work.appending(path: "big/Other.bundle").path))

        Addons.manifest[.devTools] = ["ArtemisDevTools.zip": entry]
        await addons.install(.devTools)
        let page = WKWebView()
        let command = plugins.commands.first { $0.owner == .devTools }?.command
        record(
            "plugins: install unzips the app's copy, checks and loads the plug-in, which adds its page command",
            addons.installed.contains(.devTools) && command?.id == "inspector"
                && command?.title(page) == "Show Web Inspector" && command?.keys.count == 2,
            "team \(team), commands \(plugins.commands.map(\.id))")
        // as a key press or opening the menu would, since an item appears only once its menu updates
        func menuItems(_ title: String) -> [NSMenuItem] {
            func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
            NSApp.mainMenu.map(AppDelegate.refresh)
            return walk(NSApp.mainMenu).filter { $0.title == title }
        }
        await settle { !menuItems("Show Web Inspector ").isEmpty }
        record(
            "plugins: the plug-in's command takes over the menu, with its second key (F12) as its own item",
            menuItems("Show Web Inspector").count == 1 && menuItems("Show Web Inspector ").count == 1
                && menuItems("Show Web Inspector").first?.keyEquivalentModifierMask == [.command, .option],
            menuItems("Show Web Inspector").map { "\($0.keyEquivalent.unicodeScalars.map(\.value)) \($0.keyEquivalentModifierMask.rawValue)" }
                .joined(separator: ", ") + " / F12 items \(menuItems("Show Web Inspector ").count)")

        let installed = Addons.bundle(.devTools, "ArtemisDevTools.zip", entry)
        let plist = installed.appending(path: "Contents/Info.plist")
        let original = try? Data(contentsOf: plist)
        try? ((original ?? Data()) + Data(" ".utf8)).write(to: plist)
        let settledTampered = await Addons.settled()
        let tamperedRefused = !AddonPlugins.valid(installed, cdhash: cdhash) && !settledTampered.contains(.devTools)
        await addons.update()
        let leftover = Addons.file(.devTools, "ArtemisDevTools.zip", entry)
        record(
            "plugins: a file changed inside the installed bundle fails the check and keeps it off at launch, and the next update replaces it",
            tamperedRefused && addons.installed.contains(.devTools) && AddonPlugins.valid(installed, cdhash: cdhash)
                && !FileManager.default.fileExists(atPath: leftover.path))
        addons.uninstall(.devTools)
        Addons.added.insert(.devTools)
        try? FileManager.default.createDirectory(at: installed.appending(path: "Contents"), withIntermediateDirectories: true)
        try? original?.write(to: plist)
        try? Data("PK".utf8).write(to: leftover)
        let halfRefused = await !Addons.settled().contains(.devTools)
        await addons.update()
        record(
            "plugins: a half-unpacked bundle and its zip, as quitting mid-install leaves them, stay off at launch and the next update replaces them",
            halfRefused && addons.installed.contains(.devTools) && AddonPlugins.valid(installed, cdhash: cdhash)
                && !FileManager.default.fileExists(atPath: leftover.path) && plugins.commands.contains { $0.owner == .devTools })

        addons.uninstall(.devTools)
        await settle { menuItems("Show Web Inspector ").isEmpty }
        record(
            "plugins: remove stops the plug-in, drops its commands and its menu items, and deletes the bundle",
            plugins.commands.isEmpty && !FileManager.default.fileExists(atPath: installed.path)
                && menuItems("Show Web Inspector ").isEmpty && menuItems("Show Web Inspector").count == 1)
        if let manager = BrowserWindows.shared.allManagers.first(where: { $0.kind == .main }),
            let offer = menuItems("Show Web Inspector").first, let action = offer.action
        {
            NSApp.sendAction(action, to: offer.target, from: offer)
            await settle { manager.card != nil }
            record("plugins: ⌥⌘I without the add-on offers it over the window", manager.card == .addon(.devTools), "\(String(describing: manager.card))")
            manager.card = nil
        } else {
            record("plugins: ⌥⌘I without the add-on offers it over the window", false, "no window or item")
        }
        await addons.install(.devTools)
        record(
            "plugins: adding it again in the same run starts it again",
            plugins.commands.contains { $0.owner == .devTools && $0.command.id == "inspector" })

        let migrated = defaults.object(forKey: Addons.migratedKey)
        let builtInMigrated = defaults.object(forKey: Addons.builtInMigratedKey)
        defaults.set(true, forKey: Addons.builtInMigratedKey)
        defer { defaults.set(builtInMigrated, forKey: Addons.builtInMigratedKey) }
        defaults.removeObject(forKey: Addons.migratedKey)
        Addons.added = []
        Addons.migrate(existing: false)
        Addons.migrate(existing: true)
        let freshStaysBasic = Addons.added.isEmpty
        defaults.removeObject(forKey: Addons.migratedKey)
        Addons.migrate(existing: true)
        record(
            "plugins: someone who used Artemis before add-ons keeps the Web Inspector and Capture, once; a new install starts basic",
            freshStaysBasic && Addons.added.subtracting([.boosts]) == [.devTools, .capture])
        defaults.set(migrated, forKey: Addons.migratedKey)
        await addons.install(.devTools)

        func offer(_ name: String) async -> Bool {
            Addons.catalogueURL = Addons.base.appending(path: name)
            let before = (Addons.serial, Addons.manifest[.devTools])
            await addons.update()
            return before != (Addons.serial, Addons.manifest[.devTools])
        }
        let forged = await offer("forged.json")
        let newerTaken = await offer("newer.json")
        let olderTaken = await offer("older.json")
        let equalTaken = await offer("equal.json")
        record("plugins: a signed catalogue with the serial already held is refused", !equalTaken)
        let elsewhereTaken = await offer("elsewhere.json")
        let tooNewTaken = await offer("toonew.json")
        record(
            "plugins: a catalogue signed with another key, for another channel, an older one, and a plug-in for a newer kit are refused, though a newer kit's still takes an add-on back",
            !forged && !elsewhereTaken && newerTaken && !olderTaken && !tooNewTaken && Addons.withdrawn(.webApps)
                && Addons.manifest[.devTools]?.first?.value == newer
                && Addons.serial == defaults.integer(forKey: Addons.seenKey)
                && (try? Data(contentsOf: stored)) == newerCatalogue)
        _ = await offer("rebuilt.json")
        record(
            "plugins: a catalogue with another build of a loaded plug-in waits for a relaunch, and the loaded one stays",
            Addons.manifest[.devTools]?.first?.value == newer && Addons.pending[.devTools] != nil && addons.failed.isEmpty
                && addons.installed.contains(.devTools)
                && plugins.commands.contains { $0.owner == .devTools } && Addons.serial == defaults.integer(forKey: Addons.seenKey))
        addons.uninstall(.devTools)
        await addons.install(.devTools)
        record(
            "plugins: a newer signed catalogue's plug-in downloads and loads",
            addons.installed.contains(.devTools) && Addons.manifest[.devTools]?.first?.value == newer
                && plugins.commands.contains { $0.owner == .devTools })

        let boostPins = Addons.manifest[.boosts]
        let dataTaken = await offer("data.json")
        record(
            "plugins: a fetched catalogue can't re-pin an add-on's plain files, only the app can",
            dataTaken && Addons.manifest[.boosts] == boostPins && Addons.pending[.boosts] == nil)
        Addons.freshUntil = nil
        let expiredTaken = await offer("expired.json")
        record("plugins: a catalogue past its expiry is refused, and Settings says updates couldn't be checked", !expiredTaken && addons.stale)
        Addons.freshUntil = fresh
        let undatedTaken = await offer("undated.json")
        record("plugins: a fetched catalogue that doesn't say when it expires is refused", !undatedTaken)
        let (serialBefore, seenBefore) = (Addons.serial, defaults.integer(forKey: Addons.seenKey))
        let appBoosts = Addons.manifest[.boosts]
        _ = await offer("lapsed.json")
        record(
            "plugins: a newer catalogue past its date still takes an add-on back, without being kept or raising the serial",
            Addons.withdrawn(.boosts) && Addons.serial == serialBefore && defaults.integer(forKey: Addons.seenKey) == seenBefore)
        Addons.manifest[.boosts] = appBoosts
        Addons.applyStored()
        record(
            "plugins: a withdrawal from a catalogue past its date holds after a relaunch, over the app's pin and the kept catalogue",
            appBoosts?.isEmpty == false && Addons.withdrawn(.boosts))
        let withdrawnTaken = await offer("withdrawn.json")
        record(
            "plugins: a catalogue that takes an add-on back stops it at once and no longer offers it, without a failure",
            withdrawnTaken && !addons.installed.contains(.devTools) && !plugins.commands.contains { $0.owner == .devTools }
                && !Addons.ID.offered.contains(.devTools) && addons.failed.isEmpty)
        addons.uninstall(.devTools)
        Addons.catalogueURL = Addons.base.appending(path: "fresh.json")
        await addons.install(.devTools)
        record(
            "plugins: a first install fetches the catalogue before the files, so it gets the newest build",
            addons.installed.contains(.devTools) && Addons.manifest[.devTools]?.first?.value == newer
                && plugins.commands.contains { $0.owner == .devTools })

        func kept(_ serial: Int, signedBy signer: Curve25519.Signing.PrivateKey, pinning pin: AddonDownload.Entry? = nil, expires: Int? = lapse) -> Bool {
            let data = catalogue(serial, pin ?? entry, expires: expires)
            try? data.write(to: stored)
            try? signer.signature(for: data).write(to: stored.appendingPathExtension(Addons.signatureExtension))
            Addons.applyStored()
            return Addons.manifest[.devTools]?.first?.value == pin ?? entry
        }
        let top = Addons.serial
        defer { Addons.resetSerial(top) }
        let forgedKept = kept(top + 3, signedBy: Curve25519.Signing.PrivateKey())
        defaults.set(top + 9, forKey: Addons.seenKey)
        let rolledBack = kept(top + 2, signedBy: key)
        defaults.set(top, forKey: Addons.seenKey)
        record(
            "plugins: at launch a stored catalogue applies only when signed and no older than any seen",
            !forgedKept && !rolledBack && kept(top + 1, signedBy: key) && Addons.serial == top + 1)
        let unfetched = AddonDownload.Entry(sha256: rezippedSHA, size: rezipped.count, cdhash: String(repeating: "1", count: 40), kit: artemisKitAPI)
        Addons.freshUntil = nil
        let updateStaged = !kept(top + 4, signedBy: key, pinning: unfetched, expires: 1) && Addons.pending[.devTools]?.first?.value == unfetched
        let installedKept = kept(top + 5, signedBy: key, pinning: newer, expires: 1)
        record(
            "plugins: at launch a stored catalogue past its date keeps the installed build and stages its update, not the built-in one, and Settings says updates couldn't be checked",
            updateStaged && installedKept && addons.stale)

        // a launch: the app's own pin, the catalogue kept in devtools' name for the build it runs, then the last
        let folder = stored.deletingLastPathComponent()
        let (lent, other) = (folder.appending(path: "running-devtools.json"), folder.appending(path: "running-boosts.json"))
        func write(_ data: Data, to url: URL) {
            try? data.write(to: url)
            try? key.signature(for: data).write(to: url.appendingPathExtension(Addons.signatureExtension))
        }
        func relaunch(lending running: Data, keptAs serial: Int, _ last: Data) {
            write(running, to: lent)
            write(last, to: stored)
            defaults.set(serial, forKey: Addons.runningKey(.devTools))
            (Addons.manifest[.devTools], Addons.pending[.devTools]) = (["ArtemisDevTools.zip": entry], nil)
            Addons.applyStored()
        }
        relaunch(lending: catalogue(top + 6, newer, expires: 1), keptAs: top + 6, catalogue(top + 7, unfetched))
        record(
            "plugins: at launch an add-on whose update hasn't landed runs the build it ran, even from a catalogue past its date",
            Addons.manifest[.devTools]?.first?.value == newer && Addons.pending[.devTools]?.first?.value == unfetched)
        // lent is anything other than what the newest alone leaves: the app's build, and the newest's pin waiting unless it's that build
        func lends(_ running: Data, keptAs serial: Int, newest: Int, pinning pin: AddonDownload.Entry = unfetched) -> Bool {
            relaunch(lending: running, keptAs: serial, catalogue(newest, pin))
            return Addons.manifest[.devTools]?.first?.value != entry || Addons.pending[.devTools]?.first?.value != (pin == entry ? nil : pin)
        }
        let boostsOnly = String(decoding: catalogue(top + 11, newer), as: UTF8.self).replacingOccurrences(of: #""devtools":"#, with: #""boosts":"#)
        let lentNothing = [
            lends(catalogue(top + 8, newer), keptAs: top + 5, newest: top + 9),
            lends(catalogue(top + 9, newer), keptAs: top + 9, newest: top + 10),
            lends(Data(boostsOnly.utf8), keptAs: top + 11, newest: top + 12),
            lends(catalogue(top + 13, unfetched), keptAs: top + 13, newest: top + 14, pinning: entry),
        ]
        record(
            "plugins: a kept catalogue lends nothing when its serial isn't the one recorded, it's no newer than the app's, it pins another add-on, or its build isn't on disk",
            lentNothing == [false, false, false, false], "\(lentNothing)")
        write(catalogue(top + 16, newer), to: other)
        defaults.set(top + 16, forKey: Addons.runningKey(.boosts))
        relaunch(lending: catalogue(top + 16, newer), keptAs: top + 16, Data(#"{"serial":\#(top + 17),"expires":\#(lapse),"addons":{"devtools":{}}}"#.utf8))
        record(
            "plugins: a withdrawal wins over the build kept for that add-on and forgets it, and only it",
            Addons.withdrawn(.devTools) && !FileManager.default.fileExists(atPath: lent.path) && defaults.object(forKey: Addons.runningKey(.devTools)) == nil
                && FileManager.default.fileExists(atPath: other.path) && defaults.integer(forKey: Addons.runningKey(.boosts)) == top + 16)
        _ = kept(top + 18, signedBy: key, pinning: newer)
        _ = kept(top + 19, signedBy: key, pinning: unfetched)
        try? FileManager.default.removeItem(at: lent)
        defaults.removeObject(forKey: Addons.runningKey(.devTools))
        _ = await offer("later.json")
        let keptOther = FileManager.default.fileExists(atPath: lent.path) || defaults.object(forKey: Addons.runningKey(.devTools)) != nil
        let before = try? Data(contentsOf: stored)
        _ = await offer("latest.json")
        record(
            "plugins: a newer catalogue keeps the one before it in the name of an added add-on, only when it pins the build that runs",
            !keptOther && before != nil && (try? Data(contentsOf: lent)) == before && defaults.integer(forKey: Addons.runningKey(.devTools)) == top + 90,
            "kept another \(keptOther)")
        _ = await offer("newkit.json")
        let withdrawnLive = Addons.withdrawn(.devTools)
        relaunch(lending: catalogue(top + 140, newer), keptAs: top + 140, catalogue(top + 150, newer))
        record(
            "plugins: a withdrawal from a catalogue for a newer kit holds after a relaunch, over the app's pin, an older signed catalogue and a kept build",
            withdrawnLive && Addons.withdrawn(.devTools) && !FileManager.default.fileExists(atPath: lent.path))
        record(
            "plugins: a catalogue at or past that withdrawal pins the add-on again and ends it",
            kept(top + 190, signedBy: key, pinning: newer) && defaults.object(forKey: Addons.withdrawnKey(.devTools)) == nil)
    }

    /// serves `files` by request path from loopback until `socket` is closed; anything else is a 404
    /// `cut` sends only that much of each body, and `hold` then keeps the connection open that many seconds
    nonisolated static func serveFiles(_ files: [String: Data], cut: Int? = nil, hold: UInt32 = 0, wait: UInt32 = 0) -> (socket: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound, listen(fd, 8) == 0 else {
            close(fd)
            return nil
        }
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                var request = [UInt8](repeating: 0, count: 4096)
                let n = read(client, &request, request.count)
                let path = n > 0 ? String(decoding: request.prefix(n), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) : nil
                let body = path.flatMap { files[$0] }
                let reply = Data("HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n".utf8)
                    + (body.map { $0.prefix(cut ?? $0.count) } ?? Data())
                if wait > 0 { sleep(wait) }
                _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
                if hold > 0 { sleep(hold) }
                close(client)
            }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }
}
#endif
