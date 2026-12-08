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
    /// `spaceheadershots`: the lab's window on a demo space in each header style, Line hovered, Nothing with the
    /// sidebar's menu open, and the Settings row, Light then Dark, into `ARTEMIS_BENCH_DIR/spaceheadershots`
    static func stageSpaceHeaderShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "spaceheadershots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let library = dlopen(nil, RTLD_NOW)
        let createImage = dlsym(library, "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let createFromArray = dlsym(library, "CGWindowListCreateImageFromArray").map { unsafeBitCast($0, to: CreateFromArray.self) }
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("space header shots: a window", false) }
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: SpaceHeaderStyle.storageKey)
        let (home, frame, collapsed) = (manager.currentSpace, window.frame, manager.isSidebarCollapsed)
        let space = manager.createSpace(
            name: "Studio", icon: "paintpalette.fill", appearance: SpacePreset.all[2].appearance,
            profileID: manager.currentProfile.id)
        space.tabs.removeAll()
        func page(_ host: String, _ name: String, pinned: Bool = false) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://\(host).example/")!, pinned: pinned)
            manager.wire(tab)
            space.tabs.append(tab)
            manager.rename(tab, to: name)
            return tab
        }
        let favourites = [page("calendar", "Calendar"), page("mail", "Mail"), page("music", "Music")]
        for (host, name) in [("roadmap", "Roadmap"), ("design", "Design Board")] { _ = page(host, name, pinned: true) }
        let shown = page("recipes", "Winter Recipes")
        for (host, name) in [("trains", "Train Times"), ("notes", "Meeting Notes")] { _ = page(host, name) }
        space.normalizeTree()
        manager.selectSpace(space, animatePosition: false)
        for tab in favourites { manager.toggleEssential(tab) }
        manager.selectedTabID = shown.id
        shown.webView.loadHTMLString(
            "<html><body style='font:15px -apple-system;margin:48px'><h1>Winter Recipes</h1><p>Soups, stews and bread.</p></body></html>",
            baseURL: URL(string: "https://recipes.example/"))
        let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        defer {
            for tab in favourites { manager.removeEssential(tab) }
            manager.deleteSpace(space)
            manager.undo.removeAllActions()
            manager.selectSpace(home)
            manager.isSidebarCollapsed = collapsed
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
            settings()?.close()
            if let saved { defaults.set(saved, forKey: SpaceHeaderStyle.storageKey) } else { defaults.removeObject(forKey: SpaceHeaderStyle.storageKey) }
        }
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 500).rounded(), y: (area.midY - 340).rounded(), width: 1000, height: 680), display: true)

        // a labelled full-width sidebar row's frame, in screen points (y up)
        func rowFrame(_ label: String) -> CGRect? {
            func visit(_ e: NSObject, _ depth: Int) -> CGRect? {
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                guard depth < 60 else { return nil }
                if ax("accessibilityLabel") as? String == label, let f = (ax("accessibilityFrame") as? NSValue)?.rectValue, f.width > 120 {
                    return f
                }
                return (ax("accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { visit($0, depth + 1) } }.first
            }
            return window.contentView.flatMap { visit($0, 0) }
        }
        func mouse(_ type: NSEvent.EventType, at screen: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .mouseMoved ? 0 : 1)
        }
        let empty = { rowFrame("Meeting Notes").map { CGPoint(x: $0.midX, y: $0.minY - 80) } ?? .zero }
        func shoot(_ name: String, _ target: NSWindow, with above: [Int] = []) {
            let image: CGImage?
            if above.isEmpty {
                image = createImage?(.null, 1 << 3, CGWindowID(target.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            } else {
                var ids = (above + [target.windowNumber]).map { UnsafeRawPointer(bitPattern: $0) }
                let top = NSScreen.screens.first?.frame.maxY ?? 0, f = target.frame
                image = CFArrayCreate(nil, &ids, ids.count, nil).flatMap {
                    createFromArray?(CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height), $0, 1 << 3)?.takeRetainedValue()
                }
            }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            record("space header shots: \(name)", (try? png?.write(to: out.appending(path: "\(name).png"))) != nil, "\(image?.width ?? 0) px wide")
        }
        func show(_ style: SpaceHeaderStyle) async {
            defaults.set(style.rawValue, forKey: SpaceHeaderStyle.storageKey)
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            mouse(.mouseMoved, at: empty()).map(NSApp.sendEvent)
            try? await Task.sleep(for: .seconds(2))
        }
        for (name, style) in [("header-shown", SpaceHeaderStyle.name), ("header-hidden", .nothing)] {
            await show(style)
            shoot(name, window)
        }
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // every preset is dark, so Light is a pale solid space whose ink turns dark
            space.appearance = dark ? SpacePreset.all[2].appearance : .solid(RGBA(0.93, 0.92, 0.89))
            for style in SpaceHeaderStyle.allCases {
                await show(style)
                shoot("\(style.rawValue)-\(look)", window)
            }
            await show(.line)
            if let strip = rowFrame(space.name) {
                mouse(.mouseMoved, at: CGPoint(x: strip.midX, y: strip.midY)).map(NSApp.sendEvent)
                try? await Task.sleep(for: .seconds(1))
            }
            shoot("line-hover-\(look)", window)

            // the menu a right-click on the empty sidebar opens, shown as AppKit would and imaged over the window
            await show(.nothing)
            let point = window.convertPoint(fromScreen: empty())
            var view = window.contentView?.hitTest(point)
            let click = mouse(.rightMouseDown, at: empty())
            var menu: NSMenu?
            while let v = view, menu == nil, let click {
                menu = v.menu(for: click)
                view = menu == nil ? v.superview : v
            }
            if let menu, let view, let click {
                // a run-loop block, not the main queue, so this task still runs while the menu tracks
                RunLoop.main.perform { MainActor.assumeIsolated { NSMenu.popUpContextMenu(menu, with: click, for: view) } }
                let pid = Int(getpid()), level = Int(CGWindowLevelForKey(.popUpMenuWindow))
                var menuWindows: [Int] = []
                await settle(.seconds(5)) {
                    menuWindows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                        .filter { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == level }
                        .compactMap { $0[kCGWindowNumber as String] as? Int }
                    return !menuWindows.isEmpty
                }
                try? await Task.sleep(for: .milliseconds(600))
                shoot("nothing-menu-\(look)", window, with: menuWindows)
                menu.cancelTracking()
                try? await Task.sleep(for: .milliseconds(400))
            } else {
                record("space header shots: nothing-menu-\(look)", false, "no menu at the empty sidebar")
            }

            SettingsSpotlight.shared.reveal(.spaceHeader)
            await settle(.seconds(10)) { settings() != nil }
            try? await Task.sleep(for: .seconds(2))
            if let pane = settings() { shoot("settings-row-\(look)", pane) } else { record("space header shots: settings-row-\(look)", false) }
            settings()?.close()
            await settle { settings() == nil }
        }
    }
}
#endif
