// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// when the ⌘T bar's scopes come out: ⌘ kept down after ⌘T, ⌘ pressed with the bar open, and quick chords
    static func testCommandBarScopeHold(manager: TabManager) async {
        await settle { BrowserWindows.shared.window(of: manager) != nil }
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("scope hold: the window is up", false) }
        let defaults = UserDefaults.standard, keys = [ScopeLayout.key, ScopeHold.openedKey, ScopeHold.pressedKey]
        let stored = keys.map { defaults.object(forKey: $0) }
        var held: NSEvent.ModifierFlags = []
        let liveFlags = CommandBar.liveFlags
        CommandBar.liveFlags = { held }
        let board = NSPasteboard.general, real = LabClipboard.realWrites()
        guard board.name != .general else { return record("scope hold: the lab has its own clipboard", false) }
        defer {
            for (key, value) in zip(keys, stored) { defaults.set(value, forKey: key) }
            CommandBar.liveFlags = liveFlags
            manager.isCommandBarVisible = false
        }
        func press(_ code: UInt16, down: Bool, repeats: Bool = false) {
            systemKey(code, CGEventFlags(rawValue: UInt64(held.rawValue)), down: down, repeats: repeats, in: window)
                .map { NSApp.postEvent($0, atStart: false) }
        }
        func command(_ down: Bool) {
            held = down ? .command : []
            NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        func wait(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        /// a closing bar keeps the keyboard until its fade ends
        func close() async {
            manager.isCommandBarVisible = false
            await settle { !barHasKeyboard(window) }
            await wait(800)
            becomeKey(window)
        }
        /// ⌘ then T, as typed; ⌘ and T stay down
        func commandT() async {
            command(true)
            await wait(40)
            press(17, down: true)
        }
        func open(_ text: String = "") async {
            await close()
            manager.openNewTabBar()
            await settle { barHasKeyboard(window) }
            await wait(200)
            field()?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            await wait(200)
        }
        /// seconds from now until the scopes come out; nil when they haven't within `limit`
        func popped(within limit: Double, meanwhile: () -> Void = {}) async -> Double? {
            let start = CACurrentMediaTime(), before = CommandBar.popOuts
            while CACurrentMediaTime() - start < limit {
                if CommandBar.popOuts > before { return CACurrentMediaTime() - start }
                meanwhile()
                await wait(10)
            }
            return nil
        }
        func said(_ time: Double?) -> String { time.map { "\(Int($0 * 1000)) ms" } ?? "never" }

        record(
            "scope hold: the delays are none, 0.3 s and 1 s, and Off never",
            ScopeHold.now.delay == 0 && ScopeHold.short.delay == 0.3 && ScopeHold.long.delay == 1 && ScopeHold.off.delay == nil)

        for layout in [ScopeLayout.ring, .hug] {
            defaults.set(layout.rawValue, forKey: ScopeLayout.key)
            defaults.removeObject(forKey: ScopeHold.openedKey)
            defaults.removeObject(forKey: ScopeHold.pressedKey)

            await close()
            var before = CommandBar.popOuts
            await commandT()
            await wait(70)
            press(17, down: false)
            command(false)
            await settle { manager.isCommandBarVisible }
            await wait(900)
            record(
                "scope hold (\(layout.rawValue)): a quick ⌘T opens the bar and never shows the scopes",
                manager.isCommandBarVisible && CommandBar.popOuts == before, "pop-outs \(CommandBar.popOuts - before)")

            await close()
            await commandT()
            let out = await popped(within: 3)
            for _ in 0..<5 {
                press(17, down: true, repeats: true)
                await wait(80)
            }
            let stayed = CommandBar.poppedOut && manager.isCommandBarVisible, typed = field()?.string
            press(17, down: false)
            command(false)
            await settle { !CommandBar.poppedOut }
            record(
                "scope hold (\(layout.rawValue)): ⌘T kept down brings the scopes out no sooner than 0.3 s, they stay while T repeats, and lifting ⌘ folds them",
                (out ?? 0) >= 0.3 && stayed && typed == "" && !CommandBar.poppedOut && manager.isCommandBarVisible,
                "out after \(said(out)), stayed \(stayed), typed \"\(typed ?? "no field")\", out after the release \(CommandBar.poppedOut)")

            // the long delay, as a busy Mac can take over 0.3 s to put the bar up
            defaults.set(ScopeHold.long.rawValue, forKey: ScopeHold.openedKey)
            await close()
            before = CommandBar.popOuts
            await commandT()
            await settle { barHasKeyboard(window) }
            let early = CommandBar.popOuts == before
            press(0, down: true)
            press(0, down: false)
            await wait(1600)
            let pops = CommandBar.popOuts - before
            command(false)
            defaults.removeObject(forKey: ScopeHold.openedKey)
            record(
                "scope hold (\(layout.rawValue)): another key with ⌘ still down after ⌘T keeps them away", early && pops == 0,
                "key pressed before they were due \(early), pop-outs \(pops)")

            defaults.set(ScopeHold.short.rawValue, forKey: ScopeHold.pressedKey)
            await open()
            before = CommandBar.popOuts
            command(true)
            await wait(100)
            held = []
            await wait(700)
            record(
                "scope hold (\(layout.rawValue)): ⌘ lifted during the delay keeps them away before the bar hears of it",
                CommandBar.popOuts == before, "pop-outs \(CommandBar.popOuts - before)")
            command(false)

            for choice in [ScopeHold.off, .now, .short] {
                defaults.set(choice.rawValue, forKey: ScopeHold.pressedKey)
                await open("lake walk")
                var notes: [String] = [], ok = true
                // by the last, Straight away's scopes have finished coming out
                for gap in choice == .now ? [90, 200, 800] : [90, 200] {
                    for (letter, code) in [("a", UInt16(0)), ("c", 8)] {
                        // a gap the Mac stretched towards the delay is typed again
                        for attempt in 1...6 {
                            let pops = CommandBar.popOuts
                            if letter == "a" { field()?.setSelectedRange(NSRange(location: 0, length: 0)) }
                            board.clearContents()
                            let start = CACurrentMediaTime()
                            command(true)
                            await wait(gap)
                            let real = Int((CACurrentMediaTime() - start) * 1000), out = CommandBar.poppedOut
                            press(code, down: true)
                            await wait(60)
                            press(code, down: false)
                            await wait(440)
                            let folded = !CommandBar.poppedOut
                            command(false)
                            await wait(200)
                            guard real <= gap + 40 || attempt == 6 else { continue }
                            let did = letter == "a"
                                ? field()?.selectedRange() == NSRange(location: 0, length: 9) : board.string(forType: .string) == "lake walk"
                            let shown = CommandBar.popOuts - pops
                            ok = ok && did && folded && out == (choice == .now) && shown == (choice == .now ? 1 : 0)
                            notes.append(
                                "⌘\(letter.uppercased()) at \(real) ms: scopes out as it was pressed \(out), did its job \(did), pop-outs \(shown), folded with ⌘ still down \(folded)")
                            break
                        }
                    }
                }
                let what = switch choice {
                case .now: "Straight away, a quick ⌘A or ⌘C shows the scopes once, folds them at its letter and does its job"
                case .short: "Short delay, a quick ⌘A or ⌘C does its job and never shows the scopes"
                default: "Off, a quick ⌘A or ⌘C does its job"
                }
                record(
                    "scope hold (\(layout.rawValue)): \(what)",
                    ok, notes.joined(separator: "; "))
            }
        }

        defaults.removeObject(forKey: ScopeLayout.key)
        for (key, name) in [(ScopeHold.openedKey, "kept down after ⌘T"), (ScopeHold.pressedKey, "pressed with the bar open")] {
            var times: [ScopeHold: Double] = [:]
            for choice in [ScopeHold.off, .now, .short, .long] {
                defaults.set(choice.rawValue, forKey: key)
                if key == ScopeHold.openedKey { await close(); await commandT() } else { await open(); command(true) }
                times[choice] = await popped(within: choice == .off ? 1.5 : 3)
                command(false)
                await settle { !CommandBar.poppedOut }
            }
            defaults.removeObject(forKey: key)
            record(
                "scope hold: ⌘ \(name) follows its own choice: Off never, Straight away before the delays, Short delay from 0.3 s, Long delay from 1 s",
                times[.off] == nil && (times[.now] ?? 9) < (times[.short] ?? 0) && (times[.short] ?? 0) >= 0.3 && (times[.long] ?? 0) >= 1,
                [ScopeHold.off, .now, .short, .long].map { "\($0.rawValue) \(said(times[$0]))" }.joined(separator: ", "))
        }

        await open()
        manager.isCommandBarVisible = false
        await wait(60)
        let faded = CommandBar.popOuts
        command(true)
        await wait(500)
        command(false)
        record("scope hold: ⌘ pressed as the bar fades out shows nothing", CommandBar.popOuts == faded, "pop-outs \(CommandBar.popOuts - faded)")

        await open()
        command(true)
        await settle { CommandBar.poppedOut }
        let shown = CommandBar.poppedOut
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        await settle { !CommandBar.poppedOut }
        record("scope hold: leaving the app with ⌘ down folds the scopes", shown && !CommandBar.poppedOut, "out first \(shown)")
        command(false)

        record(
            "scope hold: the Mac's clipboard was never written", LabClipboard.realWrites() == real,
            "\(LabClipboard.realWrites() - real) writes")

        await close()
        let page = manager.newTab(url: URL(string: "http://127.0.0.1:9/hold"), select: true, opensBar: false)
        await wait(400)
        let before = CommandBar.popOuts
        manager.editAddress()
        await settle { barHasKeyboard(window) }
        let edits = manager.isCommandBarVisible
        command(true)
        await wait(1300)
        record(
            "scope hold: the address bar grown over a page never shows the scopes", edits && CommandBar.popOuts == before,
            "bar up \(edits), pop-outs \(CommandBar.popOuts - before)")
        command(false)
        manager.isCommandBarVisible = false
        manager.close(page)
    }
}
#endif
