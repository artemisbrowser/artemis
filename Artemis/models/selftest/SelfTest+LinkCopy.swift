// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

/// copies as a password manager's field does, marked for clipboard histories to skip
private final class MarkedCopyView: NSTextView {
    override func copy(_ sender: Any?) {
        super.copy(sender)
        for mark in [NSPasteboard.PasteboardType.concealed, .transient] {
            NSPasteboard.general.addTypes([mark], owner: nil)
            NSPasteboard.general.setString("", forType: mark)
        }
    }
}

extension SelfTest {
    static func testLinkCopy(manager: TabManager) async {
        let board = NSPasteboard.general, real = LabClipboard.realWrites(), defaults = UserDefaults.standard
        guard board.name != .general, let window = mainWindow() else { return record("link copy: on the lab's clipboard, in a window", false) }
        let before = defaults.object(forKey: LinkCopy.swappedKey)
        defaults.set(false, forKey: LinkCopy.swappedKey)
        let tab = manager.newTab(url: nil, select: true, opensBar: false)
        defer {
            defaults.set(before, forKey: LinkCopy.swappedKey)
            manager.close(tab)
        }
        let page = tab.webView
        page.loadHTMLString(
            """
            <title>Copying</title>
            <p id=whole><a href="https://shop.example/a?id=1&utm_source=x">a chair</a></p>
            <p id=around>see <a href="/b?id=2&fbclid=x">this one</a> today</p>
            <p id=words>ordinary words</p>
            <p id=two><a href="https://shop.example/a">one</a> <a href="https://shop.example/b">two</a></p>
            <p id=script><a href="javascript:void 0">press</a></p>
            <p id=typed>https://shop.example/c?id=3&amp;gclid=x</p>
            <p id=sentence>go to https://shop.example/c?id=3&amp;gclid=x now</p>
            <input id=field value="https://shop.example/d?id=4&utm_id=x"><input id=secret type=password value="https://shop.example/e?utm_id=x">
            """, baseURL: URL(string: "https://page.example/here?id=9&utm_source=mail"))
        await settle { tab.title == "Copying" && page.window === window }
        manager.isCommandBarVisible = false
        becomeKey(window)
        await settle { window.isKeyWindow }
        let own = "https://page.example/here?id=9", typed = "https://shop.example/c?id=3&gclid=x", clean = "https://shop.example/c?id=3"

        func select(_ id: String) async {
            window.makeFirstResponder(page)
            let isField = ["field", "secret"].contains(id)
            _ = try? await page.evaluateJavaScript(isField ? "\(id).focus(); \(id).select(); 1" : "document.activeElement.blur(); getSelection().selectAllChildren(document.getElementById('\(id)')); 1")
            try? await Task.sleep(for: .milliseconds(150))
        }
        func press(_ flags: CGEventFlags) async -> String {
            board.clearContents()
            let empty = board.changeCount
            for down in [true, false] { systemKey(8, flags, down: down, in: window).map { NSApp.postEvent($0, atStart: false) } }
            await settle(.seconds(3)) { board.changeCount != empty && board.string(forType: .string) != nil }
            try? await Task.sleep(for: .milliseconds(400))
            return board.string(forType: .string) ?? "nothing"
        }
        func check(_ what: String, _ got: String, _ want: String) { record("link copy: \(what)", got == want, got) }
        let shifted: CGEventFlags = [.maskCommand, .maskShift]

        for (id, what, want) in [
            ("whole", "a highlighted link", "https://shop.example/a?id=1"), ("around", "a link among highlighted words", "https://page.example/b?id=2"),
            ("words", "ordinary words take the page's link", own), ("two", "two links take the page's link", own),
            ("script", "a script link takes the page's link", own), ("typed", "an address written out", clean),
            ("sentence", "an address inside a sentence", clean), ("field", "an address in a page's field", "https://shop.example/d?id=4"),
            ("secret", "a password field is never read", own),
        ] {
            await select(id)
            check("⇧⌘C, \(what)", await press(shifted), want)
            check("the notice after ⇧⌘C, \(what)", CopyNotice.shown?.text ?? "none", want == own ? "Page link copied" : "Link copied")
            let size = CopyNotice.shown?.panel.frame.size ?? .zero
            record("link copy: the notice after ⇧⌘C is one line, \(what)", size.height < 45 && size.width > 90, "\(size)")
        }
        await select("whole")
        _ = await press(shifted)
        let first = CopyNotice.shown?.panel
        _ = await press(shifted)
        record("link copy: a second ⇧⌘C keeps the notice that is up", first != nil && CopyNotice.shown?.panel === first)
        await settle(.seconds(4)) { CopyNotice.shown == nil }
        record("link copy: the notice goes by itself", CopyNotice.shown == nil && first?.isVisible == false)
        await select("typed")
        check("⌘C copies an address as it is", await press(.maskCommand), typed)
        record("link copy: ⌘C shows no notice", CopyNotice.shown == nil)

        func native(_ view: NSTextView, _ text: String) {
            view.frame = NSRect(x: 0, y: 0, width: 300, height: 30)
            window.contentView?.addSubview(view)
            view.string = text
            window.makeFirstResponder(view)
            view.selectAll(nil)
        }
        let field = MarkedCopyView()
        native(field, typed)
        check("⇧⌘C, an address in one of Artemis's own fields", await press(shifted), clean)
        for (text, want) in [("main.rs", own), ("main.rs:12", own), ("script.pl", own), ("shop.example.com", "https://shop.example.com"), ("www.rust.rs", "https://www.rust.rs"), ("main.rs/x", "https://main.rs/x")] {
            native(field, text)
            check("⇧⌘C, highlighted \(text)", await press(shifted), want)
        }
        let secure = NSSecureTextField(string: typed)
        secure.frame = NSRect(x: 0, y: 40, width: 300, height: 30)
        window.contentView?.addSubview(secure)
        window.makeFirstResponder(secure)
        secure.selectText(nil)
        check("⇧⌘C, one of Artemis's own password fields is never read", await press(shifted), own)
        secure.removeFromSuperview()

        func copyRow(_ id: String = "copy-url") -> String {
            board.clearContents()
            for case .action(let row) in CommandBarEngine(manager: manager).items(input: "copy page link", scope: .actions, textHits: [], suggestions: []).map(\.kind)
            where row.id == id { row.run() }
            return board.string(forType: .string) ?? "nothing"
        }
        let whole = "https://page.example/here?id=9&utm_source=mail"
        tab.copyLink()
        check("a tab's Copy Link copies as it is", board.string(forType: .string) ?? "nothing", whole)
        check("Copy Page Link copies clean", copyRow(), own)

        manager.peek(URL(string: "about:blank")!)
        if let peek = manager.peekTab {
            peek.webView.loadHTMLString(
                "<title>Peeked</title><p id=words>words</p><p id=link><a href=\"/f?id=6&fbclid=x\">more</a></p>",
                baseURL: URL(string: "https://peek.example/p?id=5&utm_source=x"))
            await settle { peek.title == "Peeked" && peek.webView.window === window }
            for (id, want) in [("words", "https://peek.example/p?id=5"), ("link", "https://peek.example/f?id=6")] {
                window.makeFirstResponder(peek.webView)
                _ = try? await peek.webView.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('\(id)')); 1")
                try? await Task.sleep(for: .milliseconds(150))
                check("⇧⌘C over a Peek, its \(id)", await press(shifted), want)
            }
            check("Copy Page Link over a Peek", copyRow(), "https://peek.example/p?id=5")
            let markdown = "[Peeked](https://peek.example/p?id=5)"
            check("⌥⇧⌘C over a Peek", await press([.maskCommand, .maskShift, .maskAlternate]), markdown)
            check("Copy Page Link as Markdown over a Peek", copyRow("copy-markdown"), markdown)
            manager.closePeek()
        } else {
            record("link copy: a Peek opens", false)
        }

