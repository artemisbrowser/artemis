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
    /// `designshots`: every listed Settings pane imaged from the real window, a picture per screenful, Light then
    /// Dark, into `ARTEMIS_BENCH_DIR/designshots`
    static func stageDesignShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "designshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let defaults = UserDefaults.standard, before = defaults.object(forKey: SettingsView.paneKey)
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        SettingsView.open(.general)
        await settle(.seconds(10)) { settings() != nil }
        guard let window = settings() else { return record("design shots: the Settings window opens", false) }
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        var written = 0, missed: [String] = []
        func shoot(_ window: NSWindow, _ name: String) {
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: name))) != nil { written += 1 } else { missed.append(name) }
        }
        if let main = mainWindow() {
            let rim = defaults.object(forKey: WindowChrome.edgeInsetKey)
            let page = manager.newTab(url: URL(string: "https://example.com/"), select: true)
            _ = await loadRemote(page, "https://example.com/")
            defer { manager.close(page) }
            for inset in [0.0, 8, 16] {
                defaults.set(inset, forKey: WindowChrome.edgeInsetKey)
                defaults.set(SettingsPane.appearance.rawValue, forKey: SettingsView.paneKey)
                try? await Task.sleep(for: .seconds(1))
                shoot(main, "Edge-\(Int(inset))-window.png")
                shoot(window, "Edge-\(Int(inset))-settings.png")
            }
            defaults.set(rim, forKey: WindowChrome.edgeInsetKey)
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for pane in SettingsPane.allCases where pane.isListed {
                defaults.set(pane.rawValue, forKey: SettingsView.paneKey)
                await yieldScreen(emit)
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1))
                // the page's scroll view is the widest: the sidebar's is 240 pt
                let scroll = window.contentView.map(scrollViews)?.max { $0.frame.width < $1.frame.width }
                let top = scroll?.contentView.bounds.minY ?? 0, tall = scroll?.contentView.bounds.height ?? 0
                let step = max(tall - (scroll?.contentInsets.top ?? 0) - 60, 100)
                let last = max((scroll?.documentView?.frame.height ?? 0) - tall, top)
                for index in 0..<min(6, Int(((last - top) / step).rounded(.up)) + 1) {
                    if let scroll, index > 0 {
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(top + Double(index) * step, last)))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    let name = "\(pane.rawValue.replacingOccurrences(of: " ", with: "-"))-\(index)-\(dark ? "dark" : "light").png"
                    shoot(window, name)
                }
            }
            // Settings' three search fields are one look: the sidebar's and a page's, each focused
            defaults.set(SettingsPane.shortcuts.rawValue, forKey: SettingsView.paneKey)
            try? await Task.sleep(for: .seconds(1))
            func fields(_ view: NSView) -> [NSSearchField] { ((view as? NSSearchField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
            for field in (window.contentView?.superview).map(fields) ?? [] {
                // a page's field takes focus from a click only
                let at = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let click = NSEvent.mouseEvent(
                        with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    { window.sendEvent(click) }
                }
                try? await Task.sleep(for: .milliseconds(600))
                shoot(window, "Search-focused-\(at.x < 240 ? "sidebar" : "page")-\(dark ? "dark" : "light").png")
            }
            window.makeFirstResponder(nil)
            var style = BoostStyle()
            style.tintColour = "#3366CC"
            style.brightness = 1.2
            let pane = NSHostingView(
                rootView: BoostStylePane(boost: Boost(host: "designshots.test", style: style)) { _, _ in }
                    .environment(manager).environment(TooltipState()).padding(12).frame(width: 320)
                    .environment(\.chromeInk, dark ? .white : .black))
            let panel = NSWindow(
                contentRect: NSRect(origin: .zero, size: pane.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            panel.appearance = NSApp.appearance
            panel.contentView = pane
            panel.setFrameOrigin(window.frame.origin)
            panel.orderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            shoot(panel, "Boost-Style-\(dark ? "dark" : "light").png")
            panel.orderOut(nil)

            let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            let profile = { (name: String) in
                ImportedProfile(
                    id: UUID(), key: name, name: name, isDefault: name == "Personal", folder: tmp, history: .chromium(tmp),
                    cookies: [.chromium(tmp)], logins: .chromium([tmp]), historyCount: 1200, cookieCount: 340, loginCount: 12)
            }
            let browsers = [
                ImportedBrowser(name: "Shots One", bundleID: "designshots.one", family: .chromium, root: tmp, profiles: [profile("Personal"), profile("Work")]),
                ImportedBrowser(name: "Shots Two", bundleID: "designshots.two", family: .chromium, root: tmp, profiles: [profile("Personal")]),
            ]
            let importing = ImportModel(browsers: browsers)
            importing.choose(browsers[0])
            let imported = ImportModel(browsers: browsers)
            imported.phase = .done([.ok("1,200 history items"), .ok("340 cookies")])
            let writing = FeedbackDraft(page: URL(string: "https://designshots.test/page"), isPrivate: false)
            writing.message = "The sidebar flickers when I switch spaces."
            let sent = FeedbackDraft(page: nil, isPrivate: false)
            sent.phase = .done("Thanks", issue: URL(string: "https://designshots.test/issue/1"))
            let feed = LiveFolderDraft(page: URL(string: "https://designshots.test/blog"))
            feed.kind = .feed
            feed.found = ["Posts", "Comments"].map { .init(url: URL(string: "https://designshots.test/\($0).xml")!, title: $0) }
            feed.chosen = feed.found?.first?.url
            let sheets: [(String, AnyView)] = [
                ("Import-choosing", AnyView(ImportSheet(model: importing))), ("Import-done", AnyView(ImportSheet(model: imported))),
                ("Feedback-writing", AnyView(FeedbackSheet(draft: writing))), ("Feedback-sent", AnyView(FeedbackSheet(draft: sent))),
                ("LiveFolder-github", AnyView(LiveFolderSheet(draft: LiveFolderDraft()))), ("LiveFolder-feed", AnyView(LiveFolderSheet(draft: feed))),
                ("HomeIconCard", AnyView(HomeIconCard(manager: manager))), ("AddonOfferCard", AnyView(AddonOfferCard(manager: manager, id: .boosts))),
                ("GiftCard", AnyView(GiftCard(manager: manager))), ("ActiveCountCard", AnyView(ActiveCountCard(manager: manager))),
                ("Switchers", AnyView(VStack(alignment: .leading, spacing: 12) {
                    GlassSegments(title: "Section", selection: .constant(0), options: [(0, "Tabs"), (1, "Split View")], width: nil, height: 36)
                    GlassSegments(title: "Size", selection: .constant(0), options: [(0, "Large"), (1, "Compact")], width: nil)
                    GlassSegments(title: "Format", selection: .constant(0), options: [(0, "PNG"), (1, "JPEG"), (2, "HEIC")], width: nil)
                    GlassSegments(title: "Scale", selection: .constant(0), options: [(0, "Retina"), (1, "1×")], width: nil)
                    GlassSegments(title: "Theme", selection: .constant(0), options: [(0, "System"), (1, "Light"), (2, "Dark")], width: nil)
                }.frame(width: 300, alignment: .leading))),
            ]
            for (name, sheet) in sheets {
                let host = NSHostingView(
                    rootView: sheet.environment(manager).environment(TooltipState()).padding(24)
                        .environment(\.chromeInk, dark ? .white : .black))
                let stand = NSWindow(
                    contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
                stand.appearance = NSApp.appearance
                stand.contentView = host
                stand.setFrameOrigin(window.frame.origin)
                // an inactive window draws its buttons dimmed
                NSApp.activate(ignoringOtherApps: true)
                stand.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1))
                shoot(stand, "Sheet-\(name)-\(dark ? "dark" : "light").png")
                stand.orderOut(nil)
            }
            QuickLaunch.toggle()
            try? await Task.sleep(for: .seconds(1))
            if let launcher = QuickLaunch.panel, launcher.isVisible {
                shoot(launcher, "QuickLaunch-\(dark ? "dark" : "light").png")
            }
            QuickLaunch.toggle()
        }
        record("design shots: every Settings pane, the Boost Style pane and the sheets image in Light and Dark", missed.isEmpty && written > 0, "\(written) written, missed \(missed)")
        NSApp.appearance = nil
        defaults.set(before, forKey: SettingsView.paneKey)
        window.performClose(nil)
    }
}
#endif
