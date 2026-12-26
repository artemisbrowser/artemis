// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// ⌘⌥N: the ⌘T bar itself in a panel, the window's own rows left out, opening what you pick in Scout
    static func testQuickLaunch(manager: TabManager) async {
        guard let main = BrowserWindows.shared.window(of: manager) else { return record("launcher: a browser window", false) }
        let host = "qwyxlaunch.selftest.example"
        let tab = manager.newTab(url: URL(string: "https://\(host)/")!, select: false)
        defer { manager.close(tab) }

        let bar = CommandBarEngine(manager: manager)
        let launcher = CommandBarEngine(manager: manager, launcher: true)
        func kinds(_ engine: CommandBarEngine, _ inputs: [String]) -> Set<String> {
            Set(inputs.flatMap { engine.items(input: $0, scope: nil, textHits: [], suggestions: []) }.map { item in
                switch item.kind {
                case .tab: "tab"
                case .space: "space"
                case .action: "command"
                case .closed: "closed"
                case .scope: "scope"
                default: "page"
                }
            })
        }
        let inputs = ["qwyxlaunch", "settings", "@", manager.currentSpace.name]
        let barKinds = kinds(bar, inputs), launcherKinds = kinds(launcher, inputs)
        record(
            "launcher: lists no open tabs, spaces, closed tabs, commands or scopes, where ⌘T lists them for the same input",
            barKinds.isSuperset(of: ["tab", "command", "scope"]) && launcherKinds.isDisjoint(with: ["tab", "space", "command", "closed", "scope"]),
            "⌘T \(barKinds.sorted()), launcher \(launcherKinds.sorted())")
        let literal = ["qwyxlaunch.selftest.example/x", "qwyx launcher words", "45*8"]
        let rows = literal.map { launcher.items(input: $0, scope: nil, textHits: [], suggestions: []) }
        let barRow0 = literal.map { bar.items(input: $0, scope: nil, textHits: [], suggestions: []).first?.id }
        let address = rows[0].first?.url?.absoluteString == "https://\(host)/x"
        let search = { if case .search(literal[1])? = rows[1].first?.kind { true } else { false } }()
        let sum = rows[2].prefix(2).contains { if case .answer = $0.kind { $0.title.contains("360") } else { false } }
        record(
            "launcher: row 0 is ⌘T's, the completed host or else the input read literally",
            launcher.autofill(for: "qw")?.host == host && bar.autofill(for: "qw")?.host == host
                && address && search && sum && !barRow0.contains(nil) && rows.map { $0.first?.id } == barRow0,
            "completion \(launcher.autofill(for: "qw")?.host ?? "none"), row 0 \(rows.map { $0.first?.title ?? "none" }), "
                + "⌘T \(barRow0.map { $0 ?? "none" })")
        var barTime: TimeInterval = 0, launcherTime: TimeInterval = 0
        for _ in 0..<20 {
            var started = Date()
            _ = bar.items(input: "zep", scope: nil, textHits: [], suggestions: [])
            barTime += Date().timeIntervalSince(started)
            started = Date()
            _ = launcher.items(input: "zep", scope: nil, textHits: [], suggestions: [])
            launcherTime += Date().timeIntervalSince(started)
        }
        record(
            "perf: the launcher's keystroke results under 12ms, as ⌘T's",
            launcherTime / 20 * 1000 < 12,
            String(format: "launcher %.2f ms, ⌘T %.2f ms", launcherTime / 20 * 1000, barTime / 20 * 1000))

        // the real panel, typed into a character at a time
        becomeKey(main)
        try? await Task.sleep(for: .milliseconds(300))
        let managers = BrowserWindows.shared.allManagers.count
        let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        QuickLaunch.toggle()
        guard let panel = QuickLaunch.panel else { return record("launcher: ⌘⌥N opens the command bar in launcher mode", false, "no panel") }
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        try? await Task.sleep(for: .milliseconds(150))
        record(
            "launcher: ⌘⌥N opens the command bar in launcher mode, over the screen under the pointer, its field taking the keyboard",
            QuickLaunch.isShown && (panel.contentView as? CommandBarHost)?.launcher == true && barHasKeyboard(panel)
                && panel.frame == pointer?.visibleFrame,
            "key \(panel.isKeyWindow), keyboard \(barHasKeyboard(panel)), frame \(panel.frame) on \(pointer?.visibleFrame ?? .zero)")
        record("launcher: opening it mints no browser window", BrowserWindows.shared.allManagers.count == managers)
        let barHost = panel.contentView as? CommandBarHost
        func placed() -> String { "bar \(barHost?.barRect ?? .zero) in \(panel.frame)" }
        let bar0 = barHost?.barRect ?? .zero
        record(
            "launcher: opened over Artemis, the bar sits centred where ⌘T's would",
            bar0 != .zero && abs(bar0.midX - panel.frame.width / 2) <= 1 && abs(bar0.minY - panel.frame.height * 0.2) <= 1,
            placed())

        func field() -> NSTextView? { panel.firstResponder as? NSTextView }
        func type(_ text: String) async {
            guard let field = field() else { return }
            field.insertText(text, replacementRange: field.selectedRange())
            try? await Task.sleep(for: .milliseconds(150))
        }
        await type("q")
        await settle { field()?.string == "q" }
        try? await Task.sleep(for: .milliseconds(300))
        await type("w")
        await settle { field()?.string == host }
        record(
            "launcher: typing a host autofills row 0 as ⌘T does, the rest selected",
            field()?.string == host && field()?.selectedRange() == NSRange(location: 2, length: host.count - 2),
            "\(field()?.string ?? "no field") \(field().map { NSStringFromRange($0.selectedRange()) } ?? "")")

        // a Scout's page is window-local, so only the spaces' tabs count
        let tabs = manager.spaces.flatMap(\.tabs).count
        let known = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        field()?.insertNewline(nil)
        let scout = await scoutArrival(after: known)
        record(
            "launcher: ↵ opens the pick in a Scout window, never in the browser's tabs, and the bar goes",
            BrowserWindows.shared.manager(for: scout ?? panel)?.selectedTab?.lastAttemptedURL?.host() == host
                && manager.spaces.flatMap(\.tabs).count == tabs && !QuickLaunch.isShown,
            "scout \(scout != nil), browser tabs \(tabs) → \(manager.spaces.flatMap(\.tabs).count), shown \(QuickLaunch.isShown)")
        scout?.performClose(nil)
        await settle { !panel.isVisible }
        try? await Task.sleep(for: .milliseconds(500))

        // AppKit gives the keyboard back itself only once the panel orders out, after its close animation
        final class KeyOnly: NSWindow { override var canBecomeMain: Bool { false } }
        let held = KeyOnly(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        held.isReleasedWhenClosed = false
        becomeKey(main)
        try? await Task.sleep(for: .milliseconds(300))
        held.makeKeyAndOrderFront(nil)
        await settle { held.isKeyWindow && main.isMainWindow }
        QuickLaunch.toggle()
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        if let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53)
        {
            panel.sendEvent(escape)
        }
        await settle { !QuickLaunch.isShown }
        let (atOnce, closing) = (held.isKeyWindow, panel.isVisible)
        await settle { !panel.isVisible }
        record(
            "launcher: esc closes it and gives the keyboard back to the window that had it at once, not after the fade",
            atOnce && !QuickLaunch.isShown && !panel.isVisible && held.isKeyWindow && main.isMainWindow,
            "key at once \(atOnce) while the panel is still up \(closing), shown \(QuickLaunch.isShown), "
                + "visible \(panel.isVisible), that window key \(held.isKeyWindow), "
                + "browser main \(main.isMainWindow), key \(NSApp.keyWindow?.className ?? "none")")
        held.close()
        becomeKey(main)
        try? await Task.sleep(for: .milliseconds(300))

        // dispatched as AppKit does a key equivalent: the key window first, then the main menu
        func keyDown(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code)
        }
        func keyEquivalent(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> String {
            guard let event = keyDown(key, code, modifiers), let menu = NSApp.mainMenu else { return "no event" }
            _ = AppDelegate.refresh(menu, for: event)
            if panel.performKeyEquivalent(with: event) { return "panel" }
            return menu.performKeyEquivalent(with: event) ? "menu" : "nothing"
        }
        let added = (0..<2).map {
            manager.newTab(url: URL(string: "https://qwyxkeys.selftest.example/\($0)"), select: false, opensBar: false)
        }
        let today = manager.currentSpace.todayTabs.count
        let selected = manager.currentSpace.selectedTabID
        manager.currentSpace.selectedTabID = added[0].id
        await navigate(added[0], to: URL(string: "https://qwyxkeys.selftest.example/0")!)
        let zoom = added[0].zoomLevel
        QuickLaunch.toggle()
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        await type("qwyx keys")
        let clear = keyEquivalent("K", 40, [.command, .shift])
        let zoomOut = keyEquivalent("-", 27, .command)
        try? await Task.sleep(for: .milliseconds(500))
        let selectAll = keyEquivalent("a", 0, .command)
        try? await Task.sleep(for: .milliseconds(150))
        record(
            "launcher: ⇧⌘K and ⌘- never reach the menus, so the browser window behind keeps its tabs and zoom, "
                + "and ⌘A still selects the field's text",
            clear == "panel" && zoomOut == "panel" && manager.currentSpace.todayTabs.count == today
                && added[0].zoomLevel == zoom && QuickLaunch.isShown
                && field()?.selectedRange() == NSRange(location: 0, length: field()?.string.utf16.count ?? -1),
            "⇧⌘K to \(clear), ⌘- to \(zoomOut), ⌘A to \(selectAll), today's tabs \(today) → "
                + "\(manager.currentSpace.todayTabs.count), zoom \(zoom) → \(added[0].zoomLevel), shown \(QuickLaunch.isShown), "
                + "selection \(field().map { NSStringFromRange($0.selectedRange()) } ?? "no field")")
        // 0x1E is ]
        let switchKey = keyDown("]", 0x1E, [.command, .shift])
        let monitor = switchKey.flatMap { event in
            NSApp.mainMenu.flatMap { AppDelegate.keyItem(in: AppDelegate.refresh($0, for: event), for: event) }
        }
        record(
            "launcher: Next Tab's key switches no tab in the window behind",
            monitor == nil && keyEquivalent("]", 0x1E, [.command, .shift]) == "panel"
                && manager.currentSpace.selectedTabID == added[0].id,
            "key monitor's \(monitor.map { $0.0.items[$0.1].title } ?? "nothing"), selected tab kept "
                + "\(manager.currentSpace.selectedTabID == added[0].id)")
        QuickLaunch.toggle()
        await settle { !panel.isVisible }
        if added[0].zoomLevel != zoom { added[0].resetZoom() }
        manager.currentSpace.selectedTabID = selected
        for tab in added where manager.currentSpace.tabs.contains(where: { $0 === tab }) { manager.close(tab) }

        // focused last: a Scout in a profile with another engine; neither engine has a suggest endpoint,
        // so asking for suggestions never leaves the Mac
        let own = manager.currentProfile
        let (ownEngine, ownSuggests, stub) = (own.searchEngine, own.suggestsSearches, WebAnswers.stub)
        (own.searchEngine, own.suggestsSearches, WebAnswers.stub) = (.kagi, true, "http://127.0.0.1:9")
        let other = manager.createProfile(name: "SelfTest Launcher Elsewhere", icon: "person")
        func engineHost(_ engine: SearchEngine) -> String? { engine.searchURL(for: "qwyx")?.host() }
        other.searchEngine = SearchEngine.allCases.first { engineHost($0) != engineHost(.kagi) && !SearchSuggest.supports($0) } ?? .kagi
        let elsewhere = ScoutWindow.open(
            URL(string: "about:blank")!,
            like: Space(name: "Elsewhere", icon: "person", appearance: manager.currentSpace.appearance, profileID: other.id))
        await settle { BrowserWindows.shared.current?.currentProfile === other }
        QuickLaunch.toggle()
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        SearchSuggest.asked = []
        await type("qwyx launcher engine")
        await settle(.seconds(2)) { !SearchSuggest.asked.isEmpty }
        let asked = SearchSuggest.asked
        record(
            "launcher: asks the engine of the profile whose history it lists for suggestions",
            asked.last == own.searchEngine && !asked.contains(other.searchEngine),
            "asked \(asked.map { "\($0)" }), its profile's \(own.searchEngine), the Scout's \(other.searchEngine)")
        try? await Task.sleep(for: .milliseconds(300))
        let beforeSearch = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        field()?.insertNewline(nil)
        let searched = await scoutArrival(after: beforeSearch)
        let searchedHost = searched.flatMap { BrowserWindows.shared.manager(for: $0)?.selectedTab?.lastAttemptedURL?.host() }
        record(
            "launcher: searches with the engine of the profile whose history it lists, not the window focused last",
            searchedHost != nil && searchedHost == engineHost(own.searchEngine) && searchedHost != engineHost(other.searchEngine),
            "searched \(searchedHost ?? "nowhere"), its profile's \(engineHost(own.searchEngine) ?? "none"), "
                + "the Scout's \(engineHost(other.searchEngine) ?? "none")")
        searched?.performClose(nil)
        await settle { searched?.isVisible != true }
        becomeKey(elsewhere)
        await settle { BrowserWindows.shared.current?.currentProfile === other }
        QuickLaunch.toggle()
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        await type("/qwyx/launcher/missing")
        try? await Task.sleep(for: .milliseconds(300))
        let beforePath = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        field()?.insertNewline(nil)
        let pathed = await scoutArrival(after: beforePath)
        let pathHost = pathed.flatMap { BrowserWindows.shared.manager(for: $0)?.selectedTab?.lastAttemptedURL?.host() }
        record(
            "launcher: a path that isn't there searches with that profile's engine too",
            pathHost != nil && pathHost == engineHost(own.searchEngine),
            "searched \(pathHost ?? "nowhere"), its profile's \(engineHost(own.searchEngine) ?? "none"), "
                + "the Scout's \(engineHost(other.searchEngine) ?? "none")")
        pathed?.performClose(nil)
        elsewhere.performClose(nil)
        await settle { pathed?.isVisible != true && !elsewhere.isVisible }
        manager.deleteProfile(other)
        (own.searchEngine, own.suggestsSearches, WebAnswers.stub) = (ownEngine, ownSuggests, stub)
        becomeKey(main)
        try? await Task.sleep(for: .milliseconds(300))

        QuickLaunch.toggle()
        await settle { panel.isKeyWindow }
        QuickLaunch.toggle()
        await settle { !panel.isVisible }
        record("launcher: ⌘⌥N again takes it away", !QuickLaunch.isShown && !panel.isVisible)

        QuickLaunch.toggle()
        try? await Task.sleep(for: .milliseconds(100))
        main.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        record("launcher: focus taken away straight after it opens closes it", !QuickLaunch.isShown,
            "shown \(QuickLaunch.isShown), panel key \(panel.isKeyWindow)")
        if QuickLaunch.isShown { QuickLaunch.toggle() }
        await settle { !panel.isVisible }

        let dir = FileManager.default.temporaryDirectory.appending(path: "ql-corner-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "helper.js")
        try? standIn.write(to: script, atomically: true, encoding: .utf8)
        let standin = Process()
        standin.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        standin.arguments = [
            "-l", "JavaScript", script.path, "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath, dir.path,
        ]
        try? standin.run()
        defer { standin.terminate() }
        for _ in 0..<150 where NSRunningApplication(processIdentifier: standin.processIdentifier)?.activationPolicy != .regular {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let app = NSRunningApplication(processIdentifier: standin.processIdentifier) { NSApp.yieldActivation(to: app) }
        try? "front".write(to: dir.appending(path: "1"), atomically: true, encoding: .utf8)
        await settle(.seconds(15)) { FileManager.default.fileExists(atPath: dir.appending(path: "1.done").path) && !NSApp.isActive }
        let behind = NSWorkspace.shared.frontmostApplication?.processIdentifier == standin.processIdentifier
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        QuickLaunch.toggle()
        await settle(.seconds(6)) { panel.isKeyWindow && barHasKeyboard(panel) }
        try? await Task.sleep(for: .milliseconds(150))
        let bar1 = barHost?.barRect ?? .zero
        record(
            "launcher: opened over another app, the bar sits in the top right of the screen under the pointer, clear of the menu bar",
            behind && panel.frame == screen?.visibleFrame && bar1 != .zero && abs(bar1.maxX - panel.frame.width) <= 1
                && abs(bar1.minY - CommandBarRoot.cornerInset) <= 1,
            "other app in front \(behind), \(placed()) on \(screen?.visibleFrame ?? .zero)")
        QuickLaunch.toggle()
        await settle { !panel.isVisible }
        try? "plain".write(to: dir.appending(path: "2"), atomically: true, encoding: .utf8)
        await settle(.seconds(15)) { NSApp.isActive }
        try? "quit".write(to: dir.appending(path: "3"), atomically: true, encoding: .utf8)
        becomeKey(main)

        // a display left of and above the menu bar's, in global coordinates
        let first = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 0, width: 1512, height: 949))
        let second = (
            frame: CGRect(x: -2560, y: 200, width: 2560, height: 1440), visible: CGRect(x: -2560, y: 200, width: 2560, height: 1415)
        )
        let points = [CGPoint(x: -1280, y: 900), CGPoint(x: -10, y: 1640), CGPoint(x: 700, y: 982), CGPoint(x: 5000, y: 5000)]
        let picked = points.map { QuickLaunch.area(under: $0, screens: [first, second]) }
        record(
            "launcher: with a second display it opens on the one under the pointer, its top edge included, else on the menu bar's",
            picked == [second.visible, second.visible, first.visible, first.visible], "\(picked)")
    }
}
#endif
