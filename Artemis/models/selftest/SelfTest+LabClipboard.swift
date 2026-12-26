// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a key press as the keyboard sends it: the menus match the key of an event made by `NSEvent.keyEvent` without
    /// its ⇧, so ⌘C would run ⇧⌘C's item
    static func systemKey(_ code: UInt16, _ flags: CGEventFlags, down: Bool, repeats: Bool = false, in window: NSWindow) -> NSEvent? {
        guard let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return nil }
        key.flags = flags
        key.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        key.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
        // the field `NSEvent.windowNumber` is read from
        CGEventField(rawValue: 51).map { key.setIntegerValueField($0, value: Int64(window.windowNumber)) }
        return NSEvent(cgEvent: key)
    }

    /// every way Artemis copies lands on the lab's own clipboard, and the Mac's write count stays where it was
    static func testLabClipboard(manager: TabManager) async {
        let board = NSPasteboard.general, start = LabClipboard.realWrites()
        record(
            "lab clipboard: the general pasteboard is the lab's own, by name too, and the drag and find boards are the Mac's",
            board.name != .general && NSPasteboard(name: .general) === board
                && [.drag, .find].allSatisfy { NSPasteboard(name: $0).name == $0 },
            "\(board.name.rawValue)")
        guard board.name != .general else { return }
        /// `copy` puts `text` on the lab's clipboard and nothing on the Mac's
        func check(_ what: String, puts text: String, _ copy: () async -> Void) async {
            board.clearContents()
            let real = LabClipboard.realWrites()
            await copy()
            await settle { board.string(forType: .string) == text }
            let writes = LabClipboard.realWrites() - real, got = board.string(forType: .string) ?? "nothing"
            record("lab clipboard: \(what) reaches the lab's clipboard only", got == text && writes == 0, "got \(got), \(writes) writes to the Mac's")
        }

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        field.string = "native words"
        field.selectAll(nil)
        await check("a text view's Copy", puts: "native words") { field.copy(nil) }
        field.string = ""
        field.paste(nil)
        record("lab clipboard: a text view's Paste reads the lab's clipboard", field.string == "native words", field.string)

        let tab = manager.newTab(url: nil, select: true, opensBar: false)
        defer { manager.close(tab) }
        tab.webView.loadHTMLString(
            "<title>Clip</title><p id=p>page words</p><div id=e contenteditable></div>", baseURL: URL(string: "https://clip.selftest.example/"))
        await settle { tab.title == "Clip" }
        await check("Copy URL", puts: "https://clip.selftest.example/") { tab.copyLink() }

        manager.isCommandBarVisible = false
        let page = tab.webView
        if let window = mainWindow() {
            becomeKey(window)
            await settle { page.window === window && window.isKeyWindow }
            func command(_ code: UInt16) async {
                window.makeFirstResponder(page)
                for down in [true, false] {
                    systemKey(code, .maskCommand, down: down, in: window).map { NSApp.postEvent($0, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
            _ = try? await page.evaluateJavaScript("getSelection().selectAllChildren(p); 1")
            await check("⌘C in a page", puts: "page words") { await command(8) }
            _ = try? await page.evaluateJavaScript("e.focus(); 1")
            board.clearContents()
            board.setString("page words", forType: .string)
            await command(9)
            var pasted = ""
            await settle {
                pasted = (try? await page.evaluateJavaScript("e.innerText")) as? String ?? ""
                return pasted == "page words"
            }
            record("lab clipboard: ⌘V in a page reads the lab's clipboard", pasted == "page words", pasted)
        } else {
            record("lab clipboard: the browser window is up", false)
        }
        await check("a page's navigator.clipboard", puts: "script words") {
            _ = try? await page.callAsyncJavaScript("await navigator.clipboard.writeText('script words')", contentWorld: .page)
        }

        if let context = await throwawayContext(["permissions": ["clipboardRead", "clipboardWrite"]]) {
            context.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            await check("an extension's clipboard write", puts: "extension words") {
                _ = await ExtensionAPIBridge.shared.handle(["artemisCompat": "clipboard.write", "text": "extension words"], for: context)
            }
            await check("a password manager's copy", puts: "manager words") {
                _ = await PasswordManagerBridge.handle(["command": "copyToClipboard", "data": "manager words"], from: context)
            }
        } else {
            record("lab clipboard: the throwaway extension loads", false)
        }
        board.clearContents()
        let writes = LabClipboard.realWrites() - start
        record("lab clipboard: the Mac's clipboard was never written", writes == 0, "\(writes) writes")
    }
}
#endif
