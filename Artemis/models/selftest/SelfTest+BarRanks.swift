// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// typing into ⌘T over 5000 visits with suggestions and web answers on: a late result that changes
    /// no row must not rank the history again
    static func testBarRanks(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else {
            return record("perf: ⌘T ranks: the window is up", false)
        }
        let keys = [BrowserToolbar.shownKey, WebAnswers.enabledKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(true, forKey: WebAnswers.enabledKey)
        let profile = manager.currentProfile
        let (suggests, searchEngine) = (profile.suggestsSearches, profile.searchEngine)
        // suggestions and an unasked article take their real paths, yet nothing leaves the Mac:
        // Kagi has no suggest endpoint and the loopback stub refuses every answer
        (profile.suggestsSearches, profile.searchEngine, WebAnswers.stub) = (true, .kagi, "http://127.0.0.1:9")
        defer {
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
            (profile.suggestsSearches, profile.searchEngine, WebAnswers.stub) = (suggests, searchEngine, nil)
        }

        let history = profile.history
        let room = max(0, 5000 - history.entries(hiding: []).count)
        let day = Date().addingTimeInterval(-86400)
        history.merge((0..<room).map { i in
            HistoryEntry(url: URL(string: "https://page\(i).barranks.selftest.example/read")!, title: "Page \(i) notes",
                lastVisited: day.addingTimeInterval(Double(-i * 60)), visitCount: 1 + i % 7)
        })
        defer { history.forget { $0.searchHost.hasSuffix(".barranks.selftest.example") } }

        let text = "qwyx zorbled"
        let codes: [Character: UInt16] = [
            "q": 12, "w": 13, "y": 16, "x": 7, " ": 49, "z": 6, "o": 31, "r": 15, "b": 11, "l": 37, "e": 14, "d": 2,
        ]
        manager.isCommandBarVisible = false
        becomeKey(window)
        try? await Task.sleep(for: .milliseconds(600))
        manager.openNewTabBar()
        try? await Task.sleep(for: .milliseconds(600))
        let (ranks, idle) = (CommandBar.ranks, CommandBar.idleRanks)
        for character in text {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: String(character),
                    charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: codes[character] ?? 0
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(125))
        }
        try? await Task.sleep(for: .seconds(3))
        let typed = (window.firstResponder as? NSTextView)?.string ?? "none"
        let (ranked, wasted) = (CommandBar.ranks - ranks, CommandBar.idleRanks - idle)
        manager.isCommandBarVisible = false

        let engine = CommandBarEngine(manager: manager)
        let start = ContinuousClock.now
        for _ in 0..<20 { _ = engine.items(input: text, scope: nil, textHits: [], suggestions: []) }
        let rank = (ContinuousClock.now - start) / .milliseconds(20)
        record(
            "perf: a pause in typing ranks ⌘T again only when a late answer or suggestions change its rows",
            typed == text && ranked == text.count,
            "\(ranked) ranks for \(text.count) keys, \(wasted) changed nothing; one rank over "
                + "\(history.entries(hiding: []).count) visits \(String(format: "%.2f", rank)) ms; field \"\(typed)\"")
    }
}
#endif