        let beside = manager.newTab(url: nil, select: false)
        beside.webView.loadHTMLString("<title>Beside</title><p>pane</p>", baseURL: URL(string: "https://pane.example/?id=7&utm_source=x"))
        await settle { beside.title == "Beside" }
        manager.createSplit([tab, beside], anchor: tab)
        for (pane, want) in [(beside, "https://pane.example/?id=7"), (tab, own)] {
            manager.selectedTabID = pane.id
            await settle { pane.webView.window === window }
            window.makeFirstResponder(pane.webView)
            _ = try? await pane.webView.evaluateJavaScript("getSelection().removeAllRanges(); 1")
            check("⇧⌘C in a split, the focused pane", await press(shifted), want)
        }
        manager.close(beside)
        await settle { page.window === window }

        // stuck for four seconds, then in bursts
        for (what, script, want) in [
            ("a stuck page", "setTimeout(() => { const end = Date.now() + 4000; while (Date.now() < end); }, 0); 1", own),
            ("a busy page", "setInterval(() => { const end = Date.now() + 60; while (Date.now() < end); }, 80); 1", "https://shop.example/a?id=1"),
        ] {
            await select("whole")
            _ = try? await page.evaluateJavaScript(script)
            try? await Task.sleep(for: .milliseconds(100))
            var slowest = Duration.zero, got: Set<String> = []
            for _ in 0..<(want == own ? 1 : 20) {
                board.clearContents()
                let start = ContinuousClock.now
                await LinkCopy.copyHighlighted(or: tab)
                slowest = max(slowest, ContinuousClock.now - start)
                got.insert(board.string(forType: .string) ?? "nothing")
            }
            record(
                "link copy: ⇧⌘C on \(what) copies within a second", slowest < .seconds(1) && got.isSubset(of: [want, own]) && got.contains(want),
                "\(slowest.formatted(.units(allowed: [.milliseconds]))), \(got.sorted())")
        }
        page.loadHTMLString("<title>Asked</title><p id=typed>\(typed.replacing("&", with: "&amp;"))</p>", baseURL: tab.url)
        await settle { tab.title == "Asked" }

