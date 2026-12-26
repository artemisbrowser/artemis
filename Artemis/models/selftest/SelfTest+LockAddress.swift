// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a space's lock closes the address being edited there, in every window, and takes its pages from an open ⌘T bar
    static func testLockAddress(manager: TabManager) async {
        let windows = BrowserWindows.shared, board = NSPasteboard.general, defaults = UserDefaults.standard
        guard board.name != .general, let window = windows.window(of: manager) else {
            return record("lock address: on the lab's clipboard, in a window", false)
        }
        let home = manager.currentSpace, check = OwnerUnlock.check, incognitoKey = SpaceLock.incognitoRequiresUnlockKey
        let settings = [BrowserToolbar.shownKey, incognitoKey].map { ($0, defaults.object(forKey: $0)) }
        let vault = Space(name: "SelfTest Lock Address", icon: "lock.fill", profileID: home.profileID)
        var passes = false, opened: [NSWindow] = []
        OwnerUnlock.check = { _ in passes }
        manager.isCommandBarVisible = false
        manager.spaces.append(vault)
        let base = "https://lock-address.selftest.example/"
        func load(_ path: String, in manager: TabManager) async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: true, opensBar: false), url = URL(string: base + path)!
            tab.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<title>Vault \(path.prefix(5))</title>")
            await settle { !tab.webView.isLoading && tab.url == url }
            return tab
        }
        let open = await load("open?id=1", in: manager)
        manager.selectSpace(vault, animatePosition: false)
        SpaceLock.shared.requireUnlock(for: vault)
        let first = await load("first?id=2", in: manager), second = await load("other?id=3", in: manager)
        defer {
            for (key, value) in settings { defaults.set(value, forKey: key) }
            for made in windows.allManagers { made.isCommandBarVisible = false }
            opened.forEach { $0.close() }
            vault.requiresUnlock = false
            OwnerUnlock.check = check
            manager.selectSpace(home, animatePosition: false)
            for tab in [open, first, second] { manager.close(tab, files: false) }
            manager.deleteSpace(vault)
            manager.history.forget { $0.url.absoluteString.hasPrefix(base) }
            manager.undo.removeAllActions()
        }

        func field(_ window: NSWindow) -> NSTextView? { window.firstResponder as? NSTextView }
        func leaveApp() { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        func toolbar(_ shown: Bool) async {
            defaults.set(shown, forKey: BrowserToolbar.shownKey)
            try? await Task.sleep(for: .milliseconds(400))
        }
        func unlock() async {
            passes = true
            await SpaceLock.shared.unlock(vault)
            passes = false
            try? await Task.sleep(for: .milliseconds(300))
        }
        /// ⌘L in `window`, the whole address highlighted
        func edit(_ manager: TabManager, _ window: NSWindow) async -> String {
            becomeKey(window)
            await settle { window.isKeyWindow }
            manager.editAddress()
            await settle { field(window)?.string.isEmpty == false }
            try? await Task.sleep(for: .milliseconds(400))
            field(window)?.selectAll(nil)
            return field(window)?.string ?? "no field"
        }
        /// what ⌘C, then ⇧⌘C, puts on the lab's clipboard
        func copies(_ window: NSWindow) async -> [String] {
            becomeKey(window)
            await settle { window.isKeyWindow }
            var got: [String] = []
            for flags in [CGEventFlags.maskCommand, [.maskCommand, .maskShift]] {
                board.clearContents()
                let empty = board.changeCount
                for down in [true, false] { systemKey(8, flags, down: down, in: window).map { NSApp.postEvent($0, atStart: false) } }
                await settle(.seconds(1)) { board.changeCount != empty }
                got.append(board.string(forType: .string) ?? "nothing")
            }
            return got
        }

        windows.seed = TabManager(kind: .main, startingOn: vault.id)
        let known = windows.mainManagers.map(ObjectIdentifier.init)
        IncognitoWindow.chooseNewWindowItem(.newWindow)
        func added() -> TabManager? { windows.mainManagers.first { !known.contains(ObjectIdentifier($0)) } }
        await settle(.seconds(6)) { added().flatMap(windows.window(of:)) != nil }
        guard let beside = added(), let other = windows.window(of: beside) else { return record("lock address: a second window", false) }
        opened.append(other)

        var ways: [(String, () async -> Void)] = [
            ("leaving Artemis", { leaveApp() }),
            (
                "another app taking focus under an owner's prompt",
                {
                    let app = NSWorkspace.shared.runningApplications.first {
                        $0.activationPolicy == .regular && $0.processIdentifier != getpid()
                    }
                    _ = await OwnerUnlock.prompting {
                        NSWorkspace.shared.notificationCenter.post(
                            name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                            userInfo: app.map { [NSWorkspace.applicationUserInfoKey: $0] })
                        return false
                    }
                }
            ),
        ]
        for shown in [false, true] {
            await toolbar(shown)
            for (way, lock) in ways {
                manager.selectedTabID = first.id
                beside.selectSpace(vault, animatePosition: false)
                beside.selectedTabID = second.id
                try? await Task.sleep(for: .milliseconds(300))
                let edits = [await edit(manager, window), await edit(beside, other)]
                let up = edits.allSatisfy { $0.hasPrefix(base) } && manager.isCommandBarVisible && beside.isCommandBarVisible
                await lock()
                await settle(.seconds(1)) { !manager.isCommandBarVisible && !beside.isCommandBarVisible }
                let locked = SpaceLock.shared.isLocked(vault)
                let shut = !manager.isCommandBarVisible && !beside.isCommandBarVisible
                let soon = [window, other].map { field($0)?.string ?? "no field" }
                await settle(.seconds(2)) { [window, other].allSatisfy { field($0) == nil } }
                let taken = await copies(window) + copies(other)
                record(
                    "lock address: \(way) closes the address edit in both windows, toolbar \(shown ? "on" : "off")",
                    up && locked && shut, "edits \(edits), locked \(locked), closed \(shut), fields at once \(soon)")
                record(
                    "lock address: after \(way), ⌘C and ⇧⌘C copy nothing of the page, toolbar \(shown ? "on" : "off")",
                    locked && !taken.contains { $0.contains("selftest.example") }, "\(taken)")
                for made in [manager, beside] { made.isCommandBarVisible = false }
                await unlock()
                let again = await edit(manager, window)
                record(
                    "lock address: ⌘L after unlocking is on the page's address, toolbar \(shown ? "on" : "off"), after \(way)",
                    again == first.url?.absoluteString, again)
                manager.isCommandBarVisible = false
                try? await Task.sleep(for: .milliseconds(400))
            }

            beside.selectSpace(home, animatePosition: false)
            beside.selectedTabID = open.id
            try? await Task.sleep(for: .milliseconds(300))
            let kept = await edit(beside, other)
            leaveApp()
            try? await Task.sleep(for: .milliseconds(600))
            record(
                "lock address: an address being edited in a window on an open space stays, toolbar \(shown ? "on" : "off")",
                SpaceLock.shared.isLocked(vault) && beside.isCommandBarVisible && kept == open.url?.absoluteString
                    && field(other)?.string == kept, field(other)?.string ?? "no field")
            beside.isCommandBarVisible = false
            await unlock()
        }
        await toolbar(false)

        await testLockedRows(manager, window, vault: vault, unlock: unlock, leaveApp: leaveApp)

        defaults.set(true, forKey: incognitoKey)
        IncognitoWindow.open()
        await settle(.seconds(6)) { windows.allManagers.contains { $0.kind == .incognito && windows.window(of: $0) != nil } }
        guard let hush = windows.allManagers.first(where: { $0.kind == .incognito }), let dark = windows.window(of: hush) else {
            return record("lock address: an incognito window", false)
        }
        opened.append(dark)
        hush.isCommandBarVisible = false
        _ = await load("quiet?id=4", in: hush)
        let edited = await edit(hush, dark)
        leaveApp()
        let shut = SpaceLock.shared.isLocked(hush.currentSpace) && !hush.isCommandBarVisible
        await settle(.seconds(2)) { field(dark) == nil }
        let taken = await copies(dark)
        record(
            "lock address: a locking incognito window closes its address edit, with nothing of the page to copy",
            edited.hasPrefix(base) && shut && !taken.contains { $0.contains("selftest.example") },
            "edit \(edited), closed \(shut), \(taken)")
    }

    /// a ⌘T bar keeps the owner's own words through a lock, and none of the locked space's rows or completions
    private static func testLockedRows(
        _ manager: TabManager, _ window: NSWindow, vault: Space, unlock: () async -> Void, leaveApp: () -> Void
    ) async {
        let secret = "vaultonly.selftest.example", page = URL(string: "https://\(secret)/ledger")!
        let tab = manager.newTab(url: nil, select: false, in: vault)
        for _ in 0..<5 { tab.onDidNavigate?(page, "Private Ledger") }
        defer {
            manager.close(tab, files: false)
            manager.history.forget { $0.url == page }
        }
        func field() -> NSTextView? { window.firstResponder as? NSTextView }
        // only the vault's pages carry these: the open space's page on the same host stays listed
        let hidden = ["Ledger", secret, "first?id=2", "other?id=3"]
        func hits() -> [String] { CommandBar.listed.filter { row in hidden.contains { row.contains($0) } } }
        for typed in ["ledger", "the ledger i read today", "vaulto"] {
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(500))
            becomeKey(window)
            manager.openNewTabBar()
            await settle { field() != nil }
            for letter in typed {
                field()?.insertText(String(letter), replacementRange: field()?.selectedRange() ?? NSRange())
                try? await Task.sleep(for: .milliseconds(40))
            }
            await settle { !hits().isEmpty }
            try? await Task.sleep(for: .milliseconds(500))
            let before = hits(), held = field()?.string ?? "no field"
            leaveApp()
            try? await Task.sleep(for: .milliseconds(700))
            let after = hits(), left = field()?.string ?? "no field"
            record(
                "lock address: \u{201C}\(typed)\u{201D} in a ⌘T bar stays as its space locks, with none of its pages listed or completed",
                !before.isEmpty && SpaceLock.shared.isLocked(vault) && manager.isCommandBarVisible && after.isEmpty && left == typed,
                "listed \(before.count) then \(after), field \(held) then \(left)")
            await unlock()
        }
        manager.isCommandBarVisible = false
    }
}
#endif
