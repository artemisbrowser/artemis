// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a saved login's page once the owner check is forgotten: Edit asks again, sleep takes the page off screen,
    /// and a window that lapses takes nothing
    static func testPasswordRecheck(manager: TabManager) async {
        let store = PasswordStore.shared, defaults = UserDefaults.standard, kinds = OwnerUnlock.Kind.allCases
        var secret = "recheck-secret-41"
        let scratch = Profile(name: "SelfTest Recheck", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        let (check, unlockedAt, policies) = (OwnerUnlock.check, OwnerUnlock.unlockedAt, kinds.map { defaults.object(forKey: $0.key) })
        /// one policy per kind, in `kinds`' order; nil is the kind's default
        func ask(_ chosen: [UnlockPolicy?]) { zip(kinds, chosen).forEach { defaults.set($1?.rawValue, forKey: $0.key) } }
        ask([.fiveMinutes, nil, nil])
        let login = store.save(origin: "https://recheck.selftest.example", username: "fin@recheck.example", password: secret, in: scratch.id)
        let view = NSHostingView(rootView: PasswordsSettings(profileID: scratch.id).environment(manager).environment(TooltipState()))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        setAssistive(true)
        var asked = 0
        var answer = true
        OwnerUnlock.check = { _ in
            asked += 1
            return answer
        }
        defer {
            setAssistive(false)
            window.orderOut(nil)
            store.deleteAll(in: scratch.id)
            BrowserCore.shared.profiles.removeAll { $0.id == scratch.id }
            zip(kinds, policies).forEach { defaults.set($1, forKey: $0.key) }
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
        }
        func read(_ element: NSObject, _ key: String) -> String? {
            element.responds(to: Selector(key)) ? element.value(forKey: key) as? String : nil
        }
        func elements(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            let children = (element.responds(to: Selector(("accessibilityChildren"))) ? element.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return [element] + children.compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func showsSecret() -> Bool { elements(view).contains { read($0, "accessibilityValue") == secret } }
        func button(_ label: String) -> NSObject? { labelled(label, in: window) }
        func siteRow() -> NSObject? {
            elements(view).first {
                read($0, "accessibilityRole") == NSAccessibility.Role.button.rawValue
                    && read($0, "accessibilityLabel")?.contains("selftest.example") == true
            }
        }
        func press(_ element: NSObject?) { _ = element?.perform(Selector(("accessibilityPerformPress"))) }
        func listShows() -> Bool { button("Edit") == nil && button("Cancel") == nil && siteRow() != nil }

        OwnerUnlock.unlockedAt = nil
        await settle(.seconds(10)) { siteRow() != nil }
        press(siteRow())
        await settle(.seconds(10)) { button("Edit") != nil }
        record("password recheck: a site opens behind one check", asked == 1 && button("Edit") != nil, "asked \(asked)")

        OwnerUnlock.unlockedAt = nil
        answer = false
        press(button("Edit"))
        await settle(.seconds(2)) { asked == 2 }
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "password recheck: Edit asks again once the check is forgotten, and a refusal opens no form",
            asked == 2 && button("Cancel") == nil && !showsSecret(), "asked \(asked), Cancel \(button("Cancel") != nil), password showing \(showsSecret())")

        answer = true
        press(button("Edit"))
        await settle(.seconds(5)) { showsSecret() }
        record("password recheck: a passed check opens the form", asked == 3 && showsSecret() && button("Cancel") != nil, "asked \(asked)")

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
        // the wake follows, so WebKit doesn't stay prepared for a sleep that never came
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
        await settle(.seconds(3)) { siteRow() != nil && !showsSecret() }
        record(
            "password recheck: display sleep takes an open form and its page off screen",
            !showsSecret() && button("Cancel") == nil && button("Edit") == nil && siteRow() != nil && OwnerUnlock.unlockedAt == nil,
            "password showing \(showsSecret()), Cancel \(button("Cancel") != nil), Edit \(button("Edit") != nil), list \(siteRow() != nil)")

        /// from the list: the site's page, then its form, each left open while `lapse` passes
        func across(_ lapse: () async -> Void) async -> (page: Bool, form: Bool, asked: Int) {
            let before = asked
            OwnerUnlock.unlockedAt = nil
            await settle(.seconds(10)) { listShows() }
            press(siteRow())
            await settle(.seconds(10)) { button("Edit") != nil }
            await lapse()
            let page = button("Edit") != nil
            press(button("Edit"))
            await settle(.seconds(5)) { showsSecret() }
            await lapse()
            return (page, showsSecret() && button("Cancel") != nil, asked - before)
        }
        func sleepDisplay() async {
            workspace.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
            await settle(.seconds(3)) { listShows() }
        }
        /// five minutes on from the last check, with the timer that waits for them fired now
        func fiveMinutesOn() async {
            OwnerUnlock.unlockedAt = OwnerUnlock.unlockedAt?.addingTimeInterval(-301)
            OwnerUnlock.lapseNow()
            try? await Task.sleep(for: .milliseconds(400))
        }
        func fields(_ view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap { $0 } + view.subviews.flatMap(fields) }

        // every kind asks every time: the timer forgets a check one second after it passed
        ask([.everyTime, .everyTime, .everyTime])
        let strict = await across {
            await settle(.seconds(4)) { OwnerUnlock.unlockedAt == nil }
            try? await Task.sleep(for: .seconds(1))
        }
        record(
            "password recheck: with every kind on Every time, the page and its form outlast the second the check lasts, and Edit asks",
            strict == (true, true, 2), "\(strict)")
        let typed = "recheck-saved-52"
        if let field = fields(view).first(where: { $0.stringValue == secret }), window.makeFirstResponder(field),
            let editor = field.currentEditor() as? NSTextView
        {
            editor.insertText(typed, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        }
        try? await Task.sleep(for: .milliseconds(300))
        press(button("Save"))
        await settle(.seconds(5)) { button("Cancel") == nil }
        record(
            "password recheck: a form opened on Every time saves what was typed after the check was forgotten",
            store.password(for: login) == typed && button("Cancel") == nil && button("Edit") != nil,
            "saved \(store.password(for: login) == typed), form \(button("Cancel") != nil), page \(button("Edit") != nil)")
        secret = store.password(for: login) ?? secret
        await sleepDisplay()

        ask([nil, nil, nil])
        let standard = await across(fiveMinutesOn)
        record(
            "password recheck: with the default pickers, the page and its form are still open five minutes on",
            standard.page && standard.form, "\(standard)")
        await sleepDisplay()

        // Details on Never counts as five minutes while sync is on
        ask([.fiveMinutes, .everyTime, .fiveMinutes])
        var forgotten = true
        let synced = await across {
            await fiveMinutesOn()
            forgotten = forgotten && OwnerUnlock.unlockedAt == nil
        }
        record(
            "password recheck: with sync's five minutes on Details, a lapse forgets the check, Edit asks again, and page and form stay",
            synced == (true, true, 2) && forgotten, "\(synced), forgotten \(forgotten)")
        await sleepDisplay()
        record("password recheck: display sleep still closes a form that outlasted a lapse", synced.form && listShows() && !showsSecret())
    }
}
#endif
