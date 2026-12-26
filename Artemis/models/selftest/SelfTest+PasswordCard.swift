// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a card that groups three logins of one username: the shown one, one with its own password, note and code,
    /// and one sharing the shown password
    static func testPasswordCard(manager: TabManager) async {
        let store = PasswordStore.shared, user = "fin@own.example"
        let scratch = Profile(name: "SelfTest Password Card", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        let (check, unlockedAt) = (OwnerUnlock.check, OwnerUnlock.unlockedAt)
        OwnerUnlock.check = { _ in true }
        func saved(_ host: String, _ password: String, note: String?, key: String?) -> SavedLogin {
            let login = store.save(origin: "https://\(host).selftest.example", username: user, password: password, in: scratch.id)
            if let note { store.edit(login, username: user, password: nil, notes: note) }
            if let key { store.setOneTimeCode(OneTimeCode("otpauth://totp/Own:\(host)?secret=\(key)"), for: login) }
            return login
        }
        let apart = saved("b-apart", "own-B", note: "apart note", key: "GEZDGNBVGY3TQOJQ")
        let twin = saved("c-twin", "own-A", note: nil, key: nil)
        let shown = saved("a-shown", "own-A", note: "shown note", key: "JBSWY3DPEHPK3PXP")
        store.edit(shown, username: user, password: nil, title: "Own Title")
        let view = NSHostingView(rootView: PasswordsSettings(profileID: scratch.id).environment(manager).environment(TooltipState()))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 900)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        setAssistive(true)
        defer {
            setAssistive(false)
            window.orderOut(nil)
            store.deleteAll(in: scratch.id)
            BrowserCore.shared.profiles.removeAll { $0.id == scratch.id }
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
        }
        func press(_ element: NSObject?) { _ = element?.perform(Selector(("accessibilityPerformPress"))) }
        func button(_ label: String) -> NSObject? { labelled(label, in: window) }
        func read(_ element: NSObject, _ key: String) -> String? {
            element.responds(to: Selector(key)) ? element.value(forKey: key) as? String : nil
        }
        func elements(_ element: NSObject, _ depth: Int = 0) -> [NSObject] {
            guard depth < 60 else { return [] }
            let children = (element.responds(to: Selector(("accessibilityChildren"))) ? element.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
            return [element] + children.compactMap { $0 as? NSObject }.flatMap { elements($0, depth + 1) }
        }
        func siteRow() -> NSObject? {
            elements(view).first {
                read($0, "accessibilityRole") == NSAccessibility.Role.button.rawValue
                    && read($0, "accessibilityLabel")?.contains("selftest.example") == true
            }
        }
        func fields(_ view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap { $0 } + view.subviews.flatMap(fields) }
        var typedInto: [Int] = []
        /// opens the form, types `text` over the field holding `old`, and saves
        func edit(_ old: String, to text: String) async -> Bool {
            await settle(.seconds(10)) { button("Edit") != nil }
            press(button("Edit"))
            await settle(.seconds(5)) { button("Save") != nil }
            // the form that slid out a moment ago still holds its fields until its transition ends
            try? await Task.sleep(for: .milliseconds(900))
            var typed = 0
            for field in fields(view) where field.stringValue == old && !field.isHiddenOrHasHiddenAncestor {
                guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else { continue }
                editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                typed += 1
            }
            typedInto.append(typed)
            try? await Task.sleep(for: .milliseconds(300))
            press(button("Save"))
            await settle(.seconds(5)) { button("Cancel") == nil }
            return typed == 1 && button("Cancel") == nil
        }
        func now(_ login: SavedLogin) -> SavedLogin? { store.logins.first { $0.id == login.id } }
        func state(_ login: SavedLogin) -> String {
            "\(now(login)?.username ?? "gone") / \(store.password(for: login) ?? "none") / \(now(login)?.notes ?? "no note") / "
                + (store.oneTimeCode(for: login)?.setup.suffix(16) ?? "no code")
        }
        func all() -> String { [shown, apart, twin].map(state).joined(separator: " | ") + ", fields typed into \(typedInto)" }

        await settle(.seconds(10)) { siteRow() != nil }
        press(siteRow())
        func codeSpoken() -> Bool {
            guard let code = store.oneTimeCode(for: shown)?.code() else { return false }
            return labelled("\(code.prefix(code.count / 2)) \(code.dropFirst(code.count / 2))", in: window) != nil
        }
        await settle(.seconds(10)) { button("Edit") != nil && codeSpoken() }
        let spoken = [labelled("Own Title", in: window) != nil, labelled("Hidden", in: window) != nil, codeSpoken()]
        record(
            "password card: VoiceOver hears a title and a code where it heard only the tooltip, and a masked password as Hidden",
            spoken == [true, true, true], "title, password, code \(spoken)")
        let noted = await edit("shown note", to: "shown note 2")
        record(
            "password card: a note typed in the form leaves a login with its own note, password and code as it was",
            noted && state(shown) == "\(user) / own-A / shown note 2 / JBSWY3DPEHPK3PXP" && state(apart) == "\(user) / own-B / apart note / GEZDGNBVGY3TQOJQ",
            all())
        record(
            "password card: a login with no code, signing in with the shown password, takes the form's code and nothing else",
            state(twin) == "\(user) / own-A / no note / JBSWY3DPEHPK3PXP", all())

        let changed = await edit("own-A", to: "own-C")
        record(
            "password card: a new password goes to the logins that held the old one, and to no other",
            changed && store.password(for: shown) == "own-C" && store.password(for: twin) == "own-C" && store.password(for: apart) == "own-B", all())

        let renamed = await edit(user, to: "fin2@own.example")
        record(
            "password card: a new username goes to every login on the card, which keeps its own password, note and code",
            renamed && state(shown) == "fin2@own.example / own-C / shown note 2 / JBSWY3DPEHPK3PXP"
                && state(apart) == "fin2@own.example / own-B / apart note / GEZDGNBVGY3TQOJQ"
                && state(twin) == "fin2@own.example / own-C / no note / JBSWY3DPEHPK3PXP", all())
    }
}
#endif
