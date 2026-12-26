// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import CryptoKit
import SwiftUI

extension SelfTest {
    private static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
    }

    /// Settings lists a page for each installed add-on and no other; a page shows the add-on's demo once it matches
    /// its pin, over its settings and Remove; every setting that moved to a page is still found and revealed
    static func testAddonPages(manager: TabManager) async {
        let addons = Addons.shared, defaults = UserDefaults.standard, spotlight = SettingsSpotlight.shared
        let (had, paneBefore, bridgeWas, engines) = (addons.installed, defaults.string(forKey: SettingsView.paneKey), AgentBridge.shared.isEnabled, IntelligenceEngine.all)
        let saved = (Addons.catalogueURL, Addons.catalogueKey, Addons.base, Addons.videoPins, Addons.serial, defaults.object(forKey: Addons.seenKey))
        let stored = AppStorageLocation.directory.appending(path: "Addons/catalogue.json")
        let hadStored = FileManager.default.fileExists(atPath: stored.path)
        func keep(_ wanted: Set<Addons.ID>) async {
            for id in Addons.ID.offered {
                if wanted.contains(id) { await addons.install(id) } else { addons.uninstall(id) }
            }
        }
        defer {
            (Addons.catalogueURL, Addons.catalogueKey, Addons.base, Addons.videoPins) = (saved.0, saved.1, saved.2, saved.3)
            Addons.resetSerial(saved.4)
            defaults.set(saved.5, forKey: Addons.seenKey)
            if !hadStored { for file in [stored, stored.appendingPathExtension(Addons.signatureExtension)] { try? FileManager.default.removeItem(at: file) } }
            (AgentBridge.shared.isEnabled, IntelligenceEngine.all) = (bridgeWas, engines)
            defaults.set(paneBefore, forKey: SettingsView.paneKey)
            settingsWindow?.close()
        }
        // nothing here installs from the network
        Addons.catalogueURL = URL(string: "http://127.0.0.1:9/catalogue.json")

        await keep([.devTools, .capture])
        SettingsView.open(.general)
        func listed() -> [SettingsPane] { SettingsPane.groups.first { $0.contains(.addons) } ?? [] }
        let first = listed()
        addons.uninstall(.devTools)
        await addons.install(.agent)
        let rows = SettingsPane.groups.flatMap { $0 }
        record(
            "add-on pages: the sidebar's rows are the store, then exactly the installed add-ons, as they come and go",
            first == [.addons, .addon(.devTools), .addon(.capture)] && listed() == [.addons, .addon(.agent), .addon(.capture)]
                && Set(rows).count == rows.count && rows.filter { if case .addon = $0 { true } else { false } }.count == 2,
            "first \(first.map(\.rawValue)), then \(listed().map(\.rawValue))")

        func outlines(_ view: NSView) -> [NSOutlineView] { ((view as? NSOutlineView).map { [$0] } ?? []) + view.subviews.flatMap(outlines) }
        let list = settingsWindow?.contentView.flatMap(outlines)?.first
        func words(_ e: NSObject, _ depth: Int = 0) -> [String] {
            guard depth < 12 else { return [] }
            let own = ["accessibilityLabel", "accessibilityValue"].compactMap { e.responds(to: Selector(($0))) ? e.value(forKey: $0) as? String : nil }
            let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return own.filter { !$0.isEmpty } + children.compactMap { $0 as? NSObject }.flatMap { words($0, depth + 1) }
        }
        let headers = list.map { list in
            (0..<list.numberOfRows).filter { row in list.item(atRow: row).map { list.delegate?.outlineView?(list, isGroupItem: $0) == true } == true }
        } ?? []
        let titles = headers.map { list?.rowView(atRow: $0, makeIfNecessary: true).map { Set(words($0)).sorted() } ?? [] }
        let titled = zip(headers, titles).filter { !$0.1.isEmpty }
        let store = list.flatMap { list in (0..<list.numberOfRows).first { list.rowView(atRow: $0, makeIfNecessary: true).map { words($0).contains("Add-on Store") } == true } }
        record(
            "add-on pages: the sidebar titles one section, the add-ons', with its header straight above the store",
            titled.count == 1 && titled.first?.1 == ["Add-ons"] && titled.first.map { $0.0 + 1 } == store,
            "headers \(headers) say \(titles), store at row \(store ?? -1)")

        // a catalogue's demo: bytes that don't match their pin are neither played nor kept
        await addons.install(.devTools)
        let demo = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var forged = demo
        forged[forged.count / 2] ^= 1
        let sha = SHA256.hash(data: demo).map { String(format: "%02x", $0) }.joined()
        let entry = AddonDownload.Entry(sha256: sha, size: demo.count)
        let key = Curve25519.Signing.PrivateKey()
        let catalogue = Data(#"{"serial":\#(max(Addons.serial, defaults.integer(forKey: Addons.seenKey)) + 1),"expires":\#(Int(Date().timeIntervalSince1970) + 86400),"addons":{},"videos":{"devtools":{"sha256":"\#(sha)","size":\#(demo.count)}}}"#.utf8)
        let signature = Data(try! key.signature(for: catalogue).base64EncodedString().utf8)
        let path = "/devtools/demo-\(sha.prefix(8)).mp4"
        guard let wrong = serveFiles(["/c.json": catalogue, "/c.json.\(Addons.signatureExtension)": signature, path: forged]), let right = serveFiles([path: demo])
        else { return record("add-on pages: the loopback servers start", false) }
        defer { for server in [wrong, right] { close(server.socket) } }
        Addons.catalogueKey = key.publicKey.rawRepresentation.base64EncodedString()
        Addons.base = URL(string: "http://127.0.0.1:\(wrong.port)/")!
        Addons.catalogueURL = Addons.base.appending(path: "c.json")
        await addons.refreshStore()
        let file = Addons.videoFile(.devTools, entry)
        let title = Addons.ID.devTools.title
        let refusedDownload = await addons.video(.devTools) == nil && !FileManager.default.fileExists(atPath: file.path)
        SettingsView.open(.addon(.devTools))
        await settle(.seconds(10)) { labelled("Remove \(title)", in: settingsWindow) != nil }
        func frame(_ label: String) -> NSRect? {
            (labelled(label, in: settingsWindow)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
        }
        let fallback = frame("\(title) in use"), link = frame("General…"), remove = frame("Remove \(title)")
        record(
            "add-on pages: with no demo that matches, a page shows the add-on's picture, then its settings, then Remove",
            Addons.videoPins[.devTools] == entry && refusedDownload && labelled("\(title) demo", in: settingsWindow) == nil
                && fallback != nil && link != nil && remove != nil && fallback!.minY >= link!.maxY && link!.minY >= remove!.maxY,
            "pinned \(Addons.videoPins[.devTools] == entry), refused \(refusedDownload), picture \(String(describing: fallback)), row \(String(describing: link)), remove \(String(describing: remove))")

        Addons.base = URL(string: "http://127.0.0.1:\(right.port)/")!
        SettingsView.open(.addons)
        await settle { labelled("About \(title)", in: settingsWindow) != nil }
        SettingsView.open(.addon(.devTools))
        await settle(.seconds(10)) { labelled("\(title) demo", in: settingsWindow) != nil }
        let playing = frame("\(title) demo")
        record(
            "add-on pages: a demo that matches its pin is fetched and plays at the top of the page",
            playing != nil && (try? Data(contentsOf: file)) == demo && frame("Remove \(title)").map { playing!.minY >= $0.maxY } == true,
            "demo \(String(describing: playing))")
        try? forged.write(to: file)
        Addons.base = URL(string: "http://127.0.0.1:9/")!
        let tampered = await addons.video(.devTools)
        record("add-on pages: a demo changed on disk is refused", tampered == nil)
        addons.uninstall(.devTools)
        await addons.loadScreenshots()
        let kept = FileManager.default.fileExists(atPath: file.path)
        Addons.videoPins[.devTools] = nil
        await addons.loadScreenshots()
        record(
            "add-on pages: a removed add-on leaves the sidebar, and its demo stays for the store until no pin names it",
            kept && !FileManager.default.fileExists(atPath: file.path) && !SettingsPane.addon(.devTools).isListed, "kept while pinned \(kept)")

        // every row that moved to an add-on's page
        await keep(Set(Addons.ID.offered))
        AgentBridge.shared.isEnabled = true
        IntelligenceEngine.all = [IntelligenceEngine(id: UUID(), name: "Selftest", baseURL: URL(string: "http://localhost:11434/v1")!, model: "selftest", wordBudget: 1500)]
        let moved = SettingID.allCases.filter { if case .addon = $0.entry.pane { true } else { false } }
        var missed: [String] = []
        for id in moved where id.isAvailable {
            spotlight.lit = nil
            spotlight.litFrame = nil
            spotlight.reveal(id)
            let height = settingsWindow?.contentLayoutRect.height ?? 700
            await settle(.seconds(3)) { spotlight.lit == id && spotlight.litFrame.map { $0.height > 0 && (0...height).contains($0.midY) } == true }
            let landed = spotlight.lit == id && spotlight.litFrame.map { $0.height > 0 && (0...height).contains($0.midY) } == true
            if !landed || defaults.string(forKey: SettingsView.paneKey) != id.entry.pane.rawValue { missed.append(id.rawValue) }
        }
        spotlight.lit = nil
        let hidden = moved.filter { !$0.isAvailable }
        record(
            "add-on pages: all 50 settings that moved are indexed on their add-on's page, and each one shown is revealed there",
            moved.count == 50 && missed.isEmpty && hidden.count <= (addons.installed.contains(.boosts) ? 1 : 5),
            "moved \(moved.count), missed \(missed), hidden \(hidden.map(\.rawValue))")
        await keep(had)
    }

    /// `addonpagesshots`: the store and two add-on pages, light and dark, as PNGs in artemis-perf/addonpagesshots.
    /// the demos recorded on this Mac play where there are any
    static func stageAddonPagesShots(manager: TabManager) async {
        let env = ProcessInfo.processInfo.environment, addons = Addons.shared
        let out = URL(fileURLWithPath: env["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf").appending(path: "addonpagesshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let (had, pins, paneBefore) = (addons.installed, Addons.videoPins, UserDefaults.standard.string(forKey: SettingsView.paneKey))
        defer {
            NSApp.appearance = nil
            Addons.videoPins = pins
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settingsWindow?.close()
        }
        for id in [Addons.ID.capture, .intelligence, .agent, .webApps] { await addons.install(id) }
        pinRecordedDemos()
        var missed: [String] = []
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (name, pane) in [("store", SettingsPane.addons), ("capture", .addon(.capture)), ("intelligence", .addon(.intelligence))] {
                await yieldScreen(emit)
                SettingsView.open(pane)
                await settle(.seconds(10)) { settingsWindow?.title == pane.rawValue }
                settingsWindow?.makeKeyAndOrderFront(nil)
                // past the first frames of a demo
                try? await Task.sleep(for: .seconds(3))
                let image = settingsWindow.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
                let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                if (try? png?.write(to: out.appending(path: "\(name)-\(dark ? "dark" : "light").png"))) == nil { missed.append(name) }
            }
        }
        record("add-on pages shots: the store and two pages are imaged, light and dark", missed.isEmpty, "missed \(missed)")
        for id in Addons.ID.offered where !had.contains(id) { addons.uninstall(id) }
        Addons.videoPins = pins
        await addons.loadScreenshots()
    }

    /// pins the demos recorded on this Mac and puts them where a page looks, so they play without a catalogue
    private static func pinRecordedDemos() {
        let recorded = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_ADDON_VIDEOS"] ?? NSHomeDirectory() + "/.cache/artemis/addon-videos")
        for id in Addons.ID.allCases {
            guard let data = try? Data(contentsOf: recorded.appending(path: "\(id.rawValue).mp4")) else { continue }
            let entry = AddonDownload.Entry(sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), size: data.count)
            Addons.videoPins[id] = entry
            try? FileManager.default.createDirectory(at: Addons.videoFile(id, entry).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: Addons.videoFile(id, entry))
        }
    }

    /// `addonstoredemos`: the store's cards play the demos recorded on this Mac, only where they show, and what that costs
    static func testAddonStoreDemos() async {
        let addons = Addons.shared
        let (had, pins, paneBefore) = (addons.installed, Addons.videoPins, UserDefaults.standard.string(forKey: SettingsView.paneKey))
        defer {
            Addons.videoPins = pins
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settingsWindow?.close()
        }
        await addons.install(.capture)
        pinRecordedDemos()
        func players() -> [DemoPlayerView] {
            func walk(_ view: NSView) -> [DemoPlayerView] { ((view as? DemoPlayerView).map { [$0] } ?? []) + view.subviews.flatMap(walk) }
            return settingsWindow?.contentView.map(walk) ?? []
        }
        func playing() -> [DemoPlayerView] { players().filter(\.isPlaying) }
        func agrees() -> Bool { players().allSatisfy { $0.isPlaying == $0.shows } }
        /// this process's CPU over `seconds`, as a percentage of one core
        func cpu(_ seconds: Double = 12) async -> Double {
            func spent() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            let before = spent()
            try? await Task.sleep(for: .seconds(seconds))
            return (spent() - before) / seconds * 100
        }
        await yieldScreen(emit)
        NSApp.activate(ignoringOtherApps: true)
        SettingsView.open(.addons)
        await settle(.seconds(10)) { settingsWindow?.title == SettingsPane.addons.rawValue }
        guard let window = settingsWindow else { return record("add-on store demos: the Settings window", false) }
        let tall = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: window.frame.minX, y: tall.minY, width: window.frame.width, height: tall.height), display: true)
        window.makeKeyAndOrderFront(nil)
        guard window.isKeyWindow else {
            for id in Addons.ID.offered where !had.contains(id) { addons.uninstall(id) }
            return note("add-on store demos: skipped — the Settings window never became key")
        }
        await settle(.seconds(15)) { players().count >= 4 && !playing().isEmpty && agrees() }
        let (held, shown) = (players().count, playing().count)
        record(
            "add-on store demos: the store's cards hold players, and exactly those showing play",
            held >= 4 && shown >= 2 && agrees(), "\(held) players, \(shown) playing")
        let store = await cpu()

        let waiting = players().filter { !$0.shows }
        let scroller = players().first?.enclosingScrollView
        if let scroller, let content = scroller.documentView {
            content.scroll(NSPoint(x: 0, y: content.isFlipped ? content.frame.height - scroller.contentSize.height : 0))
        }
        await settle(.seconds(5)) { waiting.allSatisfy(\.isPlaying) && agrees() }
        record(
            "add-on store demos: a card out of sight waits paused, and plays once scrolled into sight",
            !waiting.isEmpty && waiting.allSatisfy(\.isPlaying) && agrees(),
            "\(waiting.count) waited, \(playing().count) playing of \(players().count) at the end, window \(window.frame.size), scroller \(scroller != nil)")

        let (everyCard, all) = (playing().count, await cpu())

        window.orderOut(nil)
        await settle(.seconds(8)) { playing().isEmpty }
        let (hidden, idle) = (playing().count, await cpu())
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(8)) { !playing().isEmpty && agrees() }
        record(
            "add-on store demos: nothing plays while the Settings window is hidden, and it resumes when shown",
            hidden == 0 && !playing().isEmpty && agrees(), "\(hidden) playing hidden, \(playing().count) after")
        let browser = BrowserWindows.shared.current.flatMap { BrowserWindows.shared.window(of: $0) }
        browser?.makeKey()
        await settle(.seconds(8)) { playing().isEmpty }
        let (behind, seen) = (playing().count, window.occlusionState.contains(.visible) && !window.isKeyWindow)
        window.makeKeyAndOrderFront(nil)
        await settle(.seconds(8)) { !playing().isEmpty && agrees() }
        record(
            "add-on store demos: nothing plays while Settings shows but another window is key, and it resumes once Settings is key",
            browser != nil && seen && behind == 0 && !playing().isEmpty && agrees(),
            "\(behind) playing while shown and not key \(seen), \(playing().count) after")

        SettingsView.open(.addon(.capture))
        await settle(.seconds(10)) { settingsWindow?.title == SettingsPane.addon(.capture).rawValue && players().count == 1 && playing().count == 1 }
        let alone = playing().count
        let page = await cpu()
        record(
            "add-on store demos: the store's playing cards take under 60% of a core",
            alone == 1 && max(store, all) < 60,
            String(
                format: "store with %d playing %.1f%%, with %d %.1f%%, a page's one %.1f%%, Settings hidden %.1f%% of a core", shown, store, everyCard, all,
                page, idle))
        for id in Addons.ID.offered where !had.contains(id) { addons.uninstall(id) }
        Addons.videoPins = pins
        await addons.loadScreenshots()
    }

    /// `addonpreview` alone: every add-on installed with its demo, Settings on the store, then left for a person
    static func stageAddonPreview() async {
        for id in Addons.ID.offered { await Addons.shared.install(id) }
        pinRecordedDemos()
        SettingsView.open(.addons)
    }
}
#endif
