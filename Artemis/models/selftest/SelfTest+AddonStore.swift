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
    /// Settings › Add-ons as a store: a card per add-on with its picture and words, a detail sheet whose button
    /// works, the offer card's picture, and a catalogue's picture shown only when it matches its pin
    static func testAddonStore(manager: TabManager) async {
        let addons = Addons.shared, defaults = UserDefaults.standard
        let all = Addons.ID.allCases
        let bare = all.filter { NSImage(named: "addon-\($0.rawValue)") == nil || $0.detail.isEmpty || $0.points.isEmpty }
        record("add-on store: every add-on has a screenshot in the app, a line and a few points", bare.isEmpty, "missing \(bare)")

        let wasAdded = Addons.added.contains(.devTools)
        addons.uninstall(.devTools)
        SettingsView.open(.addons)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        await settle(.seconds(10)) { labelled("About \(Addons.ID.devTools.title)") != nil }
        let unlisted = Addons.ID.offered.filter { labelled("About \($0.title)", in: settings()) == nil }
        record("add-on store: the pane shows a card for every offered add-on", unlisted.isEmpty, "missing \(unlisted)")
        let opened = await tapLabelled("About \(Addons.ID.devTools.title)")
        await settle(.seconds(5)) { settings()?.attachedSheet != nil }
        let sheet = settings()?.attachedSheet
        let installPressed = await tapLabelled("Install \(Addons.ID.devTools.title)", in: sheet)
        await settle(.seconds(30)) { addons.installed.contains(.devTools) }
        let installed = addons.installed.contains(.devTools)
        let removePressed = await tapLabelled("Remove \(Addons.ID.devTools.title)", in: sheet)
        await settle(.seconds(5)) { sheet?.attachedSheet != nil }
        let asked = sheet?.attachedSheet != nil && addons.installed.contains(.devTools)
        // an alert's button reports nothing from its press; the removal below is the proof
        _ = await tapLabelled("Remove", in: sheet?.attachedSheet)
        await settle(.seconds(5)) { !addons.installed.contains(.devTools) }
        let removed = !addons.installed.contains(.devTools) && !Addons.added.contains(.devTools)
        let done = await tapLabelled("Done", in: sheet)
        await settle(.seconds(5)) { settings()?.attachedSheet == nil }
        record(
            "add-on store: a card opens its detail sheet, whose button installs it and removes it once confirmed, and Done closes it",
            opened && sheet.map { labelled("\(Addons.ID.devTools.title) in use", in: $0) != nil } == true && installPressed && installed
                && removePressed && asked && removed && done && settings()?.attachedSheet == nil,
            "opened \(opened), sheet \(sheet != nil), install \(installPressed)/\(installed), remove \(removePressed)/\(asked)/\(removed), done \(done)")
        settings()?.close()

        manager.card = .addon(.devTools)
        await settle { labelled("\(Addons.ID.devTools.title) in use", in: BrowserWindows.shared.window(of: manager)) != nil }
        record(
            "add-on store: the offer card shows the add-on's picture",
            labelled("\(Addons.ID.devTools.title) in use", in: BrowserWindows.shared.window(of: manager)) != nil)
        manager.card = nil
        if wasAdded { await addons.install(.devTools) }

        // a catalogue's picture: one whose bytes don't match is neither shown nor kept, one that matches replaces the app's own
        let saved = (Addons.catalogueURL, Addons.catalogueKey, Addons.base, Addons.screenshotPins, Addons.serial, defaults.object(forKey: Addons.seenKey))
        let stored = AppStorageLocation.directory.appending(path: "Addons/catalogue.json")
        let hadStored = FileManager.default.fileExists(atPath: stored.path)
        defer {
            (Addons.catalogueURL, Addons.catalogueKey, Addons.base, Addons.screenshotPins) = (saved.0, saved.1, saved.2, saved.3)
            Addons.resetSerial(saved.4)
            defaults.set(saved.5, forKey: Addons.seenKey)
            if !hadStored { for file in [stored, stored.appendingPathExtension("sig")] { try? FileManager.default.removeItem(at: file) } }
        }
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let picture = bitmap?.representation(using: .jpeg, properties: [:]) else { return record("add-on store: a test picture", false) }
        var forged = picture
        forged[forged.count / 2] ^= 1
        let sha = SHA256.hash(data: picture).map { String(format: "%02x", $0) }.joined()
        let entry = AddonDownload.Entry(sha256: sha, size: picture.count)
        let key = Curve25519.Signing.PrivateKey()
        let catalogue = Data(#"{"serial":\#(max(Addons.serial, defaults.integer(forKey: Addons.seenKey)) + 1),"addons":{},"screenshots":{"devtools":{"sha256":"\#(sha)","size":\#(picture.count)}}}"#.utf8)
        let signature = Data(try! key.signature(for: catalogue).base64EncodedString().utf8)
        let path = "/devtools/screenshot-\(sha.prefix(8)).jpg"
        guard let wrong = serveFiles(["/c.json": catalogue, "/c.json.sig": signature, path: forged]), let right = serveFiles([path: picture])
        else { return record("add-on store: the loopback servers start", false) }
        defer { for server in [wrong, right] { close(server.socket) } }
        Addons.catalogueKey = key.publicKey.rawRepresentation.base64EncodedString()
        Addons.base = URL(string: "http://127.0.0.1:\(wrong.port)/")!
        Addons.catalogueURL = Addons.base.appending(path: "c.json")
        let own = NSImage(named: "addon-devtools")
        await addons.refreshStore()
        let file = Addons.screenshotFile(.devTools, entry)
        let refused = Addons.screenshotPins[.devTools] == entry && addons.screenshot(.devTools) === own
            && !FileManager.default.fileExists(atPath: file.path)
        Addons.base = URL(string: "http://127.0.0.1:\(right.port)/")!
        await addons.refreshStore()
        let shown = addons.screenshot(.devTools)
        record(
            "add-on store: a catalogue's picture is fetched and shown only when it matches its pin",
            refused && shown != nil && shown !== own && FileManager.default.fileExists(atPath: file.path),
            "refused \(refused), shown \(shown.map { "\($0.size)" } ?? "none")")
        Addons.screenshotPins = saved.3
        await addons.loadScreenshots()
        record(
            "add-on store: once no catalogue pins it, the fetched picture is deleted and the app's own is back",
            addons.screenshot(.devTools) === own && !FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
