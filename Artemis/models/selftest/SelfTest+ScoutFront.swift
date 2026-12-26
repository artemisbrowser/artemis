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
    /// a link from another app fronts its Scout window alone, and every other way back into
    /// Artemis still lands on the window that had the focus
    static func testScoutFront(manager: TabManager) async {
        guard let main = BrowserWindows.shared.window(of: manager) else {
            return record("scout front: a browser window", false)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scout-front-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("helper.js")
        try? standIn.write(to: script, atomically: true, encoding: .utf8)

        func scouts() -> Set<ObjectIdentifier> {
            Set(NSApp.windows.filter { $0.isVisible && BrowserWindows.shared.manager(for: $0)?.kind == .scout }.map(ObjectIdentifier.init))
        }
        func close(_ scout: NSWindow) async {
            scout.performClose(nil)
            for _ in 0..<40 where scout.isVisible { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(1000))
        }

        becomeKey(main)
        NSApp.activate()
        try? await Task.sleep(for: .milliseconds(500))
        guard NSApp.isActive else { return note("scout front: skipped — macOS kept another app in front") }
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        other.arguments = ["-l", "JavaScript", script.path, "\(ProcessInfo.processInfo.processIdentifier)",
            Bundle.main.bundlePath, dir.path]
        try? other.run()
        defer { other.terminate() }
        for _ in 0..<150 where NSRunningApplication(processIdentifier: other.processIdentifier)?.activationPolicy != .regular {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var step = 0
        func send(_ command: String) async -> Bool {
            step += 1
            let file = dir.appendingPathComponent("\(step)")
            try? command.write(to: file, atomically: true, encoding: .utf8)
            for _ in 0..<300 {
                if FileManager.default.fileExists(atPath: file.path + ".done") { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        func handOff() async -> Bool {
            if let app = NSRunningApplication(processIdentifier: other.processIdentifier) { NSApp.yieldActivation(to: app) }
            guard await send("front") else { return false }
            for _ in 0..<50 where NSApp.isActive { try? await Task.sleep(for: .milliseconds(100)) }
            return !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier
        }
        func theirs() -> Set<Int> {
            Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { $0[kCGWindowOwnerPID as String] as? Int32 == other.processIdentifier }
                .compactMap { $0[kCGWindowNumber as String] as? Int })
        }
        /// the stand-in's windows over `window` in `list`, blind to any other app on screen
        func theirsAbove(_ window: NSWindow, in list: [Int]) -> Int {
            let mine = theirs()
            return list.firstIndex(of: window.windowNumber).map { list[..<$0].filter(mine.contains).count } ?? -1
        }
        /// the apps whose windows are over the browser window, front to back
        func overMain() -> String {
            let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { $0[kCGWindowLayer as String] as? Int == 0 }
            guard let at = list.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == main.windowNumber }) else { return "none" }
            return list[..<at].map { "\($0[kCGWindowOwnerName as String] ?? "?")" }.joined(separator: ",")
        }
        func skipped(_ what: String) { note("scout front: \(what) skipped — the stand-in app never came forward") }

        // a link: the Scout comes forward alone
        guard await handOff() else { return skipped("a link") }
        let before = theirsAbove(main, in: ScoutWindow.normalStack())
        if let lobby = NSApp.windows.first(where: Lobby.isLobby) {
            let ax = (NSApp.accessibilityWindows() ?? []).contains { ($0 as AnyObject) === lobby }
            record("lobby: never in the Window menu, ⌘` cycling, Mission Control, AppleScript or the accessibility windows",
                Lobby.isHolding && lobby.isExcludedFromWindowsMenu
                    && lobby.collectionBehavior.isSuperset(of: [.transient, .ignoresCycle])
                    && !NSApp.orderedWindows.contains(lobby) && !lobby.isAccessibilityElement() && !ax
                    && lobby.sharingType == .none,
                "holding \(Lobby.isHolding), behaviour \(lobby.collectionBehavior.rawValue), in AX \(ax)")
        } else {
            record("lobby: holds the key slot while another app is in front", false)
        }
        let sampler = StackSampler(watching: main.windowNumber, under: theirs())
        var known = scouts()
        guard await send("link https://example.com/"), let scout = await scoutArrival(after: known) else {
            return record("scout: a link from another app opens a Scout window", false)
        }
        try? await Task.sleep(for: .milliseconds(1500))
        let opening = sampler.take()
        let after = ScoutWindow.normalStack()
        record("scout: a link from another app fronts its window", NSApp.isActive && scout.isKeyWindow && theirsAbove(scout, in: after) == 0,
            "active \(NSApp.isActive), key \(scout.isKeyWindow), \(theirsAbove(scout, in: after)) above it")
        record("scout: and leaves the browser window under that app's windows",
            theirsAbove(main, in: after) == before, "\(before) above it before, \(theirsAbove(main, in: after)) after: \(overMain())")
        record("scout: the browser window never shows above that app's window as the Scout opens",
            opening.raises == 0 && !Lobby.isHolding,
            "\(opening.raises) raises, \(opening.shown) ms, with the Scout \(opening.withNew), over \(opening.samples) samples")
        await close(scout)
        let closing = sampler.take()
        sampler.stop()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        record("scout: closing it hands focus back to that app, the browser window staying put",
            closing.shown == 0 && front == other.processIdentifier && theirsAbove(main, in: ScoutWindow.normalStack()) == before,
            "\(closing.shown) ms above over \(closing.samples) samples, front \(front == other.processIdentifier ? "the app" : "pid \(front ?? 0)")")

        // ⌘-Tab, the Dock and a reopen each bring back the window that had the focus, as it was
        func comesBack(_ how: String, to window: NSWindow, _ name: String) async {
            becomeKey(window)
            if let page = BrowserWindows.shared.manager(for: window)?.selectedTab?.webView { window.makeFirstResponder(page) }
            try? await Task.sleep(for: .milliseconds(300))
            let responder = window.firstResponder
            guard await handOff() else { return skipped(how) }
            guard await send(how) else { return record(name, false, "the stand-in app stalled") }
            for _ in 0..<30 where !(NSApp.isActive && window.isKeyWindow) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(300))
            let above = theirsAbove(window, in: ScoutWindow.normalStack())
            record(name, NSApp.isActive && window.isKeyWindow && above == 0 && window.firstResponder === responder && !Lobby.isHolding,
                "active \(NSApp.isActive), key \(window.isKeyWindow), \(above) above it, responder kept \(window.firstResponder === responder) (\(responder.map { "\(type(of: $0))" } ?? "none")), lobby holding \(Lobby.isHolding)")
        }
        let focused = manager.newTab(url: nil, select: true)
        defer { manager.close(focused) }
        focused.webView.loadHTMLString("<input autofocus>", baseURL: URL(string: "https://lobby.test/"))
        await settle { !focused.isLoading }
        await comesBack("plain", to: main, "lobby: an activation like ⌘-Tab brings the browser window front and key, its focus kept")
        await comesBack("all", to: main, "lobby: an activation like the Dock's brings the browser window front and key, its focus kept")
        if let second = await Scripting.openWindow(incognito: false), let window = BrowserWindows.shared.window(of: second) {
            await comesBack("plain", to: window, "lobby: with two browser windows, the one last key gets key back")
            window.performClose(nil)
            try? await Task.sleep(for: .milliseconds(500))
        } else {
            record("lobby: with two browser windows, the one last key gets key back", false, "no second window")
        }

        // ⌘⌥N from another app: ↵ fronts the Scout alone, esc hands the keyboard back
        becomeKey(main)
        if await handOff() {
            let sampler = StackSampler(watching: main.windowNumber, under: theirs())
            known = scouts()
            QuickLaunch.toggle()
            for _ in 0..<30 where !NSApp.isActive { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(800))
            let key = NSApp.keyWindow
            record("lobby: Quick Launch from another app still opens, key",
                NSApp.isActive && key.map { "\(type(of: $0))".contains("Launcher") && $0.isVisible } == true,
                "active \(NSApp.isActive), key \(key.map { "\(type(of: $0))" } ?? "none")")
            record("launcher: open over another app, nothing can pick it as a main window", key?.canBecomeMain == false,
                "can become main \(key?.canBecomeMain ?? true)")
            let shown = sampler.take()
            if let field = QuickLaunch.panel?.firstResponder as? NSTextView {
                field.insertText("https://example.org/", replacementRange: field.selectedRange())
                try? await Task.sleep(for: .milliseconds(200))
                field.insertNewline(nil)
            }
            let scout = await scoutArrival(after: known)
            try? await Task.sleep(for: .milliseconds(1500))
            let opened = sampler.take()
            sampler.stop()
            record("launcher: from another app, ↵ fronts its Scout window and no browser window comes up",
                scout?.isKeyWindow == true && shown.raises + opened.raises == 0 && !Lobby.isHolding,
                "scout key \(scout?.isKeyWindow ?? false), raises \(shown.raises) opening the bar over \(shown.samples) samples, \(opened.raises) on ↵ over \(opened.samples)")
            if let scout {
                await close(scout)
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                record("launcher: closing that Scout hands focus back to the app it was opened over",
                    front == other.processIdentifier, "front \(front == other.processIdentifier ? "the app" : "pid \(front ?? 0)")")
            }
        } else {
            skipped("Quick Launch")
        }
        becomeKey(main)
        if await handOff(), let panel = QuickLaunch.panel {
            QuickLaunch.toggle()
            for _ in 0..<30 where !panel.isKeyWindow { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            if let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false, keyCode: 53)
            {
                panel.sendEvent(escape)
            }
            for _ in 0..<30 where NSApp.isActive || panel.isVisible { try? await Task.sleep(for: .milliseconds(100)) }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            record("launcher: esc from another app closes it and hands the keyboard back to that app",
                !QuickLaunch.isShown && !panel.isVisible && front == other.processIdentifier,
                "shown \(QuickLaunch.isShown), visible \(panel.isVisible), front \(front == other.processIdentifier ? "the app" : "pid \(front ?? 0)")")
        } else {
            skipped("Quick Launch esc")
        }
        becomeKey(main)
        if await handOff(), let panel = QuickLaunch.panel {
            QuickLaunch.toggle()
            for _ in 0..<30 where !panel.isKeyWindow { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            QuickLaunch.toggle()
            QuickLaunch.toggle()
            try? await Task.sleep(for: .milliseconds(1500))
            let reopened = QuickLaunch.isShown && panel.isKeyWindow && NSApp.isActive
            QuickLaunch.toggle()
            for _ in 0..<30 where NSApp.isActive || panel.isVisible { try? await Task.sleep(for: .milliseconds(100)) }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            record("launcher: reopened from another app before its esc lands, it keeps the keyboard, and esc still returns to that app",
                reopened && !panel.isVisible && front == other.processIdentifier,
                "reopened with the keyboard \(reopened), visible \(panel.isVisible), front \(front == other.processIdentifier ? "the app" : "pid \(front ?? 0)")")
        } else {
            skipped("Quick Launch reopen")
        }
        // no app opens: the hand-off is stubbed
        let link = URL(string: "mailto://qwyx.selftest.example")!
        becomeKey(main)
        if ExternalSchemes.handlerName(for: link) == nil {
            note("launcher: app link skipped — nothing claims mailto")
        } else if await handOff(), let panel = QuickLaunch.panel {
            let handOver = ExternalSchemes.open
            var opened: [URL] = []
            ExternalSchemes.open = { opened.append($0) }
            QuickLaunch.toggle()
            for _ in 0..<30 where !panel.isKeyWindow { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            if let field = panel.firstResponder as? NSTextView {
                field.insertText(link.absoluteString, replacementRange: field.selectedRange())
                try? await Task.sleep(for: .milliseconds(300))
                field.insertNewline(nil)
            }
            for _ in 0..<30 where panel.isVisible { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            ExternalSchemes.open = handOver
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            record("launcher: an app link picked over another app leaves the focus to the app it opens, never handing it back first",
                opened == [link] && front != other.processIdentifier,
                "opened \(opened.map(\.absoluteString)), front \(front == other.processIdentifier ? "the app it was opened over" : "pid \(front ?? 0)")")
        } else {
            skipped("Quick Launch app link")
        }

        // a file: its tab in the browser window, nothing invisible left key
        let page = dir.appendingPathComponent("lobby.html")
        try? "<title>lobby</title>".write(to: page, atomically: true, encoding: .utf8)
        becomeKey(main)
        if await handOff(), await send("file \(page.path)") {
            for _ in 0..<50 where manager.selectedTab?.url?.isFileURL != true { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(2500))
            let above = theirsAbove(main, in: ScoutWindow.normalStack())
            record("lobby: an opened file lands in the browser window, front and key, with no invisible key window left",
                manager.selectedTab?.url?.isFileURL == true && NSApp.isActive && main.isKeyWindow && above == 0 && !Lobby.isHolding
                    && NSApp.keyWindow.map(Lobby.isLobby) != true,
                "tab \(manager.selectedTab?.url?.lastPathComponent ?? "none"), key \(main.isKeyWindow), \(above) above it, lobby holding \(Lobby.isHolding)")
            if let tab = manager.selectedTab, tab.url?.isFileURL == true { manager.close(tab) }
        } else {
            skipped("a file")
        }

        // a link while a Scout is open: neither it nor the browser window comes up
        let first = ScoutWindow.open(URL(string: "https://example.org/")!)
        try? await Task.sleep(for: .milliseconds(800))
        if await handOff() {
            let underMain = StackSampler(watching: main.windowNumber, under: theirs())
            let underFirst = StackSampler(watching: first.windowNumber, under: theirs())
            known = scouts()
            if await send("link https://example.com/"), let scout = await scoutArrival(after: known) {
                try? await Task.sleep(for: .milliseconds(1500))
                let (m, f) = (underMain.take(), underFirst.take())
                record("lobby: a link while a Scout is open fronts the new Scout alone",
                    NSApp.isActive && scout.isKeyWindow && m.raises == 0 && f.raises == 0,
                    "key \(scout.isKeyWindow), browser window \(m.raises) raises, first Scout \(f.raises) raises")
                await close(scout)
            } else {
                record("lobby: a link while a Scout is open fronts the new Scout alone", false, "no Scout came")
            }
            underMain.stop()
            underFirst.stop()
        } else {
            skipped("a link with a Scout open")
        }
        await close(first)

        // a link with no browser window on screen
        main.orderOut(nil)
        if await handOff() {
            known = scouts()
            if await send("link https://example.com/"), let scout = await scoutArrival(after: known) {
                try? await Task.sleep(for: .milliseconds(1000))
                record("lobby: a link with no browser window open fronts its Scout, key",
                    NSApp.isActive && scout.isKeyWindow && !main.isVisible && !Lobby.isHolding,
                    "active \(NSApp.isActive), key \(scout.isKeyWindow), browser window shown \(main.isVisible)")
                await close(scout)
            } else {
                record("lobby: a link with no browser window open fronts its Scout, key", false, "no Scout came")
            }
        } else {
            skipped("a link with no browser window")
        }
        becomeKey(main)
        NSApp.activate()
        try? await Task.sleep(for: .milliseconds(500))

        // Dock-style reopen last: it has wedged the stand-in app before
        await comesBack("app", to: main, "lobby: a reopen like the Dock's brings the browser window front and key, its focus kept")
        _ = await send("quit")
        becomeKey(main)
    }

    /// reads the on-screen order off the main thread every 4ms: how often and how long `watching`
    /// sits above any of `under`, and whether it does so while a window of ours made since shows
    private final class StackSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var since: CFTimeInterval?
        private var running = true
        private var samples = 0, raises = 0
        private var shown: CFTimeInterval = 0
        private var withNew = false

        init(watching: Int, under: Set<Int>) {
            let own = Int(ProcessInfo.processInfo.processIdentifier)
            func read() -> [(number: Int, own: Bool)] {
                (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap {
                    guard let number = $0[kCGWindowNumber as String] as? Int else { return nil }
                    return (number, $0[kCGWindowOwnerPID as String] as? Int == own && $0[kCGWindowLayer as String] as? Int == 0)
                }
            }
            let known = Set(read().map(\.number))
            Thread.detachNewThread { [self] in
                while lock.withLock({ running }) {
                    let order = read()
                    if let ours = order.firstIndex(where: { $0.number == watching }),
                        let lowest = order.lastIndex(where: { under.contains($0.number) })
                    {
                        let above = ours < lowest, now = CACurrentMediaTime()
                        let fresh = order.contains { $0.own && !known.contains($0.number) }
                        lock.withLock {
                            samples += 1
                            if above, since == nil { since = now; raises += 1 }
                            if above, fresh { withNew = true }
                            if !above, let start = since { shown += now - start; since = nil }
                        }
                    }
                    usleep(4000)
                }
            }
        }

        /// since the last take; a stretch still running counts up to now
        func take() -> (samples: Int, raises: Int, shown: Int, withNew: Bool) {
            lock.withLock {
                let now = CACurrentMediaTime()
                defer { samples = 0; raises = 0; shown = 0; withNew = false; since = since.map { _ in now } }
                return (samples, raises, Int((shown + (since.map { now - $0 } ?? 0)) * 1000), withNew)
            }
        }

        func stop() { lock.withLock { running = false } }
    }

    /// the menu bar as a user meets it. SwiftUI writes its items into AppKit only
    /// when a menu opens or a key equivalent is matched, so each read opens them
    static func testMenuBar(manager: TabManager) async {
        func items(_ menu: NSMenu?) -> [NSMenuItem] {
            guard let menu else { return [] }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.flatMap { [$0] + items($0.submenu) }
        }
        func item(_ titles: String...) -> NSMenuItem? {
            items(NSApp.mainMenu).first { titles.contains($0.title) }
        }
        func fire(_ item: NSMenuItem?) {
            guard let item, let menu = item.menu else { return }
            menu.performActionForItem(at: menu.index(of: item))
        }
        // what the menus hold under these titles, for a failure's detail
        func seen(_ titles: String...) -> String {
            let found = items(NSApp.mainMenu).filter { titles.contains($0.title) }
            return found.isEmpty
                ? "no \(titles.joined(separator: "/"))"
                : found.map { "\($0.title)=\($0.isEnabled ? "on" : "off")" }.joined(separator: ",")
        }
        func settle(_ done: () -> Bool) async {
            var tries = 0
            while !done(), tries < 30 {
                tries += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        guard let main = BrowserWindows.shared.window(of: manager) else {
            return record("menus: the browser window is up", false)
        }
        becomeKey(main)
        await settle { item("New Space…")?.isEnabled == true }

        let all = items(NSApp.mainMenu)
        record(
            "menus: AppKit's window tabs are off",
            !NSWindow.allowsAutomaticWindowTabbing
                && !all.contains { ["Show Tab Bar", "Show All Tabs", "Merge All Windows"].contains($0.title) })
        let stray = all.filter {
            !$0.isSeparatorItem && !$0.isHidden && ($0.title.isEmpty || $0.title.hasPrefix("item "))
        }
        record(
            "menus: no untitled or placeholder items", stray.isEmpty,
            stray.map { "\"\($0.title)\" in \($0.menu?.title ?? "?")" }.joined(separator: ", "))
        // fn⌃F is the system's Fill, which tiles the browser window to the screen
        let unfilled = main.frame
        let visible = main.screen?.visibleFrame ?? .zero
        func filled() -> Bool {
            abs(main.frame.width - visible.width) < 8 && abs(main.frame.height - visible.height) < 8
        }
        manager.isCommandBarVisible = false
        main.setFrame(NSRect(x: visible.minX + 80, y: visible.minY + 80, width: 900, height: 600), display: true)
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(main)
        let smallBefore = !filled()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.control, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: main.windowNumber, context: nil,
                characters: "\u{6}", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        await settle { filled() }
        record(
            "menus: fn⌃F fills the screen with the browser window, which still drags itself",
            smallBefore && filled() && !main.isMovable,
            "frame \(main.frame) on \(visible), movable \(main.isMovable)")
        main.setFrame(unfilled, display: true)

        let replaced: [Selector] = [
            #selector(NSSplitViewController.toggleSidebar(_:)), #selector(NSWindow.toggleToolbarShown(_:)),
            #selector(NSApplication.showHelp(_:)),
        ]
        record(
            "menus: no system sidebar, toolbar or help items beside Artemis' own",
            !all.contains { $0.action.map(replaced.contains) == true })
        record("menus: Help holds Send Feedback", item("Send Feedback…")?.isEnabled == true)
        record("menus: the app menu holds the gift item", item("\(Gift.title)…")?.isEnabled == true)

        let shown = BrowserToolbar.isShown
        let toolbarBefore = seen("Show Toolbar", "Hide Toolbar")
        fire(item("Show Toolbar", "Hide Toolbar"))
        await settle { item(shown ? "Show Toolbar" : "Hide Toolbar") != nil }
        record(
            "menus: Show Toolbar fires and then reads Hide",
            BrowserToolbar.isShown != shown && item(shown ? "Show Toolbar" : "Hide Toolbar") != nil,
            "before \(toolbarBefore), after \(seen("Show Toolbar", "Hide Toolbar")), shown \(shown)→\(BrowserToolbar.isShown)")
        fire(item("Show Toolbar", "Hide Toolbar"))
        await settle { BrowserToolbar.isShown == shown }

        let collapsed = manager.isSidebarCollapsed
        let sidebarBefore = seen("Show Sidebar", "Hide Sidebar")
        press("s")
        await settle { item(collapsed ? "Hide Sidebar" : "Show Sidebar") != nil }
        record(
            "menus: ⌘S hides the focused window's sidebar and the item then reads Show",
            manager.isSidebarCollapsed != collapsed
                && item(collapsed ? "Hide Sidebar" : "Show Sidebar") != nil,
            "before \(sidebarBefore), after \(seen("Show Sidebar", "Hide Sidebar")), collapsed \(collapsed)→\(manager.isSidebarCollapsed)")
        press("s")
        await settle { manager.isSidebarCollapsed == collapsed }

        let panes = (0..<2).map { _ in manager.newTab(url: URL(string: "about:blank"), select: false) }
        let split = manager.createSplit(panes, anchor: panes[0])
        await settle { item("Add Split Pane")?.isEnabled == true }
        fire(item("Add Split Pane"))
        let tiled = split.map(manager.currentSpace.tabs(in:)) ?? []
        let added = manager.selectedTab
        record(
            "menus: Add Split Pane adds a blank pane to the split shown",
            split?.leafCount == 3 && manager.displayedSplitGroup === split
                && tiled.contains { $0 === added } && !panes.contains { $0 === added },
            "\(split?.leafCount ?? 0) panes, \(seen("Add Split Pane"))")
        await settle { manager.isCommandBarVisible }
        for tab in tiled + panes { manager.close(tab) }
        manager.isCommandBarVisible = false

        let space = manager.currentSpace
        let page = manager.newTab(url: nil, opensBar: false)
        for path in ["one", "two"] {
            let url = URL(string: "https://menus.selftest.example/\(path)")!
            page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<title>Menus</title>")
            await settle { !page.webView.isLoading && page.url == url }
        }
        await settle { item("Back")?.isEnabled == true }
        let unlocked = seen("Reload Page", "Back")
        // the browser's own window shut: nothing may reach the system sheet
        let check = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        space.requiresUnlock = true
        await settle { item("Reload Page")?.isEnabled == false }
        record(
            "menus: Reload, Back and Forward are off behind a locked space",
            SpaceLock.shared.isLocked(space) && unlocked == "Reload Page=on,Back=on"
                && ["Reload Page", "Reload from Origin", "Back", "Forward"].allSatisfy { item($0)?.isEnabled == false },
            "before \(unlocked), locked \(seen("Reload Page", "Reload from Origin", "Back", "Forward"))")
        let pageItems = ["Copy Clean Link", "Print…", "Translate Page", "Mini-Player"]
        record(
            "menus: page commands (link, print, translate, PiP) are off behind a locked space",
            pageItems.allSatisfy { item($0)?.isEnabled == false },
            seen("Copy Clean Link", "Print…", "Translate Page", "Mini-Player"))
        space.requiresUnlock = false
        OwnerUnlock.check = check
        // each menu last read with its item off, as opening it then leaves it: the event path, not
        // `press`, so the shortcut meets what a real key meets
        func shortcut(_ key: String) async {
            NSApp.activate(ignoringOtherApps: true)
            becomeKey(main)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: main.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: 0
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        await shortcut("[")
        await settle { page.url?.lastPathComponent == "one" }
        let back = page.url?.lastPathComponent ?? "nil"
        manager.isFindBarVisible = false
        try? await Task.sleep(for: .milliseconds(200))
        NSApp.mainMenu.map(AppDelegate.refresh)
        manager.isFindBarVisible = true
        let finds = manager.findNextRequest
        await shortcut("g")
        await settle { manager.findNextRequest > finds }
        let found = manager.findNextRequest - finds
        manager.isFindBarVisible = false
        let blank = manager.newTab(url: nil)
        try? await Task.sleep(for: .milliseconds(200))
        NSApp.mainMenu.map(AppDelegate.refresh)
        blank.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://menus.selftest.example/zoom")!), responseHTML: "<title>Zoom</title>")
        await settle { !blank.webView.isLoading && blank.url != nil }
        let zoom = blank.webView.pageZoom
        await shortcut("+")
        await settle { blank.webView.pageZoom > zoom }
        record(
            "menus: a shortcut works once its item is on though its menu was last open while off: Back after unlock, Find Next, Zoom In",
            back == "one" && found == 1 && blank.webView.pageZoom > zoom,
            "back to \(back), find next \(found), zoom \(zoom)→\(blank.webView.pageZoom), refresh \(ContinuousClock().measure { for _ in 0..<20 { NSApp.mainMenu.map(AppDelegate.refresh) } } / 20)")
        // keyCodes 0x1E (]), 0x18 (=) and 0x14 (3) on ANSI
        func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: main.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)
        }
        func tabItem(_ event: NSEvent?) -> String? {
            guard let event, let menu = NSApp.mainMenu else { return nil }
            return AppDelegate.keyItem(in: AppDelegate.refresh(menu, for: event), for: event).map { $0.0.items[$0.1].title }
        }
        let next = tabItem(key(0x1E, "]", [.command, .shift]))
        let dvorak = tabItem(key(0x18, "]", [.command, .shift]))
        record(
            "menus: the ] key with ⇧⌘ is Next Tab from the key monitor, the = key typing ] is not",
            next == "Next Tab" && dvorak == nil, "] key \(next ?? "nil"), = key \(dvorak ?? "nil")")
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let modal = NSApp.beginModalSession(for: panel)
        let underModal = tabItem(key(0x1E, "]", [.command, .shift]))
        NSApp.endModalSession(modal)
        panel.close()
        becomeKey(main)
        record("menus: ⇧⌘] switches no tab under a modal panel", underModal == nil, underModal ?? "")
        let holders = key(0x14, "3", .control).flatMap { event in NSApp.mainMenu.map { AppDelegate.refresh($0, for: event) } } ?? []
        record(
            "menus: ⌃3 refreshes only menus with a ⌃3 item, or every menu, never ⌘3's or ⌃⇧3's alone",
            holders.allSatisfy { $0.items.contains { $0.keyEquivalent == "3" && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .control } },
            holders.map(\.title).joined(separator: ", "))
        blank.resetZoom()
        manager.close(blank)
        manager.close(page)

        let selected = manager.currentSpace.selectedTabID
        manager.currentSpace.selectedTabID = nil
        becomeKey(main)
        await settle { item("Close Tab") != nil }
        record(
            "menus: with no tab selected ⌘W still reads Close Tab, and ⇧⌘W is Close Window",
            item("Close Tab")?.keyEquivalentModifierMask == .command
                && item("Close Window")?.keyEquivalentModifierMask == [.command, .shift],
            seen("Close Tab", "Close Window"))
        if main.isKeyWindow {
            press("w")
            try? await Task.sleep(for: .milliseconds(300))
            record("menus: ⌘W with no tab selected leaves the window up", main.isVisible)
        } else {
            note("menus: pressing ⌘W with no tab selected skipped (the window isn't key)")
        }
        manager.currentSpace.selectedTabID = selected

        let matchStyle = item("Paste and Match Style")
        record(
            "menus: ⇧⌘V is Paste and Match Style",
            matchStyle?.keyEquivalent == "v" && matchStyle?.keyEquivalentModifierMask == [.command, .shift],
            "\(seen("Paste and Match Style")) key \(matchStyle?.keyEquivalent ?? "-") mask \(matchStyle?.keyEquivalentModifierMask.rawValue ?? 0)")
        let editor = manager.newTab(url: nil)
        await load(
            editor,
            html: """
                <div id=e contenteditable></div><script>
                window.__keys = ""; window.__types = "none";
                e.addEventListener("keydown", (k) => { if (k.key.toLowerCase() === "v") __keys += k.shiftKey ? "⇧V" : "V"; });
                e.addEventListener("paste", (p) => { __types = [...p.clipboardData.types].join(","); });
                e.focus();
                </script>
                """)
        becomeKey(main)
        await settle { editor.webView.window === main }
        if main.isKeyWindow, editor.webView.window === main {
            main.makeFirstResponder(editor.webView)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString("<b>styled</b>", forType: .html)
            pasteboard.setString("styled", forType: .string)
            // through the web view, as a person's keys go, with the item gone as while SwiftUI rebuilds the menu
            let gone = item("Paste and Match Style")
            let holder = gone?.menu
            let slot = gone.flatMap { holder?.index(of: $0) } ?? -1
            if let gone, slot >= 0 { holder?.removeItem(gone) }
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: main.windowNumber, context: nil,
                characters: "v", charactersIgnoringModifiers: "V", isARepeat: false, keyCode: 9)
            {
                _ = editor.webView.performKeyEquivalent(with: event)
            }
            var result = ""
            await Self.settle {
                result = (try? await editor.webView.evaluateJavaScript(
                    "[__keys, __types, e.innerHTML].join('|')")) as? String ?? ""
                return result.hasSuffix("|styled")
            }
            if let gone, slot >= 0, gone.menu == nil { holder?.insertItem(gone, at: min(slot, holder?.numberOfItems ?? 0)) }
            record("menus: ⇧⌘V reaches the page, then pastes plain text", result == "⇧V|text/plain|styled", result)
        } else {
            note("menus: ⇧⌘V in a page skipped (the window isn't key)")
        }
        manager.close(editor)

        // Navigate opened for real over a Scout writes its items for the Scout; no test refresh in between
        func pressOne() async -> Bool {
            manager.isCommandBarVisible = true
            manager.commandBarScope = nil
            try? await Task.sleep(for: .milliseconds(300))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: main.windowNumber, context: nil, characters: "1", charactersIgnoringModifiers: "1",
                    isARepeat: false, keyCode: 18
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            await settle { manager.commandBarScope == .tabs }
            let picked = manager.commandBarScope == .tabs
            manager.commandBarScope = nil
            manager.isCommandBarVisible = false
            return picked
        }
        let navigate = NSApp.mainMenu?.items.first { $0.title == "Navigate" }?.submenu
        func tabOne() -> String {
            navigate?.items.first { $0.title == "Go to Tab" }?.submenu?.items.first.map { $0.isEnabled ? "on" : "off" } ?? "missing"
        }
        let control = await pressOne()
        let opened = ScoutWindow.open(URL(string: "https://example.com")!)
        try? await Task.sleep(for: .milliseconds(800))
        becomeKey(opened)
        await settle { BrowserWindows.shared.current?.kind == .scout }
        try? await Task.sleep(for: .milliseconds(800))
        navigate?.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.5, inModes: [.eventTracking])
        _ = navigate?.popUp(positioning: nil, at: NSPoint(x: opened.frame.midX, y: opened.frame.midY), in: nil)
        let inScout = tabOne()
        opened.performClose(nil)
        becomeKey(main)
        await settle { BrowserWindows.shared.current === manager && main.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(300))
        let inBrowser = tabOne()
        let picked = await pressOne()
        record(
            "menus: Navigate opened over a Scout, then the Scout closed, leaves ⌘1 live in the browser window",
            control && picked,
            "⌘1 before \(control), Tab 1 \(inScout) in the Scout, \(inBrowser) back in the browser, ⌘1 picked Tabs \(picked)")

        let scout = ScoutWindow.open(URL(string: "https://example.com")!)
        try? await Task.sleep(for: .milliseconds(800))
        becomeKey(scout)
        await settle { item("New Space…")?.isEnabled == false }
        record(
            "menus: in Scout, the commands for a tab list are off and ⌘W reads Close Window",
            item("New Tab…")?.isEnabled == false && item("Hide Sidebar", "Show Sidebar")?.isEnabled == false
                && item("Split View", "Unsplit")?.isEnabled == false && item("Tab 1")?.isEnabled == false
                && item("Close Window") != nil && item("Close Tab") == nil,
            [
                "key=\(scout.isKeyWindow) current=\(BrowserWindows.shared.current?.kind == .scout)",
                seen("New Space…"), seen("New Tab…"), seen("Hide Sidebar", "Show Sidebar"),
                seen("Split View", "Unsplit"), seen("Tab 1"), seen("Close Window", "Close Tab"),
            ].joined(separator: " "))
        scout.close()

        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        defer { defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey) }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let opener = IncognitoWindow.openWindow != nil
        IncognitoWindow.open()
        var window: NSWindow?
        await settle {
            window = NSApp.windows.first { BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return window != nil
        }
        guard let window, let incognito = BrowserWindows.shared.manager(for: window) else {
            let new = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }
            return record(
                "menus: an incognito window opens", false,
                "waited 3s for a registered incognito window; opener=\(opener), new windows: "
                    + new.map { "\(type(of: $0)) visible=\($0.isVisible) registered=\(BrowserWindows.shared.manager(for: $0) != nil)" }
                    .joined(separator: ", "))
        }
        let tab = incognito.newTab(url: URL(string: "about:blank"), select: true)
        incognito.isCommandBarVisible = false
        let mainPinned = manager.selectedTab?.isPinned
        let focus = "key=\(window.isKeyWindow) active=\(NSApp.isActive)"
        becomeKey(window)
        await settle { item("New Space…")?.isEnabled == false && item("Pin Tab")?.isEnabled == true }
        // menus still on the browser window would pin the user's own tab
        if item("New Space…")?.isEnabled == false { press("d") }
        record(
            "menus: ⌘D in an incognito window pins its tab, not the browser's",
            tab.isPinned && manager.selectedTab?.isPinned == mainPinned,
            "\(focus) \(seen("New Space…")) \(seen("Pin Tab", "Unpin Tab"))")
        // ⌘W acts on NSApp.keyWindow, which an app macOS declined to activate has none of
        if window.isKeyWindow {
            let second = incognito.newTab(url: URL(string: "about:blank"), select: true)
            press("w")
            await settle { !incognito.currentSpace.tabs.contains { $0 === second } }
            record(
                "menus: ⌘W in an incognito window closes its tab, not the window",
                window.isVisible && incognito.currentSpace.tabs.count == 1
                    && !incognito.currentSpace.tabs.contains { $0 === second },
                "visible=\(window.isVisible) tabs=\(incognito.currentSpace.tabs.count)")
        } else {
            note("menus: ⌘W in an incognito window skipped (the window isn't key: \(focus))")
        }
        window.close()

        // a link launch that shows only Scout leaves no browser window to lend its opener
        let lent = IncognitoWindow.openWindow
        IncognitoWindow.openWindow = nil
        IncognitoWindow.open()
        var unlent: NSWindow?
        await settle {
            unlent = NSApp.windows.first { $0.isVisible && BrowserWindows.shared.manager(for: $0)?.kind == .incognito }
            return unlent != nil
        }
        let browser = await Scripting.openWindow(incognito: false)
        IncognitoWindow.openWindow = lent
        record(
            "menus: with no browser window's opener, incognito and new windows still open",
            unlent != nil && browser != nil, "incognito=\(unlent != nil) browser=\(browser != nil)")
        unlent?.close()
        if let browser { BrowserWindows.shared.window(of: browser)?.close() }
        becomeKey(main)
    }
}
#endif
