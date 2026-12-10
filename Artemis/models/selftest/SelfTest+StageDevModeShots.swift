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
    /// `devmodeshots`: the developer bar on a local page, each scene imaged from the lab's own window into
    /// `ARTEMIS_BENCH_DIR/devmodeshots`
    static func stageDevModeShots(manager: TabManager) async {
        let files = FileManager.default
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "devmodeshots")
        try? files.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        func page(_ script: String) -> String {
            """
            <html><head><meta name="viewport" content="width=device-width"><style>
            body{margin:0;font:16px -apple-system;background:#fbfaf7;color:#1c1b19}
            header{padding:20px 32px;border-bottom:1px solid #e6e2d9;font-weight:600}
            main{max-width:720px;margin:48px auto;padding:0 32px}h1{font-size:40px;margin:0 0 12px}
            p{line-height:1.5;color:#55514a}.row{display:flex;gap:16px;flex-wrap:wrap;margin-top:28px}
            @media (max-width: 480px){h1{font-size:28px}}@media (min-width: 768px){main{margin-top:56px}}@media (min-width: 1200px){main{max-width:860px}}
            .tile{flex:1 1 180px;height:120px;border-radius:14px;background:#efe9dc}
            @media (prefers-color-scheme: dark){body{background:#17161a;color:#f1efe9}header{border-color:#2c2a31}p{color:#a9a59c}.tile{background:#26242b}}
            </style></head><body><header>Pantry</header><main><h1>Winter stock</h1>
            <p>Forty jars counted on Sunday. The shelf by the door still needs labels.</p>
            <div class="row"><div class="tile"></div><div class="tile"></div><div class="tile"></div></div></main>
            <script>\(script)</script></body></html>
            """
        }
        guard let window = BrowserWindows.shared.window(of: manager),
            let noisy = serveLoopback(page("console.error('Failed to fetch /api/jars'); console.error('Failed to fetch /api/jars'); console.warn('Label is missing a key')")),
            let clean = serveLoopback(page(""))
        else { return record("devmode shots: a window and two pages", false) }
        let tabs = [noisy, clean].map { manager.newTab(url: URL(string: "http://127.0.0.1:\($0.port)/pantry/stock?week=49")!, select: false) }
        let (before, frame) = (manager.selectedTabID, window.frame)
        defer {
            for served in [noisy, clean] { close(served.socket) }
            for tab in tabs { manager.close(tab) }
            manager.selectedTabID = before
            window.setFrame(frame, display: true)
        }
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 600).rounded(), y: (area.midY - 380).rounded(), width: 1200, height: 760), display: true)
        manager.isCommandBarVisible = false
        func shot(_ name: String, _ tab: BrowserTab, viewport: CGSize? = nil, dark: Bool? = nil, toast: Bool = false, hover: Bool? = nil) async {
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
            // with no toolbar row the bar floats over the card, and only the pointer brings it
            tab.devBarHover = hover ?? !BrowserToolbar.isShown
            (tab.devViewport, tab.devDark) = (viewport, dark)
            await settle(.seconds(8)) { !tab.isLoading && tab.isDevPage }
            if toast { tab.devToast = tab.devLog.last(where: \.isError) }
            try? await Task.sleep(for: .seconds(2))
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let wrote = (try? png?.write(to: out.appending(path: "\(name).png"))) != nil
            record("devmode shots: \(name)", wrote && tab.isDevPage, "\(image?.width ?? 0) px wide")
        }
        await shot("bar-error-toast", tabs[0], toast: true)
        tabs[0].devToast = nil
        await shot("bar-clean", tabs[1])
        await shot("bar-hidden", tabs[1], hover: false)
        await shot("marker-dark", tabs[1])
        await shot("viewport-phone", tabs[0], viewport: CGSize(width: 390, height: 844))
        await shot("viewport-tablet-landscape", tabs[1], viewport: CGSize(width: 1180, height: 820))
        await shot("viewport-desktop-dark", tabs[0], viewport: CGSize(width: 1920, height: 1080), dark: true)
        // a popover is its own window: image that
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func elements(_ e: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            return [e] + (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func key(_ code: UInt16, _ characters: String, to target: NSWindow) {
            target.makeKey()
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: target.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code
            ).map(NSApp.sendEvent)
        }
        /// what Tab reaches in `target`, by label, until it comes round
        func tabStops(in target: NSWindow) async -> [String] {
            var stops: [String] = []
            for _ in 0..<24 {
                key(48, "\t", to: target)
                try? await Task.sleep(for: .milliseconds(120))
                let focused = target.contentView.map { elements($0) }?.first { ax($0, "isAccessibilityFocused") as? Bool == true }
                let name = focused.map { ax($0, "accessibilityLabel") as? String ?? "\(type(of: $0))" }
                    ?? target.firstResponder.map { "\(type(of: $0))" } ?? "none"
                if stops.first == name, stops.count > 1 { break }
                if stops.last != name { stops.append(name) }
            }
            return stops
        }
        await shot("bar-errors", tabs[0])
        let spoken = Dictionary(
            (window.contentView.map { elements($0) } ?? []).compactMap { e in
                (ax(e, "accessibilityLabel") as? String).map { ($0, ax(e, "accessibilityValue") as? String ?? "") }
            }, uniquingKeysWith: { first, _ in first })
        let named = ["Network", "Inspect Element", "Capture Element or Area", "Viewport", "Appearance", "Open on Phone", "Reload Options", "Site settings"]
        record(
            "devmode shots: VoiceOver has a name for every row item, and the count reads as words",
            spoken["Console"] == "2 errors, 1 warning" && named.allSatisfy { spoken[$0] != nil },
            "Console: \(spoken["Console"] ?? "missing"); missing \(named.filter { spoken[$0] == nil })")
        func item(_ title: String, in menu: NSMenu?) -> NSMenuItem? {
            guard let menu else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.lazy.compactMap { $0.title == title ? $0 : item(title, in: $0.submenu) }.first
        }
        let menuItem = item("Toggle Developer Mode for This Site", in: NSApp.mainMenu)
        record(
            "devmode shots: the View menu turns developer mode off for the site",
            menuItem?.menu?.title == "View" && menuItem?.isEnabled == true,
            "in \(menuItem?.menu?.title ?? "no menu"), enabled \(menuItem?.isEnabled == true)")
        let openers: [(String, Double, () -> Void)] = [
            ("viewport", 300, { tabs[0].devOpen = .size }), ("appearance", 40, { tabs[0].devOpen = .scheme }),
            ("phone", 60, { tabs[0].devOpen = .phone }), ("console", 80, { tabs[0].devOpen = .console }),
            ("site-settings", 120, {
                _ = window.contentView.map { elements($0) }?.first { ax($0, "accessibilityLabel") as? String == "Site settings" }?
                    .perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
            }),
        ]
        func popovers(_ suffix: String) async {
          for (name, minHeight, open) in openers {
            let before = Set(NSApp.windows.map(\.windowNumber))
            open()
            await settle(.seconds(5)) { NSApp.windows.contains { !before.contains($0.windowNumber) && $0.isVisible } }
            try? await Task.sleep(for: .seconds(1))
            let popover = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }
            if name == "site-settings", let popover {
                // the Developer Mode row sits in the Site Settings subpage
                let link = popover.contentView.map { elements($0) }?.first {
                    (ax($0, "accessibilityLabel") as? String)?.contains("Site Settings") == true
                }
                link?.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                await settle(.seconds(5)) {
                    (popover.contentView.map { elements($0) }?.compactMap { ax($0, "accessibilityLabel") as? String } ?? [])
                        .contains("Developer Mode")
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            // a popover imaged alone has nothing behind its glass: the window server composites it over its own window
            typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
            let image = popover.flatMap { popover -> CGImage? in
                var ids: [UnsafeRawPointer?] = [popover.windowNumber, window.windowNumber].map { UnsafeRawPointer(bitPattern: $0) }
                guard let list = CFArrayCreate(nil, &ids, ids.count, nil), let top = NSScreen.screens.first?.frame.maxY,
                    let create = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray")
                else { return nil }
                let frame = popover.frame
                return unsafeBitCast(create, to: CreateFromArray.self)(
                    CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height), list, 1 << 3)?.takeRetainedValue()
            }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let wrote = (try? png?.write(to: out.appending(path: "popover-\(name)\(suffix).png"))) != nil
            let size = popover?.frame.size ?? .zero
            let stops = popover == nil ? [] : await tabStops(in: popover!)
            let labels = popover?.contentView.map { elements($0) }?.compactMap { ax($0, "accessibilityLabel") as? String } ?? []
            if let popover { key(53, "\u{1b}", to: popover) }
            await settle(.seconds(5)) { tabs[0].devOpen == nil && popover?.isVisible != true }
            let escaped = tabs[0].devOpen == nil
            tabs[0].devOpen = nil
            await settle(.seconds(5)) { popover?.isVisible != true }
            record(
                "devmode shots: the \(name)\(suffix) popover opens, Tab reaches its controls and Escape closes it",
                wrote && size.height >= minHeight && size.width >= 180 && escaped && popover?.isVisible != true && !stops.isEmpty
                    && (name != "site-settings" || labels.contains("Developer Mode")),
                "\(size), escaped \(escaped), stops \(stops)")
          }
        }
        await popovers("")
        do {
            let log = tabs[0].devLog, before = Set(NSApp.windows.map(\.windowNumber))
            let quiet = await mainTurns(5)
            _ = try? await tabs[0].webView.evaluateJavaScript(floodSource)
            let shut = await mainTurns(5)
            tabs[0].devOpen = .console
            await settle(.seconds(5)) { NSApp.windows.contains { !before.contains($0.windowNumber) && $0.isVisible } }
            let open = await mainTurns(8)
            let panel = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }
            let rows = panel?.contentView.map { elements($0) }?.filter { e in
                ["accessibilityLabel", "accessibilityValue"].contains { (ax(e, $0) as? String)?.hasPrefix("flood ") == true }
            }.count ?? 0
            tabs[0].devOpen = nil
            await settle(.seconds(5)) { panel?.isVisible != true }
            _ = try? await tabs[0].webView.evaluateJavaScript("clearInterval(window.flood); 0")
            try? await Task.sleep(for: .milliseconds(600))
            tabs[0].devLog = log
            record(
                "devmode shots: with the console panel on screen, 10,000 lines a second cost the window's turns under 12 ms more than with it shut",
                panel != nil && rows > 0 && open.steady <= shut.steady + 12,
                "longest turn, calmest second / worst second: quiet \(quiet.steady) / \(quiet.worst) ms; flooded, panel open \(open.steady) / \(open.worst) ms; "
                    + "flooded, panel shut \(shut.steady) / \(shut.worst) ms; panel \(panel?.frame.size ?? .zero), \(rows) flood rows drawn")
        }
        // Increase Contrast, by the app's own appearance: no system setting is touched
        let plainLook = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
        await shot("bar-contrast-dark", tabs[0], toast: true)
        tabs[0].devToast = nil
        await popovers("-contrast-dark")
        NSApp.appearance = plainLook
        manager.isSidebarCollapsed.toggle()
        let hadInspector = Addons.added.contains(.devTools)
        if !hadInspector { await Addons.shared.install(.devTools) }
        if let plugin = AddonPlugins.shared.commands.first(where: { $0.id == "devtools.inspector" }) {
            plugin.command.run(tabs[1].webView)
            await shot("inspector-docked", tabs[1])
            plugin.command.run(tabs[1].webView)
            try? await Task.sleep(for: .seconds(1))
        }
        if !hadInspector { Addons.shared.uninstall(.devTools) }
        await shot("bar-sidebar-toggled", tabs[0])
        manager.isSidebarCollapsed.toggle()
        UserDefaults.standard.set(true, forKey: BrowserToolbar.shownKey)
        for width in [1000.0, 1200, 1440] {
            window.setFrame(NSRect(x: (area.midX - width / 2).rounded(), y: (area.midY - 380).rounded(), width: width, height: 760), display: true)
            await shot("bar-in-shown-toolbar-\(Int(width))", tabs[0])
            let plain = manager.urlPillFrame?.width
            await shot("bar-error-toast-shown-toolbar-\(Int(width))", tabs[0], toast: true)
            let toasted = manager.urlPillFrame?.width
            tabs[0].devToast = nil
            record(
                "devmode shots: at \(Int(width)) pt the toast leaves the toolbar's address its width",
                plain != nil && plain == toasted, "\(plain ?? 0) then \(toasted ?? 0)")
            let middle = manager.urlPillFrame?.midX ?? 0
            record(
                "devmode shots: at \(Int(width)) pt a developer page's address sits on the window's middle",
                abs(middle - width / 2) <= 1, "address middle \(middle), window middle \(width / 2), address \(plain ?? 0) wide")
            manager.editAddress()
            // the bar has to be on screen before it can be told to close
            try? await Task.sleep(for: .milliseconds(700))
            let grown = manager.addressBarOrigin.map { !$0.isEmpty } == true && !manager.commandBarEditsAddress
            manager.isCommandBarVisible = false
            await settle(.seconds(3)) { manager.addressBarOrigin == nil }
            record(
                "devmode shots: at \(Int(width)) pt its address grows where it sits, not into the ⌘T bar, and closes",
                grown && manager.addressBarOrigin == nil, "origin after closing \(String(describing: manager.addressBarOrigin))")
        }
        manager.isSidebarCollapsed = true
        await shot("bar-shown-toolbar-no-sidebar", tabs[0])
        let alone = manager.urlPillFrame?.midX ?? 0
        manager.isSidebarCollapsed = false
        await settle(.seconds(3)) { manager.isSidebarSettled }
        record("devmode shots: with the sidebar away the address sits on the window's middle", abs(alone - 720) <= 1, "\(alone) of 1440")
        window.setFrame(NSRect(x: (area.midX - 600).rounded(), y: (area.midY - 380).rounded(), width: 1200, height: 760), display: true)
        UserDefaults.standard.removeObject(forKey: BrowserToolbar.shownKey)
        let defaults = UserDefaults.standard, topTabs = defaults.object(forKey: WindowChrome.tabsOnTopKey)
        defaults.set(true, forKey: WindowChrome.tabsOnTopKey)
        await shot("bar-tabs-on-top", tabs[0])
        defaults.set(topTabs, forKey: WindowChrome.tabsOnTopKey)
        if let group = manager.createSplit([tabs[0], tabs[1]], anchor: tabs[0]) {
            await shot("bar-split-first-pane", tabs[0])
            UserDefaults.standard.set(true, forKey: BrowserToolbar.shownKey)
            await shot("bar-split-shown-toolbar", tabs[0])
            let inSplit = manager.urlPillFrame?.midX ?? 0
            UserDefaults.standard.removeObject(forKey: BrowserToolbar.shownKey)
            record("devmode shots: in a split the address sits on the window's middle", abs(inSplit - 600) <= 1, "\(inSplit) of 1200")
            await shot("bar-split-second-pane", tabs[1])
            window.setFrame(NSRect(origin: window.frame.origin, size: CGSize(width: window.minSize.width, height: 760)), display: true)
            await shot("bar-split-min-width", tabs[0])
            let frames = Dictionary(
                (window.contentView.map { elements($0) } ?? []).compactMap { e in
                    (ax(e, "accessibilityLabel") as? String).flatMap { label in (ax(e, "accessibilityFrame") as? NSValue).map { (label, $0.rectValue) } }
                }, uniquingKeysWith: { first, _ in first })
            let items = ["Console", "More Developer Items"], card = manager.urlPillFrame.map { window.frame.minX + $0.maxX } ?? window.frame.minX
            record(
                "devmode shots: in a split at the window's least width the row folds to the console and a menu, clear of the sidebar",
                items.allSatisfy { frames[$0].map { window.frame.contains($0) && $0.minX >= card } == true } && frames["Viewport"] == nil,
                "window \(Int(window.frame.width)) pt, sidebar to \(Int(card)); \(items.map { "\($0) \(frames[$0].map { "\(Int($0.minX))–\(Int($0.maxX))" } ?? "missing")" })")
            window.setFrame(NSRect(x: (area.midX - 600).rounded(), y: (area.midY - 380).rounded(), width: 1200, height: 760), display: true)
            manager.dissolveSplit(group)
        }
        let space = manager.currentSpace, look = space.appearance, system = NSApp.appearance
        var pale = SpaceAppearance()
        (pale.fill, pale.colors) = (.solid, [RGBA(0.93, 0.91, 0.86)])
        space.appearance = pale
        NSApp.appearance = NSAppearance(named: .aqua)
        await shot("bar-light-space", tabs[0])
        await shot("marker-light", tabs[1])
        NSApp.appearance = NSAppearance(named: .accessibilityHighContrastAqua)
        await shot("bar-contrast-light", tabs[0], toast: true)
        tabs[0].devToast = nil
        await popovers("-contrast-light")
        NSApp.appearance = NSAppearance(named: .aqua)
        await shot("viewport-light-space", tabs[1], viewport: CGSize(width: 390, height: 844))
        defaults.set(true, forKey: BrowserToolbar.shownKey)
        await shot("bar-light-space-shown-toolbar", tabs[0])
        defaults.removeObject(forKey: BrowserToolbar.shownKey)
        space.appearance = look
        NSApp.appearance = system
    }
}
#endif
