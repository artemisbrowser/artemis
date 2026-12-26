// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// ⌃1–⌃9 typed into the window select spaces 1–9, with and without a split shown,
    /// and ⌃⇧1–⌃⇧3 focus a shown split's panes
    static func testSpaceDigits(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("space digits: the window is up", false)
        }
        let origin = manager.currentSpace
        var made: [Space] = []
        var tabs: [BrowserTab] = []
        defer {
            for tab in tabs { manager.close(tab) }
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin, animatePosition: false)
        }
        func make() -> Space {
            let space = manager.createSpace(
                name: "Digit \(manager.spaces.count + 1)", icon: "🔢", appearance: origin.appearance, profileID: origin.profileID)
            manager.isCommandBarVisible = false
            made.append(space)
            return space
        }
        becomeKey(window)
        // ANSI keyCodes of the digit row, 1 to 9
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        let shifted = Array("!@#$%^&*(")
        func type(_ digit: Int, _ modifiers: NSEvent.ModifierFlags) {
            let typed = modifiers.contains(.shift) ? String(shifted[digit - 1]) : "\(digit)"
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: typed, charactersIgnoringModifiers: typed,
                    isARepeat: false, keyCode: codes[digit - 1]
                ).map { NSApp.sendEvent($0) }
            }
        }
        var fired: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) {
            note in
            let title = (note.userInfo?["MenuItem"] as? NSMenuItem)?.title ?? "?"
            MainActor.assumeIsolated { fired.append(title) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        func index() -> Int? { manager.spaces.firstIndex { $0 === manager.currentSpace } }
        // menus rebuild lazily: a key typed the moment a space or split appears can meet last build's items
        func current(_ title: String) async {
            await settle {
                guard let menu = NSApp.mainMenu else { return false }
                AppDelegate.refresh(menu)
                return AppDelegate.menus(in: menu).flatMap(\.items).contains { $0.title == title && $0.isEnabled }
            }
        }
        func sweep(from start: Int) async -> [String] {
            var missed: [String] = []
            for digit in 1...9 where digit - 1 != start {
                manager.selectSpace(at: start, animatePosition: false)
                await settle(.milliseconds(500)) { index() == start }
                fired = []
                type(digit, .control)
                await settle(.milliseconds(500)) { index() == digit - 1 }
                if index() != digit - 1 {
                    missed.append("⌃\(digit) → space \(index().map { "\($0 + 1)" } ?? "none"), sent \(fired.isEmpty ? "nothing" : fired.joined(separator: "+"))")
                }
            }
            return missed
        }
        // a space made in the creator, its ⌃N pressed 2 s later from another space, no menu opened in between
        func fresh() async -> String {
            guard manager.spaces.count < codes.count else { return "\(manager.spaces.count) spaces, no digit left for a new one" }
            await current(manager.spaces[manager.spaces.count - 1].name)
            let back = manager.currentSpace
            manager.isSpaceCreatorVisible = true
            try? await Task.sleep(for: .milliseconds(300))
            let space = make()
            manager.isSpaceCreatorVisible = false
            manager.selectSpace(back, animatePosition: false)
            try? await Task.sleep(for: .seconds(2))
            let digit = manager.spaces.count
            fired = []
            type(digit, .control)
            await settle(.milliseconds(500)) { manager.currentSpace === space }
            return manager.currentSpace === space
                ? "" : "⌃\(digit) → space \(index().map { "\($0 + 1)" } ?? "none"), sent \(fired.isEmpty ? "nothing" : fired.joined(separator: "+"))"
        }
        var early = "\(manager.spaces.count) spaces at the start: \(manager.spaces.map(\.name).joined(separator: ", "))"
        if manager.spaces.count < 4 { early = await fresh() }
        record("space digits: a new space answers its ⌃1–⌃4 two seconds on, no menu opened", early.isEmpty, early)
        while manager.spaces.count < 4 { _ = make() }
        let late = await fresh()
        record("space digits: a new space answers its ⌃5–⌃9 two seconds on, no menu opened", late.isEmpty, late)
        while manager.spaces.count < 9 { _ = make() }
        await current(manager.spaces[8].name)
        let bare = await sweep(from: 1)
        record("space digits: ⌃1–⌃9 select spaces 1–9", bare.isEmpty, bare.joined(separator: "; "))

        manager.selectSpace(at: 0, animatePosition: false)
        tabs = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        manager.isCommandBarVisible = false
        guard let group = manager.createSplit(tabs) else { return record("space digits: a split opens", false) }
        manager.selectedTabID = tabs[0].id
        await settle { manager.unlockedSplitGroup != nil }
        let split = await sweep(from: 0)
        record("space digits: ⌃2–⌃9 select spaces 2–9 from a shown split", split.isEmpty, split.joined(separator: "; "))

        manager.selectSpace(at: 0, animatePosition: false)
        manager.selectedTabID = group.tabIDs[0]
        await settle { manager.unlockedSplitGroup != nil }
        await current("Focus Pane 2")
        var panes: [String] = []
        for digit in [2, 3, 1] {
            fired = []
            type(digit, [.control, .shift])
            await settle(.milliseconds(500)) { manager.selectedTabID == group.tabIDs[digit - 1] }
            if manager.selectedTabID != group.tabIDs[digit - 1] || index() != 0 {
                panes.append("⌃⇧\(digit) → space \(index().map { "\($0 + 1)" } ?? "none") pane \(group.tabIDs.firstIndex(of: manager.selectedTabID ?? UUID()).map { "\($0 + 1)" } ?? "none"), sent \(fired.isEmpty ? "nothing" : fired.joined(separator: "+"))")
            }
        }
        record("space digits: ⌃⇧1–⌃⇧3 focus a split's panes and stay in its space", panes.isEmpty, panes.joined(separator: "; "))

        manager.selectSpace(at: 1, animatePosition: false)
        await settle(.milliseconds(500)) { index() == 1 }
        fired = []
        type(3, [.control, .shift])
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "space digits: ⌃⇧3 with no split shown selects no space", index() == 1,
            "on space \(index().map { "\($0 + 1)" } ?? "none"), sent \(fired.isEmpty ? "nothing" : fired.joined(separator: "+"))")
    }
}
#endif
