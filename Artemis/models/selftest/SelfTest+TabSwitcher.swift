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
    static func testTabSwitcher(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("switcher: the browser window is up", false)
        }
        becomeKey(window)
        let switcher = manager.tabSwitcher
        let previous = manager.selectedTabID
        var tabs: [BrowserTab] = []
        defer {
            switcher.cancel()
            switcher.controlOverride = nil
            for tab in tabs { manager.close(tab) }
            manager.selectedTabID = previous
        }
        let colours = ["#e8553d", "#3d8be8", "#3dbf6e", "#e8b83d"]
        for (index, colour) in colours.enumerated() {
            let tab = manager.newTab(select: false)
            tabs.append(tab)
            await load(tab, html: "<title>Switch \(index)</title><body style='background:\(colour)'><h1>\(index)</h1></body>")
        }
        // visited in order, so the most recent first is 3, 2, 1, 0
        for tab in tabs {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .milliseconds(20))
        }
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)
            else { return }
            NSApp.sendEvent(event)
        }
        func letGo() {
            guard let event = NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)
            else { return }
            NSApp.sendEvent(event)
        }
        func tabKey() { key(48, "\t", .control) }
        func backKey() { key(48, "\t", [.control, .shift]) }
        func reset() async {
            manager.selectedTabID = tabs[3].id
            try? await Task.sleep(for: .milliseconds(20))
        }

        press("\t", .control)
        record(
            "switcher: the menu's ⌃⇥ with ⌃ already up flips to the last tab",
            manager.selectedTabID == tabs[2].id && !switcher.isActive && !switcher.isShown,
            manager.selectedTab?.displayTitle ?? "nil")
        await reset()

        switcher.controlOverride = true
        switcher.begin()
        let wasActive = switcher.isActive
        letGo()
        try? await Task.sleep(for: TabSwitcher.reveal * 2)
        record(
            "switcher: a held ⌃⇥ let go before the cards show flips with no panel",
            wasActive && manager.selectedTabID == tabs[2].id && !switcher.isShown && !switcher.isActive,
            manager.selectedTab?.displayTitle ?? "nil")
        await reset()

        switcher.begin()
        switcher.controlOverride = false
        try? await Task.sleep(for: TabSwitcher.reveal * 2)
        record(
            "switcher: ⌃ let go where the monitor never saw it flips with no panel",
            manager.selectedTabID == tabs[2].id && !switcher.isShown && !switcher.isActive,
            manager.selectedTab?.displayTitle ?? "nil")
        switcher.controlOverride = true
        await reset()

        switcher.begin()
        await settle(.seconds(1)) { switcher.isShown }
        let order = switcher.cards.prefix(4).map(\.id)
        record(
            "switcher: held, the cards show most recent first with the last tab selected",
            switcher.isShown && order == tabs.reversed().map(\.id) && switcher.selection == 1,
            "\(switcher.cards.prefix(4).map(\.displayTitle)) at \(switcher.selection)")
        await settle { switcher.frames[tabs[3].id] != nil }
        record("switcher: the page on screen gets a snapshot", switcher.frames[tabs[3].id] != nil)
        await settle(.seconds(1)) { switcher.frames[tabs[0].id] != nil }
        record("switcher: a loaded page off screen gets one too", switcher.frames[tabs[0].id] != nil)
        tabKey()
        let afterOne = switcher.selection
        tabKey()
        record("switcher: ⇥ steps forward", afterOne == 2 && switcher.selection == 3, "\(afterOne), \(switcher.selection)")
        backKey()
        record("switcher: ⇧⇥ steps back", switcher.selection == 2, "\(switcher.selection)")
        backKey()
        backKey()
        backKey()
        record(
            "switcher: back past the first card wraps to the last",
            switcher.selection == switcher.cards.count - 1, "\(switcher.selection) of \(switcher.cards.count)")
        tabKey()
        record("switcher: and forward past the last wraps to the first", switcher.selection == 0)
        tabKey()
        tabKey()
        let chosen = switcher.cards[switcher.selection].id
        record("switcher: stepping leaves the window on its tab", manager.selectedTabID == tabs[3].id)
        letGo()
        record(
            "switcher: letting go of ⌃ switches to the selected card",
            chosen == tabs[1].id && manager.selectedTabID == tabs[1].id && !switcher.isActive && !switcher.isShown,
            manager.selectedTab?.displayTitle ?? "nil")
        record("switcher: the snapshots go with the cards", switcher.frames.isEmpty, "\(switcher.frames.count) left")
        await reset()

        switcher.begin()
        await settle(.seconds(1)) { switcher.isShown }
        tabKey()
        key(53, "\u{1b}", .control)
        record(
            "switcher: Esc puts the cards away and stays on the tab",
            manager.selectedTabID == tabs[3].id && !switcher.isActive && !switcher.isShown)
        letGo()
        record("switcher: and letting go of ⌃ after it does nothing", manager.selectedTabID == tabs[3].id)

        switcher.begin()
        await settle(.seconds(1)) { switcher.isShown }
        switcher.pick(3)
        record("switcher: a clicked card is switched to", manager.selectedTabID == tabs[0].id && !switcher.isActive)
        await reset()

        switcher.begin()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        letGo()
        record(
            "switcher: the window losing focus puts it away",
            !switcher.isActive && manager.selectedTabID == tabs[3].id)

        switcher.begin()
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        record(
            "switcher: the app going to the background puts it away",
            !switcher.isActive && manager.selectedTabID == tabs[3].id)

        var last = manager.recentTabs.first?.id
        switcher.begin()
        await settle(.seconds(1)) { switcher.isShown }
        switcher.controlOverride = false
        try? await Task.sleep(for: TabSwitcher.poll * 3)
        record(
            "switcher: ⌃ let go with no key event still switches",
            manager.selectedTabID == last && !switcher.isShown && !switcher.isActive,
            manager.selectedTab?.displayTitle ?? "nil")
        switcher.controlOverride = true
        await reset()

        // dismissed in the same turn the snapshots are asked for, so every one lands late
        @MainActor final class Shown { var live = true, capturable = 0 }
        let shown = Shown()
        withObservationTracking { _ = switcher.isShown } onChange: {
            Task { @MainActor in
                guard shown.live else { return }
                shown.capturable = switcher.cards.count { $0.pendingURL == nil && !$0.isHibernated }
                switcher.cancel()
            }
        }
        switcher.begin()
        try? await Task.sleep(for: .seconds(1))
        shown.live = false
        record(
            "switcher: a snapshot landing after the cards go is dropped",
            shown.capturable > 0 && !switcher.isShown && switcher.frames.isEmpty,
            "\(shown.capturable) asked, \(switcher.frames.count) stored")

        await reset()
        window.makeFirstResponder(tabs[3].webView)
        switcher.controlOverride = false
        last = manager.recentTabs.first?.id
        // straight to the page, where a key window sends it first
        if let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
        {
            _ = tabs[3].webView.performKeyEquivalent(with: event)
        }
        await settle(.seconds(2)) { manager.selectedTabID == last }
        record(
            "switcher: ⌃⇥ with the page holding focus flips to the last tab",
            manager.selectedTabID == last && !switcher.isActive,
            manager.selectedTab?.displayTitle ?? "nil")
        switcher.controlOverride = true

        await testTabSwitcherAcrossSpaces(manager: manager, window: window)

        final class KeyStandIn: NSWindow {
            override var isKeyWindow: Bool { true }
        }
        let other = KeyStandIn(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        last = manager.recentTabs.first?.id
        switcher.begin()
        record(
            "switcher: with another window key it flips with no cards",
            NSApp.windows.contains(other) && !switcher.isActive && manager.selectedTabID == last,
            manager.selectedTab?.displayTitle ?? "nil")
        other.close()
        note("untested: a real pointer click on a card, which needs the panel under a held ⌃")
    }
}
#endif
