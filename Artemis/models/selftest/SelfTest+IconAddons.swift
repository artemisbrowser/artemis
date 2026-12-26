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
    /// the mean difference per channel, 0–255, of two icons drawn at 64 px
    private static func iconGap(_ a: NSImage, _ b: NSImage?) -> Double {
        func pixels(_ image: NSImage) -> [UInt8] {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 256, bitsPerPixel: 32)!
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
            return Array(UnsafeBufferPointer(start: rep.bitmapData!, count: 64 * 256))
        }
        guard let b else { return .infinity }
        return zip(pixels(a), pixels(b)).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / (64 * 256)
    }

    static func testIconAddons() async {
        let defaults = UserDefaults.standard
        let (manifest, base, chosen) = (AppIconAddons.manifest, AppIconAddons.base, defaults.string(forKey: AppIconChoice.storageKey))
        let folder = AppStorageLocation.directory.appending(path: "AppIcons")
        defer {
            AppIconAddons.manifest = manifest
            AppIconAddons.base = base
            defaults.set(chosen, forKey: AppIconChoice.storageKey)
            try? FileManager.default.removeItem(at: folder)
            AppIconChoice.apply()
        }

        let alternates = AppIconChoice.allCases.filter { $0 != .bundled && !$0.shipsWhole }
        let unlisted = alternates.filter { c in ["light", "dark"].contains { manifest["\(c.rawValue)-\($0)"] == nil } }
        let large = AppIconChoice.allCases.filter { !$0.shipsWhole }.filter { c in
            [false, true].contains { (c.image(dark: $0)?.representations.map(\.pixelsWide).max() ?? .max) > 256 }
        }
        record(
            "icon addons: every alternate that downloads has both renders in the manifest and ships only a preview of 256 px or less",
            unlisted.isEmpty && large.isEmpty, "unlisted \(unlisted) large \(large)")

        try? FileManager.default.removeItem(at: folder)
        AppIconAddons.base = URL(string: "http://127.0.0.1:9/")!
        defaults.removeObject(forKey: AppIconChoice.storageKey)
        AppIconChoice.apply()
        record(
            "icon addons: Christmas is never on by itself, nor the colour of an update",
            AppIconChoice.current == .bundled
                && (0..<200).allSatisfy { ![.christmas, .home].contains(WhatsNew.accent(for: "\($0)")) })
        var christmas = false
        AppIconAddons.shared.pick(.christmas) {
            defaults.set(AppIconChoice.christmas.rawValue, forKey: AppIconChoice.storageKey)
            AppIconChoice.apply()
            christmas = true
        }
        await settle { christmas }
        let sizes = [false, true].map { AppIconChoice.christmas.image(dark: $0)?.representations.map(\.pixelsWide).max() }
        // the Dock image reads back re-encoded, so it is compared as drawn: the look in use, then the other
        let dark = AppIconChoice.iconsAreDark
        let looks = [dark, !dark].map { iconGap(NSApp.applicationIconImage, AppIconChoice.christmas.image(dark: $0)) }
        record(
            "icon addons: Christmas goes on with no download, at full size in both looks",
            christmas && sizes == [1024, 1024] && AppIconAddons.shared.failed == nil
                && looks[0] < 2 && looks[1] > 8
                && !FileManager.default.fileExists(atPath: folder.path),
            "sizes \(sizes) gaps \(looks)")

        // 40 px, a size no app icon has, so the Dock image shows which one applied
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        var tampered = png
        tampered[png.count / 2] ^= 1
        let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let entry = AddonDownload.Entry(sha256: sha, size: png.count)
        var files: [String: Data] = [:]
        for name in ["mars", "neptune", "nebula", "io"] {
            for look in ["light", "dark"] {
                AppIconAddons.manifest["\(name)-\(look)"] = entry
                files["/\(name)-\(look)-\(sha.prefix(8)).png"] = name == "neptune" ? tampered : png
            }
        }
        guard let server = serveFiles(files) else { return record("icon addons: the loopback server starts", false) }
        defer { close(server.socket) }
        try? FileManager.default.removeItem(at: folder)
        AppIconAddons.base = URL(string: "http://127.0.0.1:\(server.port)/")!
        func applied() -> Bool { NSApp.applicationIconImage.size == NSSize(width: 40, height: 40) }

        defaults.set(AppIconChoice.mars.rawValue, forKey: AppIconChoice.storageKey)
        AppIconChoice.apply()
        let waited = !applied()
        await settle(.seconds(10)) { applied() }
        record(
            "icon addons: a chosen icon not yet downloaded shows the bundled one, then itself once fetched",
            waited && applied() && AppIconAddons.data(.mars, dark: false) == png && AppIconAddons.data(.mars, dark: true) == png)

        let rejected = await AppIconAddons.shared.fetch(.neptune)
        record(
            "icon addons: a download whose hash doesn't match the manifest is refused and never stored",
            !rejected && !FileManager.default.fileExists(atPath: folder.appending(path: "neptune-light.png").path)
                && !FileManager.default.fileExists(atPath: folder.appending(path: "neptune-dark.png").path))

        AppIconAddons.base = URL(string: "http://localhost:\(server.port)/")!
        let plain = await AppIconAddons.shared.fetch(.io)
        record("icon addons: plain HTTP is refused off the loopback address", !plain && AppIconAddons.data(.io, dark: false) == nil)

        guard let gone = serveFiles([:]) else { return record("icon addons: a closed port is found", false) }
        close(gone.socket)
        AppIconAddons.base = URL(string: "http://127.0.0.1:\(gone.port)/")!
        var committed = false
        AppIconAddons.shared.pick(.nebula) { committed = true }
        await settle(.seconds(10)) { AppIconAddons.shared.failed == .nebula }
        record(
            "icon addons: offline, a pick fails with an error and the current icon stays",
            AppIconAddons.shared.failed == .nebula && !committed && AppIconChoice.current == .mars && applied())
    }
}
#endif