        let menu = NSMenu()
        menu.addItem(withTitle: "Copy Link", action: nil, keyEquivalent: "").identifier = .init("WKMenuItemIdentifierCopyLink")
        (page as? ArtemisWebView)?.offerCleanCopy(URL(string: typed)!, in: menu)
        record(
            "link copy: a page's menu turns Copy Link into Copy Clean Link while ⇧ is held",
            menu.items.map(\.title) == ["Copy Link", "Copy Clean Link"] && menu.items[0].keyEquivalentModifierMask == []
                && menu.items[1].isAlternate && menu.items[1].keyEquivalentModifierMask == .shift,
            "\(menu.items.map(\.title))")
        if menu.items.count == 2, let action = menu.items[1].action { NSApp.sendAction(action, to: menu.items[1].target, from: menu.items[1]) }
        check("Copy Clean Link from a page's menu", board.string(forType: .string) ?? "nothing", clean)

        defaults.set(true, forKey: LinkCopy.swappedKey)
        await select("typed")
        check("swapped, ⇧⌘C copies as it is", await press(shifted), typed)
        check("swapped, ⌘C copies an address clean", await press(.maskCommand), clean)
        native(field, typed)
        check("swapped, ⌘C in one of Artemis's own fields", await press(.maskCommand), clean)
        record("link copy: swapped, the marks for clipboard histories stay", [.concealed, .transient].allSatisfy { board.types?.contains($0) == true })
        native(field, "go to \(typed) now")
        check("swapped, ⌘C never alters a longer text", await press(.maskCommand), "go to \(typed) now")
        field.removeFromSuperview()
        tab.copyLink()
        check("swapped, a tab's Copy Link copies clean", board.string(forType: .string) ?? "nothing", own)
        check("swapped, Copy Page Link copies as it is", copyRow(), whole)
        let swapped = NSMenu()
        swapped.addItem(withTitle: "Copy Link", action: nil, keyEquivalent: "").identifier = .init("WKMenuItemIdentifierCopyLink")
        (page as? ArtemisWebView)?.offerCleanCopy(URL(string: typed)!, in: swapped)
        record("link copy: swapped, a page's menu shows Copy Clean Link first", swapped.items.map(\.title) == ["Copy Clean Link", "Copy Link"], "\(swapped.items.map(\.title))")

        for (what, body, want) in [
            ("a page's own copy is kept", "<p id=it oncopy=\"event.preventDefault(); event.clipboardData.setData('text/plain', 'https://shop.example/own?gclid=x')\">https://shop.example/c?id=3&amp;gclid=x</p>", "https://shop.example/own?gclid=x"),
            ("a link written as its address", "<p id=it><a href=\"https://shop.example/c?id=3&gclid=x\">https://shop.example/c?id=3&amp;gclid=x</a></p>", clean),
        ] {
            page.loadHTMLString("<title>Blank</title>", baseURL: nil)
            await settle { tab.title == "Blank" }
            page.loadHTMLString("<title>Rich</title>\(body)", baseURL: URL(string: "https://page.example/"))
            await settle { tab.title == "Rich" }
            await select("it")
            check("swapped, ⌘C, \(what)", await press(.maskCommand), want)
            guard want == clean else { continue }
            let rich = board.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
            let link = rich.flatMap { $0.length > 0 ? $0.attribute(.link, at: 0, effectiveRange: nil) as? URL : nil }
            record(
                "link copy: swapped, the rich copy is cleaned with the plain one",
                rich?.string == clean && link?.absoluteString == clean && board.data(forType: .html) == nil, "\(rich?.string ?? "none"), \(link?.absoluteString ?? "no link")")
        }
        page.loadHTMLString(
            "<title>Elsewhere</title><p id=it><a href=\"https://other.example/?gclid=x\">https://shop.example/c?id=3&amp;gclid=x</a></p>",
            baseURL: URL(string: "https://page.example/"))
        await settle { tab.title == "Elsewhere" }
        for (on, target) in [(false, "https://other.example/"), (true, "https://other.example/?gclid=x")] {
            defaults.set(on, forKey: LinkCopy.swappedKey)
            await select("it")
            check("an address whose link leads elsewhere, switch \(on ? "on" : "off"), ⌘C copies it as it is", await press(.maskCommand), typed)
            check("an address whose link leads elsewhere, switch \(on ? "on" : "off"), ⇧⌘C copies its link", await press(shifted), target)
        }
        let writes = LabClipboard.realWrites() - real
        record("link copy: the Mac's clipboard was never written", writes == 0, "\(writes) writes")
    }
}
#endif
