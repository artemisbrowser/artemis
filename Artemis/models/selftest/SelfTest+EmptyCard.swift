// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// A space with no pages shows a faint card where its page would be, read by VoiceOver as one
    /// label; a space with a page never shows it, not for a frame of a switch, a tab pick or a close.
    static func testEmptyCard(manager: TabManager) async {
        let home = manager.currentSpace
        func announced() -> Bool { emptyCardWindow() != nil }
        func space(_ name: String, preset: Int, pages: Int) async -> (Space, [BrowserTab]) {
            let space = manager.createSpace(name: name, icon: "square.dashed", appearance: SpacePreset.all[preset].appearance, profileID: home.profileID)
            space.tabs.forEach { manager.close($0) }
            var tabs: [BrowserTab] = []
            for n in 0..<pages {
                let tab = manager.newTab(url: nil, select: true, in: space)
                await load(tab, html: "<html><title>\(name) \(n)</title><body>page \(n)</body></html>")
                tabs.append(tab)
            }
            return (space, tabs)
        }
        let (empty, _) = await space("Empty Card", preset: 1, pages: 0)
        let (paged, pages) = await space("Paged Card", preset: 2, pages: 2)
        let (other, others) = await space("Other Card", preset: 3, pages: 1)
        let (ember, _) = await space("Ember Card", preset: 3, pages: 0)
        let (moon, _) = await space("Moon Card", preset: 6, pages: 0)
        defer {
            manager.selectSpace(home)
            [empty, paged, other, ember, moon].forEach { manager.deleteSpace($0) }
        }

        manager.selectSpace(empty)
        await settle { EmptyCardProbe.shown && announced() }
        record(
            "empty card: a space with no pages shows a faint card where its page would be, read as \"No pages open\"",
            EmptyCardProbe.shown && announced(), "shown \(EmptyCardProbe.shown), label \(announced())")

        // the mark in the hue of the space's most colourful stop on two spaces, grey on a grey one,
        // whichever icon colour is set
        let defaults = UserDefaults.standard, hadIcon = defaults.string(forKey: AppIconChoice.storageKey)
        func hue(_ c: RGBA?) -> Double { c.map { Double(NSColor($0.color).usingColorSpace(.sRGB)?.hueComponent ?? -1) } ?? -1 }
        func near(_ a: Double, _ b: Double) -> Bool { min(abs(a - b), 1 - abs(a - b)) < 0.05 }
        var hues: [String] = []
        var tracks = true
        func chroma(_ c: RGBA) -> Double { max(c.r, c.g, c.b) - min(c.r, c.g, c.b) }
        for target in [empty, ember, moon] {
            manager.selectSpace(target)
            let want = target.appearance.paletteColors.max { chroma($0) < chroma($1) }.map { hue($0) } ?? -1
            for icon in [AppIconChoice.nebula, .io] {
                defaults.set(icon.rawValue, forKey: AppIconChoice.storageKey)
                try? await Task.sleep(for: .milliseconds(600))
                let base = EmptyCardProbe.markBase, got = hue(base)
                let grey = target === moon
                tracks = tracks && EmptyCardProbe.shown && (grey ? base.map { chroma($0) < 0.03 } == true : near(got, want))
                hues.append("\(target.name) \(icon.rawValue): \(grey ? "chroma \(base.map { chroma($0) } ?? -1)" : "\(Int(got * 360))° for \(Int(want * 360))°")")
            }
        }
        if let hadIcon { defaults.set(hadIcon, forKey: AppIconChoice.storageKey) } else { defaults.removeObject(forKey: AppIconChoice.storageKey) }
        record(
            "empty card: the mark takes the space's colour on two spaces and grey on a grey one, whatever the icon colour",
            tracks, hues.joined(separator: "; "))

        manager.selectSpace(paged)
        await settle { !EmptyCardProbe.shown }
        let shows = EmptyCardProbe.shows
        for _ in 0..<4 {
            manager.selectSpace(other)
            try? await Task.sleep(for: .milliseconds(700))
            manager.selectSpace(paged)
            try? await Task.sleep(for: .milliseconds(700))
        }
        for tab in pages + pages {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .milliseconds(300))
        }
        record(
            "empty card: a space with a page never shows it, across 8 space switches and 4 tab picks",
            EmptyCardProbe.shows == shows && !EmptyCardProbe.shown && !announced(), "shown \(EmptyCardProbe.shows - shows) times")

        // the last page closed with the next opened in the same turn
        manager.selectSpace(other)
        try? await Task.sleep(for: .milliseconds(700))
        let before = EmptyCardProbe.shows
        manager.close(others[0])
        let next = manager.newTab(url: nil, select: true, in: other)
        await load(next, html: "<html><title>Next</title><body>next</body></html>")
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "empty card: closing a space's last page as the next one opens never shows it",
            EmptyCardProbe.shows == before && !EmptyCardProbe.shown, "shown \(EmptyCardProbe.shows - before) times")
    }

    /// the visible window whose card reads "No pages open"
    private static func emptyCardWindow() -> NSWindow? {
        func labelled(_ element: NSObject, depth: Int = 0) -> Bool {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == "No pages open" { return true }
            guard depth < 60 else { return false }
            return (ax("accessibilityChildren") as? [Any] ?? []).contains { ($0 as? NSObject).map { labelled($0, depth: depth + 1) } ?? false }
        }
        return NSApp.windows.first { $0.isVisible && $0.contentView.map { labelled($0) } == true }
    }

    /// shots for Fin through shotd: the empty card on two space colours and a grey one, in Light and Dark,
    /// with an icon colour set that none of them shares
    static func testEmptyCardShots(manager: TabManager) async {
        let home = manager.currentSpace, hadAppearance = NSApp.appearance
        let requests = URL.homeDirectory.appending(path: ".cache/artemis/orch/shotreq")
        let out = URL.homeDirectory.appending(path: ".cache/artemis/discord-shots/emptycard")
        var missed: [String] = []
        let defaults = UserDefaults.standard, hadIcon = defaults.string(forKey: AppIconChoice.storageKey)
        defaults.set(AppIconChoice.nebula.rawValue, forKey: AppIconChoice.storageKey)
        for preset in [1, 3, 6] {
            let space = manager.createSpace(
                name: "Empty \(preset)", icon: "square.dashed", appearance: SpacePreset.all[preset].appearance, profileID: home.profileID)
            space.tabs.forEach { manager.close($0) }
            manager.selectSpace(space)
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                // a new space opens the bar; the shot is of what it leaves
                manager.isCommandBarVisible = false
                await settle { EmptyCardProbe.shown && emptyCardWindow() != nil }
                guard let window = emptyCardWindow() else {
                    missed.append("\(preset) \(dark) no window"); continue
                }
                let level = window.level
                window.level = .floating
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1.5))
                let rect = window.frame, top = NSScreen.screens[0].frame.maxY - rect.maxY
                let name = "space\(preset)-\(dark ? "dark" : "light")"
                let shot = out.appending(path: "\(name).png"), request = requests.appending(path: "emptycard-\(name)")
                try? "\(Int(rect.minX)),\(Int(top)),\(Int(rect.width)),\(Int(rect.height)) \(shot.path)".write(to: request, atomically: true, encoding: .utf8)
                let done = URL(fileURLWithPath: request.path + ".done"), failed = URL(fileURLWithPath: request.path + ".err")
                await settle(.seconds(20)) { FileManager.default.fileExists(atPath: done.path) || FileManager.default.fileExists(atPath: failed.path) }
                if !FileManager.default.fileExists(atPath: done.path) {
                    missed.append("\(name) \((try? String(contentsOf: failed, encoding: .utf8)) ?? "no answer")")
                }
                try? FileManager.default.removeItem(at: done)
                try? FileManager.default.removeItem(at: failed)
                window.level = level
            }
            manager.selectSpace(home)
            manager.deleteSpace(space)
        }
        NSApp.appearance = hadAppearance
        if let hadIcon { defaults.set(hadIcon, forKey: AppIconChoice.storageKey) } else { defaults.removeObject(forKey: AppIconChoice.storageKey) }
        record("empty card shots: six through shotd", missed.isEmpty, missed.joined(separator: "; "))
    }
}
#endif
