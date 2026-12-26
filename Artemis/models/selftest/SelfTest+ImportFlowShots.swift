// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// `importflowshots`: the import sheet in every state it reaches, Light then Dark, into
    /// `ARTEMIS_BENCH_DIR/importflowshots`. Every browser is made up; nothing on disk is read.
    static func stageImportFlowShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "importflowshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        var written = 0, missed: [String] = []
        func shoot(_ target: NSWindow, _ name: String) {
            let image = createImage?(.null, 1 << 3, CGWindowID(target.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: "\(name).png"))) != nil { written += 1 } else { missed.append(name) }
        }

        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        func tabs(_ n: Int) -> [ImportedItem] {
            (0..<n).map { .tab(ImportedTab(url: "https://importflowshots.example/\($0)", title: "Page \($0)")) }
        }
        func space(_ name: String, _ n: Int) -> ImportedSpace {
            ImportedSpace(
                id: UUID(), name: name, pinned: [.folder(name: "Reading", expanded: false, tabs(3))] + tabs(2), today: tabs(n))
        }
        func profile(
            _ name: String, isDefault: Bool = false, spaces: [ImportedSpace] = [], logins: LoginSource? = .chromium([tmp]),
            locked: Set<Locked> = [], history: Int = 1200, cookies: Int = 340
        ) -> ImportedProfile {
            ImportedProfile(
                id: UUID(), key: name, name: name, isDefault: isDefault, folder: tmp, spaces: spaces,
                favourites: spaces.isEmpty ? [] : [ImportedTab(url: "https://importflowshots.example/fav")],
                bookmarks: spaces.isEmpty ? [] : [.folder(name: "Bookmarks Bar", expanded: false, tabs(18))],
                history: history > 0 ? .chromium(tmp) : nil, cookies: cookies > 0 ? [.chromium(tmp)] : [], logins: logins,
                historyCount: history, cookieCount: cookies, loginCount: logins == nil ? 0 : 12, locked: locked)
        }
        func browser(
            _ name: String, _ bundleID: String, _ family: Family, _ profiles: [ImportedProfile], wall: Wall? = nil
        ) -> ImportedBrowser {
            ImportedBrowser(name: name, bundleID: bundleID, family: family, root: tmp, profiles: profiles, wall: wall)
        }
        func chosen(_ browsers: [ImportedBrowser], _ change: (ImportModel) -> Void = { _ in }) -> ImportModel {
            let model = ImportModel(browsers: browsers)
            if let first = browsers.first { model.choose(first) }
            change(model)
            return model
        }

        let chrome = browser(
            "Chrome", "com.google.Chrome", .chromium,
            [profile("Personal", isDefault: true, spaces: [space("Personal", 41)]), profile("Work", spaces: [space("Work", 12)])])
        let one = browser("Brave", "com.brave.Browser", .chromium, [profile("Brave", isDefault: true, spaces: [space("Brave", 9)])])
        let arc = browser(
            "Arc", "company.thebrowser.Browser", .arc,
            [
                profile(
                    "Default", isDefault: true, spaces: [space("Home", 30), space("Uni", 22), space("Side Projects", 14)],
                    history: 96_000, cookies: 20_418)
            ])
        let chromiums: [(String, String)] = [
            ("Chrome", "com.google.Chrome"), ("Chrome Canary", "com.google.Chrome.canary"), ("Brave", "com.brave.Browser"),
            ("Edge", "com.microsoft.edgemac"), ("Vivaldi", "com.vivaldi.Vivaldi"), ("Opera", "com.operasoftware.Opera"),
            ("Opera GX", "com.operasoftware.OperaGX"), ("Dia", "company.thebrowser.dia"), ("Comet", "ai.perplexity.comet"),
            ("Helium", "net.imput.helium"), ("SomeVendor", "SomeVendor/Browser/User Data"),
        ]
        let firefox = browser(
            "Firefox", "org.mozilla.firefox", .gecko,
            [
                profile(
                    "default-release", isDefault: true, spaces: [space("Firefox", 7)],
                    logins: .csvOnly(hint: "In Firefox, open Passwords, then Export Passwords."))
            ])
        let safari = browser("Safari", "com.apple.Safari", .safari, [], wall: .fullDiskAccess)
        let orion = browser(
            "Orion", "com.kagi.kagimacOS", .orion, [profile("Orion", isDefault: true, spaces: [space("Orion", 3)], logins: nil)])
        var many: [ImportedBrowser] = [arc]
        for (name, id) in chromiums {
            many.append(browser(name, id, .chromium, [profile("Default", isDefault: true, spaces: [space(name, 5)]), profile("Work")]))
        }
        many += [firefox, safari, orion]
        let eight = browser(
            "Chrome", "com.google.Chrome", .chromium,
            ["Personal", "Work", "University of Somewhere Long Name", "Client A", "Client B", "Testing", "Family", "Guest-ish"]
                .enumerated().map { profile($1, isDefault: $0 == 0, spaces: [space($1, 4 + $0)]) })
        let dia = browser("Dia", "company.thebrowser.dia", .dia, [profile("Default", isDefault: true, locked: [.spaces, .favourites])])
        let hollow = browser("Chromium", "org.chromium.Chromium", .chromium, [profile("Default", isDefault: true, logins: nil, history: 0, cookies: 0)])

        let states: [(String, ImportModel)] = [
            ("01-empty", chosen([])),
            ("02-one-browser", chosen([one])),
            ("03-two-profiles", chosen([chrome])),
            ("04-fifteen-browsers", chosen(many)),
            ("05-eight-profiles", chosen([eight])),
            ("06-passwords-ticked", chosen([chrome]) { $0.selection.insert(.passwords) }),
            ("07-nothing-ticked", chosen([chrome]) { $0.selection = [] }),
            ("08-firefox-password-file", chosen([firefox])),
            ("09-sealed", chosen([dia])),
            ("10-nothing-to-import", chosen([hollow])),
            ("11-wall-full-disk-access", chosen([safari])),
            ("16-working-keychain", chosen([chrome]) { $0.phase = .working("Waiting for the keychain…") }),
            ("17-working-cookies", chosen(many) {
                $0.landed = [.ok("Work and Home are new profiles")]
                $0.phase = .working("Cookies… 3,000 of 20,418")
            }),
            ("18-done", chosen([chrome]) {
                $0.phase = .done([
                    .ok("340 cookies, so you stay signed in"), .ok("Kept 12 cookies you already had here"),
                    .note("Sites that sign you out when a browser quits will ask again after Artemis quits"),
                    .ok("2 spaces, 63 tabs"), .ok("36 bookmarks in a folder"),
                    .ok("2 favourites"), .ok("2,400 pages of history"),
                    .ok("24 passwords into Artemis Passwords (3 already there or unusable)"),
                ])
            }),
            ("19-done-again", chosen([chrome]) {
                $0.phase = .done([
                    .ok("340 cookies, so you stay signed in"), .ok("Its spaces were already here"),
                    .ok("Its bookmarks were already here"), .ok("History was already here"),
                ])
            }),
            ("20-done-partial", chosen([dia]) {
                $0.phase = .done([
                    .warning("None of Dia's cookies were still usable"),
                    .warning("Some of Dia's tabs couldn't be opened and stayed behind"),
                    .failed("Dia's history couldn't be read"), .failed("No passwords came in"),
                    .warning("Dia kept the cookies and history of profiles with no spaces: Work, Testing"),
                ])
            }),
            ("21-refused-key", chosen([chrome]) { $0.phase = .refused }),
            ("23-done-stopped", chosen([chrome]) {
                $0.phase = .done([.ok("3,000 cookies, so you stay signed in"), .warning("Stopped before 17,418 other cookies")])
            }),
            ("22-done-without-key", chosen([chrome]) {
                $0.phase = .done([
                    .warning("Without Chrome's key, its sign-ins and passwords stayed behind"), .ok("2 spaces, 63 tabs"),
                    .failed("Chrome's cookies couldn't be read. Quit Chrome and import again to bring them."),
                    .ok("2,400 pages of history"),
                ])
            }),
        ]

        let main = mainWindow()
        for dark in [false, true] {
            let tone = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (name, model) in states {
                let host = NSHostingView(
                    rootView: ImportSheet(model: model).environment(manager).environment(TooltipState()).padding(24)
                        .environment(\.chromeInk, dark ? .white : .black))
                let stand = NSWindow(
                    contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
                stand.appearance = NSApp.appearance
                stand.contentView = host
                if let main { stand.setFrameOrigin(main.frame.origin) }
                NSApp.activate(ignoringOtherApps: true)
                stand.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(700))
                shoot(stand, "\(name)-\(tone)")
                stand.orderOut(nil)
            }
            if let main {
                manager.importer = chosen([chrome])
                try? await Task.sleep(for: .seconds(1))
                shoot(main, "30-in-window-choosing-\(tone)")
                manager.importer?.phase = .working("Spaces and tabs…")
                try? await Task.sleep(for: .milliseconds(600))
                shoot(main, "31-in-window-working-\(tone)")
                manager.importer = nil
            }
            SettingsView.open(.general)
            let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
            await settle(.seconds(10)) { settings() != nil }
            if let window = settings() {
                try? await Task.sleep(for: .seconds(1))
                shoot(window, "40-settings-general-\(tone)")
                window.performClose(nil)
            }
        }
        NSApp.appearance = nil
        record("import flow shots: every state images in Light and Dark", missed.isEmpty && written > 0, "\(written) written, missed \(missed)")
    }
}
#endif
