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
    static func testNightlyCatalogue(manager: TabManager) async {
        let addons = Addons.shared, plugins = AddonPlugins.shared, defaults = UserDefaults.standard, key = "selftestNightlyCatalogue"
        let site = Addons.base.deletingLastPathComponent()
        let entry = Addons.manifest[.devTools]?["ArtemisDevTools.zip"]
        let title = Addons.ID.devTools.title
        let page = manager.newTab(url: nil, select: true)
        defer { manager.close(page) }
        guard let server = serveLoopback("<html><title>inspect me</title><body>page</body></html>"), let entry, Addons.channel == "nightly"
        else { return record("nightly catalogue: a nightly lab with the site set and a page server", false, "channel \(Addons.channel ?? "none")") }
        defer { close(server.socket) }
        _ = await loadRemote(page, "http://127.0.0.1:\(server.port)/")
        func inspecting() -> Bool { plugins.commands.first { $0.owner == .devTools }?.command.title(page.webView) == "Close Web Inspector" }
        func menuItem(_ title: String) -> NSMenuItem? {
            func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
            NSApp.mainMenu.map(AppDelegate.refresh)
            return walk(NSApp.mainMenu).first { $0.title == title }
        }
        func gone() -> Bool { !FileManager.default.fileExists(atPath: Addons.folder(.devTools).path) }

        guard defaults.bool(forKey: key) else {
            let served = (try? await URLSession.shared.data(from: Addons.catalogueURL!))?.0 ?? Data()
            let sig = (try? await URLSession.shared.data(from: Addons.catalogueURL!.appendingPathExtension("sig")))?.0 ?? Data()
            let catalogue = Data(base64Encoded: String(decoding: sig, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { Addons.signed(served, $0) }
            record(
                "nightly catalogue: the served catalogue's Sparkle signature checks out for the nightly channel and pins what the app pins, with no zip in the app",
                catalogue?.serial == Addons.serial && catalogue?.addons[Addons.ID.devTools.rawValue]?["ArtemisDevTools.zip"] == entry
                    && Bundle.main.urls(forResourcesWithExtension: "zip", subdirectory: "Addons")?.isEmpty != false,
                "serial \(catalogue?.serial ?? -1) vs \(Addons.serial)")

            SettingsView.open(.addons)
            let pressed = await tapLabelled("Install \(title)")
            await settle(.seconds(60)) { addons.installed.contains(.devTools) && Addons.added.contains(.devTools) }
            record(
                "nightly catalogue: Install in Settings › Add-ons downloads Developer tools from the site, checks and loads it",
                pressed && addons.installed.contains(.devTools) && Addons.added.contains(.devTools) && addons.failed[.devTools] == nil,
                "pressed \(pressed), installed \(addons.installed), added \(Addons.added), failed \(addons.failed)")
            NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }?.close()
            BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
            await settle { menuItem("Show Web Inspector ") != nil }
            press("i", [.command, .option])
            await settle(.seconds(5)) { inspecting() }
            let byShortcut = inspecting()
            press("i", [.command, .option])
            await settle(.seconds(5)) { !inspecting() }
            press(String(UnicodeScalar(0xF70F)!), [.function])
            await settle(.seconds(5)) { inspecting() }
            let byF12 = inspecting()
            press(String(UnicodeScalar(0xF70F)!), [.function])
            await settle(.seconds(5)) { !inspecting() }
            record("nightly catalogue: ⌥⌘I and F12 each open the Web Inspector", byShortcut && byF12, "⌥⌘I \(byShortcut), F12 \(byF12)")

            SettingsView.open(.addons)
            let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
            let removed = await tapLabelled("Remove \(title)")
            await settle(.seconds(5)) { settings()?.attachedSheet != nil }
            _ = await tapLabelled("Remove", in: settings()?.attachedSheet)
            await settle(.seconds(5)) { !addons.installed.contains(.devTools) }
            record(
                "nightly catalogue: Remove in Settings stops it and deletes its files",
                removed && !addons.installed.contains(.devTools) && !Addons.added.contains(.devTools) && gone()
                    && !plugins.commands.contains { $0.owner == .devTools })
            NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }?.close()
            BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
            await settle { menuItem("Show Web Inspector ") == nil && NSApp.keyWindow === BrowserWindows.shared.window(of: manager) }

            press("i", [.command, .option])
            await settle { manager.card == .addon(.devTools) }
            let offered = manager.card == .addon(.devTools)
            let added = await tapLabelled("Add")
            await settle(.seconds(60)) { manager.card == nil && inspecting() }
            record(
                "nightly catalogue: ⌥⌘I without it offers it in place, and Add downloads it from the site and opens the inspector on the page",
                offered && added && addons.installed.contains(.devTools) && manager.card == nil && inspecting(),
                "offered \(offered), pressed \(added), card \(String(describing: manager.card)), failure \(addons.failure(.devTools) ?? "none")")
            press("i", [.command, .option])
            defaults.set(true, forKey: key)
            emit("nightly catalogue: relaunch with the same group for the second half")
            return
        }
        defaults.removeObject(forKey: key)
        record(
            "nightly catalogue: after a relaunch Developer tools is still added and loaded, from what's on disk",
            Addons.added.contains(.devTools) && addons.installed.contains(.devTools) && plugins.commands.contains { $0.owner == .devTools })

        let serial = Addons.serial
        /// installs from `folder` of the site, its catalogue there or not; true when nothing is left behind on a failure
        func install(from folder: String) async -> Bool {
            addons.uninstall(.devTools)
            Addons.base = site.appending(path: "\(folder)/")
            Addons.catalogueURL = Addons.base.appending(path: "catalogue-nightly.json")
            await addons.install(.devTools)
            return addons.installed.contains(.devTools) || (gone() && !Addons.added.contains(.devTools) && addons.installing.isEmpty)
        }
        let missingClean = await install(from: "nocatalogue")
        record(
            "nightly catalogue: with the catalogue missing (404) the app's own pins still install from the site",
            missingClean && addons.installed.contains(.devTools) && Addons.serial == serial)
        let forgedClean = await install(from: "badsignature")
        record(
            "nightly catalogue: a newer catalogue with a bad signature is ignored, so it can't re-pin the download",
            forgedClean && addons.installed.contains(.devTools) && Addons.serial == serial && Addons.pending[.devTools] == nil)
        let expiredClean = await install(from: "expired")
        record(
            "nightly catalogue: a newer, signed catalogue past its date is ignored, so it can't re-pin the download",
            expiredClean && addons.installed.contains(.devTools) && Addons.serial == serial && Addons.pending[.devTools] == nil)
        let tamperedClean = await install(from: "tampered")
        record(
            "nightly catalogue: a tampered zip on the site is refused, says it didn't pass its check, and leaves nothing installed",
            tamperedClean && !addons.installed.contains(.devTools) && addons.failed[.devTools] == .refused,
            addons.failure(.devTools) ?? "no failure")
        let emptyClean = await install(from: "empty")
        record(
            "nightly catalogue: with nothing on the site (404) the install fails as a connection failure and leaves nothing",
            emptyClean && !addons.installed.contains(.devTools) && addons.failed[.devTools] == .unreachable,
            addons.failure(.devTools) ?? "no failure")
        addons.forgive(.devTools)
    }
}
#endif
