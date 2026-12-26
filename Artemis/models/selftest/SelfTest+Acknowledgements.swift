// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    private static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
    }

    /// About's Acknowledgements: the row opens a sheet in Settings, not a web page, with each contributor,
    /// and Settings search finds it by a contributor's login
    static func testAcknowledgements() async {
        let people = Contributor.all
        let text = people.flatMap { [$0.name, $0.login] + $0.work.map(\.what) }
        record(
            "acknowledgements: the bundled contributors load, most commits first, each with work and no email address",
            !people.isEmpty && people.map(\.commits) == people.map(\.commits).sorted(by: >)
                && people.allSatisfy { !$0.work.isEmpty } && !text.contains { $0.contains("@") },
            people.map { "\($0.login) \($0.commits)" }.joined(separator: ", "))
        let used = Acknowledgement.all
        record(
            "acknowledgements: the bundled open source list loads, built in and downloaded, each with a licence, a use and an https link",
            used.contains(where: \.downloaded) && used.contains { !$0.downloaded }
                && used.allSatisfy { !$0.licence.isEmpty && !$0.use.isEmpty && $0.link.scheme == "https" },
            "\(used.count) entries")
        guard let manager = ExtensionManager.shared.tabManager, let first = people.first else {
            return record("acknowledgements: a contributor to show", false)
        }
        record(
            "acknowledgements: Settings search finds them by a contributor's login",
            SettingID.acknowledgements.entry.keywords.contains(first.login), first.login)

        var settings: NSWindow? { settingsWindow }
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        let tabsBefore = manager.allTabs.count
        defer {
            settings?.attachedSheet.map { settings?.endSheet($0) }
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settings?.close()
        }
        SettingsSpotlight.shared.reveal(.acknowledgements)
        let pressed = await tapLabelled("Show Acknowledgements", in: settings)
        await settle(.seconds(5)) { settings?.attachedSheet != nil }
        let sheet = settings?.attachedSheet
        record(
            "acknowledgements: the row opens a sheet in Settings with each contributor, not a web page",
            pressed && sheet != nil && labelled(first.name, in: sheet) != nil && manager.allTabs.count == tabsBefore,
            "pressed \(pressed), sheet \(sheet != nil), new tabs \(manager.allTabs.count - tabsBefore)")
        guard let sheet else { return }
        _ = await tapLabelled(first.name, in: sheet)
        await settle(.seconds(5)) { sheet.attachedSheet != nil }
        let detail = sheet.attachedSheet
        let opened = detail != nil && labelled("Done", in: detail) != nil
        _ = await tapLabelled("Done", in: detail)
        await settle(.seconds(5)) { sheet.attachedSheet == nil }
        record(
            "acknowledgements: a contributor opens a sheet of what they did, and Done goes back to the list",
            opened && sheet.attachedSheet == nil && settings?.attachedSheet === sheet,
            "opened \(opened), still up \(sheet.attachedSheet != nil)")
        _ = await tapLabelled("Done", in: sheet)
        await settle { settings?.attachedSheet == nil }
    }

    /// `acknowledgementsshots`: the About row, the sheet at its top and its end, and a contributor, light and dark
    static func stageAcknowledgementsShots() async {
        guard let first = Contributor.all.first else { return record("acknowledgements shots: a contributor to show", false) }

        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "acknowledgementsshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        var settings: NSWindow? { settingsWindow }
        let paneBefore = UserDefaults.standard.string(forKey: SettingsView.paneKey)
        defer {
            NSApp.appearance = nil
            settings?.attachedSheet.map { settings?.endSheet($0) }
            UserDefaults.standard.set(paneBefore, forKey: SettingsView.paneKey)
            settings?.close()
        }
        var missed: [String] = []
        func shot(_ window: NSWindow?, _ name: String) async {
            try? await Task.sleep(for: .seconds(1))
            let image = window.flatMap { createImage?(.null, 1 << 3, CGWindowID($0.windowNumber), 1 | 1 << 3)?.takeRetainedValue() }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil { missed.append(name) }
        }
        func scrollView(in view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            return view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await yieldScreen(emit)
            SettingsSpotlight.shared.reveal(.acknowledgements)
            await settle(.seconds(10)) { settings?.title == SettingsPane.about.rawValue && labelled("Show Acknowledgements", in: settings) != nil }
            settings?.makeKeyAndOrderFront(nil)
            await shot(settings, "about-\(look)")
            _ = await tapLabelled("Show Acknowledgements", in: settings)
            await settle(.seconds(5)) { settings?.attachedSheet != nil }
            let sheet = settings?.attachedSheet
            await shot(sheet, "sheet-\(look)")
            if let scroll = scrollView(in: sheet?.contentView), let document = scroll.documentView {
                let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            await shot(sheet, "sheet-end-\(look)")
            _ = await tapLabelled(first.name, in: sheet)
            await settle(.seconds(5)) { sheet?.attachedSheet != nil }
            await shot(sheet?.attachedSheet, "person-\(look)")
            _ = await tapLabelled("Done", in: sheet?.attachedSheet)
            await settle { sheet?.attachedSheet == nil }
            _ = await tapLabelled("Done", in: sheet)
            await settle { settings?.attachedSheet == nil }
        }
        record("acknowledgements shots: the row, the sheet and a contributor are imaged, light and dark", missed.isEmpty, "missed \(missed)")
    }
}
#endif
