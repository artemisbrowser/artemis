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
    /// the space header's three styles: Name as it always was, Line as the pinned/today rule with its controls,
    /// Nothing with no row; the header's actions on the sidebar's menu, and an incognito window keeping its name
    static func testSpaceHeader(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let legacyKey = "sidebarShowsSpaceHeader"
        let savedSetting = defaults.object(forKey: SpaceHeaderStyle.storageKey)
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        let previousSpace = manager.currentSpace
        let wasCollapsed = manager.isSidebarCollapsed
        let scratch = manager.createSpace(
            name: "SelfTest Header", icon: "rectangle.topthird.inset.filled",
            appearance: SpacePreset.all[2].appearance, profileID: manager.currentProfile.id)
        func make(_ name: String, pinned: Bool) -> BrowserTab {
            let tab = BrowserTab(restoring: URL(string: "https://header-\(name).selftest.example/")!, pinned: pinned)
            manager.wire(tab)
            scratch.tabs.append(tab)
            scratch.normalizeTree()
            manager.rename(tab, to: "SH \(name)")
            return tab
        }
        let favourite = make("favourite", pinned: false)
        _ = make("pinned", pinned: true)
        _ = make("today", pinned: false)
        manager.toggleEssential(favourite)
        defer {
            if let savedSetting { defaults.set(savedSetting, forKey: SpaceHeaderStyle.storageKey) } else {
                defaults.removeObject(forKey: SpaceHeaderStyle.storageKey)
            }
            defaults.removeObject(forKey: legacyKey)
            defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
            manager.removeEssential(favourite)
            manager.deleteSpace(scratch)
            manager.undo.removeAllActions()
            manager.selectSpace(previousSpace)
            manager.isSidebarCollapsed = wasCollapsed
        }

        var migrated: [String] = []
        for old in [false, true] {
            defaults.removeObject(forKey: SpaceHeaderStyle.storageKey)
            defaults.set(old, forKey: legacyKey)
            SpaceHeaderStyle.adoptSwitch()
            migrated.append(defaults.string(forKey: SpaceHeaderStyle.storageKey) ?? "absent")
        }
        record(
            "space header: a switch left off becomes Nothing, one left on stays the default Name, and the switch's key is dropped",
            migrated == [SpaceHeaderStyle.nothing.rawValue, "absent"] && defaults.object(forKey: legacyKey) == nil,
            "off → \(migrated[0]), on → \(migrated[1])")
        record(
            "space header: the setting offers Name, Line and Nothing",
            SpaceHeaderStyle.allCases.map(\.label) == ["Name", "Line", "Nothing"])

        manager.selectSpace(scratch)
        manager.isSidebarCollapsed = false
        // a new space opens the command bar for its first tab, and the sidebar takes no hover under it
        manager.isCommandBarVisible = false
        await settle { !manager.isCommandBarVisible }
        let window = BrowserWindows.shared.window(of: manager)
        func host(in window: NSWindow?) -> NSView? {
            func find(_ view: NSView) -> NSView? {
                view is PassthroughHostingView<AnyView> ? view : view.subviews.lazy.compactMap { find($0) }.first
            }
            return window?.contentView.flatMap(find)
        }

        // every labelled full-width row in a window's sidebar, in screen points (y up): not a switcher dot
        // or the incognito badge, which carry a space's name too
        func elements(in window: NSWindow?) -> [String: CGRect] {
            guard let host = host(in: window) else { return [:] }
            var found: [String: CGRect] = [:]
            func visit(_ e: NSObject, _ depth: Int) {
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                guard depth < 60 else { return }
                if let label = ax("accessibilityLabel") as? String, !label.isEmpty,
                    let frame = (ax("accessibilityFrame") as? NSValue)?.rectValue, frame.width > 120
                {
                    found[label] = frame
                }
                for case let child as NSObject in ax("accessibilityChildren") as? [Any] ?? [] { visit(child, depth + 1) }
            }
            visit(host, 0)
            return found
        }
        let sections = ["Favourites", "SH pinned", "Unpinned", "SH today"]
        func layout(_ style: SpaceHeaderStyle) async -> [String: CGRect] {
            defaults.set(style.rawValue, forKey: SpaceHeaderStyle.storageKey)
            var shown: [String: CGRect] = [:]
            await settle {
                shown = elements(in: window)
                return sections.allSatisfy { shown[$0] != nil } && (shown[scratch.name] != nil) == (style != .nothing)
            }
            try? await Task.sleep(for: .milliseconds(400))
            return elements(in: window)
        }
        func gap(_ e: [String: CGRect]) -> CGFloat? {
            guard let favourites = e["Favourites"], let pinned = e["SH pinned"] else { return nil }
            return favourites.minY - pinned.maxY
        }
        let withHeader = await layout(.name)
        let lined = await layout(.line)
        let without = await layout(.nothing)
        record(
            "space header: Nothing draws no header row for the space",
            withHeader[scratch.name] != nil && without[scratch.name] == nil,
            "shown \(withHeader[scratch.name].map { "\($0)" } ?? "absent") · hidden \(without[scratch.name].map { "\($0)" } ?? "absent")")
        let tops = sections.map { without[$0]?.midY ?? .nan }
        let metrics = SidebarMetrics.standard
        record(
            "space header: Nothing, favourites, pinned and today follow on with no gap left for it",
            zip(tops, tops.dropFirst()).allSatisfy { $0 > $1 }
                && gap(without).map { abs($0 - metrics.urlToTabsGap) <= 1 } == true
                && abs((gap(withHeader) ?? .nan) - (gap(without) ?? .nan) - metrics.rowHeight) <= 1,
            "favourites→pinned \(gap(withHeader).map { "\($0)" } ?? "nil") shown, \(gap(without).map { "\($0)" } ?? "nil") hidden · section mid-y \(tops)")
        record(
            "space header: Name keeps its full-height row with the space's name",
            withHeader[scratch.name].map { abs($0.height - metrics.rowHeight) <= 1 } == true,
            "\(withHeader[scratch.name].map { "\($0)" } ?? "absent")")
        // the pinned/today rule sits `pinnedDividerGap` clear of the rows on each side
        let rule = 2 * metrics.pinnedDividerGap + 1
        record(
            "space header: Line puts a rule where the header was, as clear of favourites and pinned as the pinned/today rule is of its rows",
            lined[scratch.name].map { abs($0.height - (rule - metrics.urlToTabsGap)) <= 1 } == true
                && gap(lined).map { abs($0 - rule) <= 1 } == true,
            "line \(lined[scratch.name].map { "\($0)" } ?? "absent") · favourites→pinned \(gap(lined).map { "\($0)" } ?? "nil")")

        let archived = BackupArchive.make(from: manager).preferences[SpaceHeaderStyle.storageKey]
        let found = await SettingsSearch.shared.search("space header")
        record(
            "space header: the setting is stored, carried in a backup and found by Settings search",
            defaults.string(forKey: SpaceHeaderStyle.storageKey) == SpaceHeaderStyle.nothing.rawValue && archived != nil
                && found.first == .spaceHeader && SettingID.spaceHeader.entry.pane == .sidebar,
            "backup \(archived.map { "\($0)" } ?? "nil") · search \(found.prefix(3))")

        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label || ax("accessibilityPlaceholderValue") as? String == label {
                return element
            }
            guard depth < 60 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func editor() -> NSView? {
            NSApp.windows.lazy.compactMap(\.contentView).first { control("Discard changes", in: $0) != nil }
        }
        func editorControls(opening open: () -> Void) async -> [String] {
            open()
            await settle { editor() != nil }
            let found = ["Space name", "Choose Icon", "Fill"].filter { label in editor().flatMap { control(label, in: $0) } != nil }
            editor()?.window?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            await settle { editor() == nil }
            return found
        }
        // the sidebar's right-click menu at a point in screen space, as a right-click there would build it
        func menu(at screen: CGPoint) -> [NSMenuItem] {
            guard let window, let root = window.contentView else { return [] }
            let point = window.convertPoint(fromScreen: screen)
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return [] }
            var view = root.hitTest(point)
            while let v = view {
                if let menu = v.menu(for: event) {
                    menu.delegate?.menuNeedsUpdate?(menu)
                    return menu.items
                }
                view = v.superview
            }
            return []
        }
        func act(_ title: String, in items: [NSMenuItem]) -> Bool {
            guard let item = items.first(where: { $0.title == title }), let menu = item.menu else { return false }
            menu.performActionForItem(at: menu.index(of: item))
            return true
        }
        // the empty sidebar under the last row, and the last row itself
        func background(_ e: [String: CGRect]) -> CGPoint? { e["SH today"].map { CGPoint(x: $0.midX, y: $0.minY - 60) } }
        func row(_ e: [String: CGRect]) -> CGPoint? { e["SH today"].map { CGPoint(x: $0.midX, y: $0.midY) } }

        // Nothing: the header's actions, taken from the sidebar's real right-click menu
        let empty = background(without).map(menu) ?? []
        let emptyEditor = await editorControls { _ = act("Edit Space…", in: empty) }
        record(
            "space header: Nothing, Edit Space… on the sidebar's menu opens the editor with the name, icon and theme",
            without[scratch.name] == nil && emptyEditor.count == 3, "menu \(empty.map(\.title)) · found \(emptyEditor)")
        let hid = act("Hide Pinned Tabs", in: empty) && scratch.pinnedCollapsed
        var collapsedMenu: [NSMenuItem] = []
        await settle {
            collapsedMenu = background(without).map(menu) ?? []
            return collapsedMenu.contains { $0.title == "Show Pinned Tabs" }
        }
        let reshown = act("Show Pinned Tabs", in: collapsedMenu) && !scratch.pinnedCollapsed
        record(
            "space header: Nothing, the sidebar's menu hides and shows the pinned tabs",
            hid && reshown, "menu \(empty.map(\.title)) then \(collapsedMenu.map(\.title))")
        let tabMenu = row(without).map(menu)?.map(\.title) ?? []
        record(
            "space header: a tab row's right-click menu stays the tab's own, without the header's actions",
            tabMenu.contains("Close Tab") && !tabMenu.contains("Edit Space…") && !tabMenu.contains("New Folder"), "\(tabMenu)")
        var styleMenus: [String: [String]] = [:]
        for (style, e) in [(SpaceHeaderStyle.name, await layout(.name)), (.line, await layout(.line))] {
            styleMenus[style.label] = background(e).map(menu)?.map(\.title) ?? []
        }
        record(
            "space header: Name and Line offer the same header actions on the sidebar's menu",
            styleMenus.values.allSatisfy { ["New Folder", "Edit Space…", "Hide Pinned Tabs"].allSatisfy($0.contains) }
                && styleMenus.count == 2,
            "\(styleMenus)")

        // Line: its two controls are there for VoiceOver with nothing hovered, and act
        let line = await layout(.line)
        let chevron = host(in: window).flatMap { control("Hide Pinned Tabs", in: $0) }
        let pressedHide = chevron?.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress)) != nil
        await settle { scratch.pinnedCollapsed }
        let lineHid = scratch.pinnedCollapsed
        let shower = host(in: window).flatMap { control("Show Pinned Tabs", in: $0) }
        _ = shower?.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        await settle { !scratch.pinnedCollapsed }
        record(
            "space header: Line, its chevron hides and shows the pinned tabs, reachable unhovered",
            pressedHide && lineHid && shower != nil && !scratch.pinnedCollapsed,
            "chevron \(chevron != nil) · hid \(lineHid) · show \(shower != nil)")
        let lineEditor = await editorControls {
            _ = host(in: window).flatMap { control("Edit Space…", in: $0) }?
                .perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        }
        record(
            "space header: Line, its edit button opens the space editor, reachable unhovered",
            lineEditor.count == 3, "found \(lineEditor)")

        // Line: hovering draws the controls at the rule's ends; imaged from the window, so nothing else is read
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        func band(_ strip: CGRect) -> Data? {
            guard let window, let top = NSScreen.screens.first?.frame.maxY else { return nil }
            let rect = CGRect(x: strip.minX, y: top - strip.maxY, width: strip.width, height: strip.height)
            let image = createImage?(rect, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            return image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        }
        // through the window's own dispatch: the rule lives in a pager page's nested hosting view, which the
        // sidebar host's tracking area never forwards to
        func pointer(_ screen: CGPoint) {
            guard let window, let top = NSScreen.screens.first?.frame.maxY else { return }
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
        }
        if let window { becomeKey(window) }
        let strip = line[scratch.name] ?? .zero
        let away = CGPoint(x: strip.midX, y: (line["SH today"]?.minY ?? strip.minY) - 60)
        pointer(away)
        try? await Task.sleep(for: .milliseconds(600))
        let rest = band(strip)
        pointer(CGPoint(x: strip.midX, y: strip.midY))
        var hovered = rest
        await settle(.seconds(5)) { hovered = band(strip); return hovered != rest }
        // imaged once the fade-in has finished
        try? await Task.sleep(for: .milliseconds(600))
        hovered = band(strip)
        pointer(away)
        var after = hovered
        await settle(.seconds(5)) { after = band(strip); return after == rest }
        record(
            "space header: Line, hovering the rule draws its chevron and edit button, and leaving hides them",
            rest != nil && hovered != nil && rest != hovered && after == rest,
            "rest \(rest?.count ?? 0) B · hovered \(hovered?.count ?? 0) B · after \(after?.count ?? 0) B")

        // privacy cue: the incognito window keeps its header while the browser's is hidden
        _ = await layout(.nothing)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let opener = IncognitoWindow.openWindow != nil
        IncognitoWindow.open()
        var privateWindow: NSWindow?
        await settle {
            privateWindow = NSApp.windows.first { BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return privateWindow != nil
        }
        let privateName = privateWindow.flatMap { BrowserWindows.shared.manager(for: $0)?.currentSpace.name } ?? "?"
        await settle { elements(in: privateWindow)[privateName] != nil }
        let privateHeader = elements(in: privateWindow)[privateName]
        record(
            "space header: an incognito window keeps its header while the browser's is hidden",
            privateHeader != nil && elements(in: window)[scratch.name] == nil,
            "opener \(opener) · window \(privateWindow != nil) · \(privateName)")
        defaults.set(SpaceHeaderStyle.line.rawValue, forKey: SpaceHeaderStyle.storageKey)
        try? await Task.sleep(for: .milliseconds(400))
        let privateLined = elements(in: privateWindow)[privateName]
        record(
            "space header: an incognito window keeps its full name row under Line too",
            privateLined.map { abs($0.height - metrics.rowHeight) <= 1 } == true,
            "\(privateLined.map { "\($0)" } ?? "absent")")
        privateWindow?.close()
        if let window { becomeKey(window) }
    }
}
#endif
