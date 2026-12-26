// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// what a tab's page state keeps of typed text: words come back, a card or code never reaches the disk
    static func testTypedText(manager: TabManager) async {
        let card = "4242424242424242", code = "86420975", words = "kept words", shown = "made-up-secret"
        let server = LiveLoopback(reply: { path, port in
            let fields = """
                <input id=card autocomplete=cc-number><input id=code autocomplete=one-time-code><textarea id=area></textarea>
                """
            let form: String
            switch path.split(separator: "?").first ?? "" {
            case "/labelled": form = fields
            case "/bare": form = "<input name=field7><textarea></textarea>"
            case "/named": form = "<label>Card number <input name=q1></label><textarea></textarea>"
            case "/unmarked":
                form = "<label>One-time passcode <input id=u1></label><span id=t2>Backup code</span><input id=u2 aria-labelledby=t2>"
                    + "<label>Security code <input id=u3></label><label>Order note <input id=u4></label><div>"
                    + String(repeating: "<span><input maxlength=1></span>", count: 6) + "</div>"
            case "/framed": form = "<iframe src='/labelled'></iframe><textarea></textarea>"
            case "/across": form = "<iframe src='http://localhost:\(port)/labelled'></iframe><textarea></textarea>"
            case "/secret": form = "<input type=password id=pw><textarea id=area></textarea>"
            case "/onecode": form = "<input id=code autocomplete=one-time-code><textarea id=area></textarea>"
            case "/post/5555555555554444": form = "<textarea></textarea>"
            case "/words": form = "<textarea></textarea><input>"
            default: form = "<p>nothing to fill</p>"
            }
            let html = """
                <title>form</title><body>\(form)<script>
                function put(id, text) {
                  document.getElementById(id).focus()
                  document.execCommand('insertText', false, text)
                }
                function type(card, code, words) {
                  for (const f of document.querySelectorAll('input,textarea')) {
                    f.focus()
                    document.execCommand('insertText', false, f.id == 'code' ? code : f.id == 'card' || f.name ? card : words)
                  }
                }
                addEventListener('message', e => type(...e.data))
                </script></body>
                """
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close"
            return Data("\(head)\r\n\r\n\(html)".utf8)
        })
        guard let server else { return record("typed text: a served form", false) }
        defer { server.close() }
        let base = "http://127.0.0.1:\(server.port)"
        var opened: [BrowserTab] = []
        defer { for tab in opened { manager.close(tab, files: false) } }

        func js(_ tab: BrowserTab, _ script: String) async -> String {
            (try? await tab.webView.evaluateJavaScript(script)) as? String ?? "no page"
        }
        func loaded(_ tab: BrowserTab, _ path: String) async {
            await settle(.seconds(6)) { tab.title == "form" && !tab.isLoading && tab.webView.url?.path == path }
            manager.isCommandBarVisible = false
        }
        func open(_ path: String) async -> BrowserTab {
            let tab = manager.newTab(url: URL(string: base + path)!, select: true)
            opened.append(tab)
            await loaded(tab, path)
            try? await Task.sleep(for: .milliseconds(300))
            return tab
        }
        func type(_ tab: BrowserTab, card: String = card) async {
            _ = await js(tab, "type('\(card)', '\(code)', '\(words)'); frames[0]?.postMessage(['\(card)', '\(code)', '\(words)'], '*'); ''")
            try? await Task.sleep(for: .milliseconds(400))
        }
        /// the page leaves the screen, and what WebKit keeps of it is written as a quit writes it
        func hide() async {
            opened.append(manager.newTab(url: nil, select: true))
            manager.isCommandBarVisible = false
            try? await Task.sleep(for: .milliseconds(1500))
            manager.saveNow()
        }
        func kept(_ data: Data?, _ text: String) -> Bool {
            guard let data else { return false }
            return data.range(of: Data(text.utf8)) != nil || data.range(of: text.data(using: .utf16LittleEndian)!) != nil
        }
        func onDisk(_ tab: BrowserTab) -> String {
            let data = TabStateStore.read(tab.id)
            let held = [("card", card), ("code", code), ("words", words)].filter { kept(data, $0.1) }.map(\.0)
            return data == nil ? "no file" : held.isEmpty ? "neither" : held.joined(separator: "+")
        }
        func isClean(_ found: String) -> Bool { !found.contains("card") && !found.contains("code") }
        let values = "[...document.querySelectorAll('input,textarea')].map(f => f.value).join('|')"

        testCardNumbers()

        let plain = await open("/words")
        await type(plain)
        await hide()
        record("typed text: words typed in a tab left behind are on disk", onDisk(plain) == "words", onDisk(plain))

        for (path, name) in [
            ("/labelled", "labelled fields"), ("/named", "a field only its label names"), ("/bare", "a field nothing names"),
            ("/framed", "a frame"), ("/across", "another site's frame"),
        ] {
            let tab = await open(path)
            await type(tab, card: path == "/bare" ? "4242-4242-4242-4242" : card)
            await hide()
            let found = path == "/bare" && kept(TabStateStore.read(tab.id), "4242-4242") ? "card" : onDisk(tab)
            record("typed text: a card or code in \(name) stays off the disk", isClean(found), found)
        }

        let scripted = await open("/labelled")
        _ = await js(scripted, "document.getElementById('card').value = '\(card)'; ''")
        await hide()
        record("typed text: a card a script put in stays off the disk", isClean(onDisk(scripted)), onDisk(scripted))

        let digits = await open("/bare")
        await type(digits, card: "4242424242424241")
        await hide()
        record("typed text: a long number that is no card is kept", kept(TabStateStore.read(digits.id), "4242424242424241"))

        let beside = await open("/start")
        beside.load(URL(string: base + "/bare")!)
        await loaded(beside, "/bare")
        await type(beside)
        await hide()
        let besideDisk = onDisk(beside)
        beside.hibernate()
        let besideSlept = beside.isHibernated
        manager.focus(beside)
        await loaded(beside, "/bare")
        try? await Task.sleep(for: .milliseconds(500))
        let besideBack = await js(beside, values), pages = beside.webView.backForwardList.backList.map(\.url.path)
        record("typed text: a card costs its tab only the card's digits: the words and the pages before it come back",
            besideDisk == "words" && besideSlept && besideBack == "****************|\(words)" && pages == ["/start"],
            "\(besideDisk), asleep \(besideSlept), '\(besideBack)', back \(pages)")

        for path in ["/labelled", "/framed"] {
            let paid = await open("/start")
            paid.load(URL(string: base + path)!)
            await loaded(paid, path)
            await type(paid)
            if path == "/framed" {
                _ = await js(paid, "frames[0].location = '/thanks'; ''")
                try? await Task.sleep(for: .milliseconds(800))
            }
            _ = await js(paid, "location = '/receipt'; ''")
            await loaded(paid, "/receipt")
            await hide()
            let receipt = onDisk(paid)
            _ = await js(paid, "location = '/more'; ''")
            await loaded(paid, "/more")
            manager.saveNow()
            let more = onDisk(paid)
            record("typed text: a card typed \(path == "/framed" ? "in a frame" : "on the page") before the receipt stays off the disk",
                isClean(receipt) && isClean(more), "receipt \(receipt), a page later \(more)")
            guard path == "/labelled" else { continue }
            manager.focus(paid)
            if let start = paid.webView.backForwardList.backList.first { paid.webView.go(to: start) }
            await loaded(paid, "/start")
            _ = await js(paid, "location = '/words'; ''")
            await loaded(paid, "/words")
            await type(paid)
            await hide()
            record("typed text: with the checkout gone from its history the tab keeps its state again", onDisk(paid) == "words",
                onDisk(paid))
        }

        let app = await open("/labelled")
        await type(app)
        _ = await js(app, "history.pushState({}, '', '/step2'); history.pushState({}, '', '/step3'); ''")
        await hide()
        let steps = onDisk(app)
        manager.focus(app)
        _ = await js(app, "location = '/receipt'; ''")
        await loaded(app, "/receipt")
        await hide()
        record("typed text: a checkout of several steps in one page stays off the disk", isClean(steps) && isClean(onDisk(app)),
            "steps \(steps), receipt \(onDisk(app))")

        for (path, name, turns) in [
            ("/secret", "a password shown as text", ["text"]), ("/onecode", "a login code", []),
            ("/secret", "a password shown and hidden again", ["text", "password"]),
        ] {
            let tab = await open(path)
            let secret = path == "/secret" ? "put('pw', '\(shown)')" : "put('code', '\(code)')"
            _ = await js(tab, "put('area', '\(words)'); \(secret); ''")
            for turn in turns {
                _ = await js(tab, "pw.type = '\(turn)'; put('pw', '+'); ''")
                try? await Task.sleep(for: .milliseconds(300))
            }
            let typed = await js(tab, "window.pw ? pw.type + ' ' + pw.value : code.value")
            await hide()
            let data = TabStateStore.read(tab.id)
            record("typed text: \(name) stays off the disk, and the words beside it are kept",
                typed.contains(path == "/secret" ? shown : code) && kept(data, words) && !kept(data, shown) && !kept(data, code),
                "\(onDisk(tab)), password \(kept(data, shown)), field '\(typed)'")
        }

        let unmarked = await open("/unmarked")
        _ = await js(unmarked, "for (const id of ['u1', 'u2', 'u3']) put(id, '\(code)'); put('u4', '\(words)'); ''")
        let boxes = await js(unmarked, """
            const all = [...document.querySelectorAll('[maxlength="1"]')]
            for (const box of all) { box.focus(); document.execCommand('insertText', false, '7') }
            all.map(box => box.value + box.autocomplete).join(' ')
            """)
        await hide()
        record("typed text: a code only its label names, or in a row of one-digit boxes, stays off the disk, and the note beside it is kept",
            onDisk(unmarked) == "words" && boxes == Array(repeating: "7off", count: 6).joined(separator: " "),
            "\(onDisk(unmarked)), boxes '\(boxes)'")

        let post = await open("/post/5555555555554444")
        await type(post)
        await hide()
        record("typed text: an address with a long number in it keeps its state", kept(TabStateStore.read(post.id), words), onDisk(post))

        let order = await open("/start")
        order.load(URL(string: base + "/labelled")!)
        await loaded(order, "/labelled")
        await type(order)
        _ = await js(order, """
            { const f = document.createElement('form'); f.method = 'post'; f.action = '/receipt'; document.body.append(f); f.submit() } ''
            """)
        await loaded(order, "/receipt")
        await hide()
        order.hibernate()
        let slept = order.isHibernated
        manager.saveNow()
        let sleeping = onDisk(order)
        var before = server.heads.count
        /// a paid order must come back as its last page, asked for plainly
        func plainReceipt() -> (Bool, String) {
            let asked = server.heads.dropFirst(before).compactMap { $0.split(separator: "\r\n").first.map(String.init) }
                .filter { !$0.contains("favicon") && !$0.contains("apple-touch") }
            return (!asked.isEmpty && asked.allSatisfy { $0.hasPrefix("GET /receipt ") }, asked.joined(separator: ", "))
        }
        manager.focus(order)
        await loaded(order, "/receipt")
        let woke = plainReceipt()
        record("typed text: a tab past its checkout sleeps off the disk and wakes on the receipt, paying nothing twice",
            slept && isClean(sleeping) && woke.0, "asleep \(slept), \(sleeping), asked for \(woke.1)")

        let login = await open("/secret")
        _ = await js(login, "put('pw', '\(shown)'); ''")
        _ = await js(login, """
            { const f = document.createElement('form'); f.method = 'post'; f.action = '/wrong'; pw.name = 'pw'; f.append(pw)
              document.body.append(f); f.submit() } ''
            """)
        await loaded(login, "/wrong")
        await hide()
        let refused = kept(login.webView.interactionState as? Data, shown)
        record("typed text: a password sent to a page that answers it stays off the disk",
            refused && !kept(TabStateStore.read(login.id), shown), "in the page's state \(refused), \(onDisk(login))")

        let bought = await open("/labelled")
        await type(bought)
        _ = await js(bought, "location = '/receipt'; ''")
        await loaded(bought, "/receipt")
        manager.close(bought, files: false)
        try? await Task.sleep(for: .milliseconds(1500))
        before = server.heads.count
        if let again = manager.reopenLastClosedTab() {
            opened.append(again)
            await loaded(again, "/receipt")
        }
        // WebKit may show it from its cache
        let reopened = plainReceipt(), landed = manager.selectedTab?.webView.url?.path ?? "nowhere"
        record("typed text: ⇧⌘T after a checkout opens the page after the card's",
            landed == "/receipt" && (reopened.0 || reopened.1.isEmpty), "at \(landed), asked for \(reopened.1)")

        let older = await open("/labelled")
        await type(older)
        await hide()
        let blob = older.webView.interactionState
        let file = AppStorageLocation.directory.appendingPathComponent("tabstate/\(plain.id.uuidString).state")
        let untouched = TabStateStore.read(post.id)
        try? (blob as? Data)?.write(to: file)
        let planted = onDisk(plain)
        UserDefaults.standard.removeObject(forKey: "tabStatesCheckedForSecrets")
        TabStateStore.dropOldSecrets()
        await settle(.seconds(10)) { UserDefaults.standard.bool(forKey: "tabStatesCheckedForSecrets") }
        let left = onDisk(plain)
        record("typed text: an older version's file with a card goes at launch, and only that one",
            planted.contains("card") && left == "no file" && untouched != nil && TabStateStore.read(post.id) == untouched
                && UserDefaults.standard.bool(forKey: "tabStatesCheckedForSecrets"),
            "was \(planted), now \(left)")
        let restored = BrowserTab(
            restoring: URL(string: base + "/labelled")!, pinned: false, dataStore: manager.dataStore(for: manager.currentSpace))
        restored.adopt(interactionState: blob)
        manager.wire(restored)
        manager.insert(restored, into: manager.currentSpace, select: true)
        opened.append(restored)
        restored.activateIfNeeded()
        await loaded(restored, "/labelled")
        try? await Task.sleep(for: .milliseconds(500))
        let back = await js(restored, values)
        restored.hasUnsavedState = true
        await hide()
        record("typed text: a card in an older file goes from page and disk once its tab is opened",
            isClean(onDisk(restored)) && !back.contains(card),
            "came back '\(back)', \(onDisk(restored))")

        for front in [false, true] {
            let tab = await open("/labelled")
            await type(tab)
            if !front { await hide() }
            manager.close(tab, files: false)
            try? await Task.sleep(for: .milliseconds(1500))
            guard let again = manager.reopenLastClosedTab() else { record("typed text: a closed form reopens", false); continue }
            opened.append(again)
            await loaded(again, "/labelled")
            try? await Task.sleep(for: .milliseconds(500))
            let text = await js(again, values)
            record("typed text: ⇧⌘T brings no card or code back, closed \(front ? "on screen" : "in the background")",
                !text.contains(card) && !text.contains(code) && text != "no page", text)
        }

        manager.saveNow()
        let folder = AppStorageLocation.directory.appendingPathComponent("tabstate")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let dirty = files.filter { file in [card, "4242-4242", code, shown].contains { kept(try? Data(contentsOf: file), $0) } }.count
        record("typed text: no state file holds a card or a code", dirty == 0, "\(dirty) of \(files.count)")
    }

    /// which numbers a page state loses, by the networks' published test numbers
    private static func testCardNumbers() {
        /// `text` as a state holds it, one or two bytes a character after its length, and what is left of it
        func left(_ text: String) -> [String] {
            [String.Encoding.isoLatin1, .utf16LittleEndian].map { encoding in
                let bytes = text.data(using: encoding)!
                let head = withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { Data($0) }
                let clean = SecretText.cleaned(head + bytes + Data([6, 0, 0, 0])) ?? Data()
                return String(data: clean.dropFirst(4).dropLast(4), encoding: encoding) ?? "unreadable"
            }
        }
        let cards = [
            "Visa": ["4242424242424242", "4111111111111111", "4222222222222"], "Mastercard": ["5555555555554444", "2223003122003222"],
            "Amex": ["378282246310005", "371449635398431"], "Discover": ["6011111111111117", "6011000990139424"],
            "JCB": ["3566002020360505", "3530111333300000"], "Diners": ["30569309025904", "36227206271667"],
            "UnionPay": ["6200000000000005", "6205500000000000004"], "Maestro": ["6759649826438453", "6304000000000000", "6799990100000000019"],
        ]
        for (brand, numbers) in cards.sorted(by: { $0.key < $1.key }) {
            let missed = numbers.flatMap { number in
                let own = [13: [4, 3, 3, 3], 14: [4, 6, 4], 15: [4, 6, 5], 19: [6, 13]][number.count]
                return [number] + [Array(repeating: 4, count: (number.count + 3) / 4), own].compactMap(\.self).flatMap { sizes in
                    var rest = Substring(number)
                    let groups = sizes.map { size in
                        defer { rest = rest.dropFirst(size) }
                        return rest.prefix(size)
                    }
                    return [" ", "-", ".", "\u{a0}"].map { groups.joined(separator: $0) }
                }
            }.filter { form in
                let stars = form.replacing(/\d/, with: "*")
                return left(form) != [stars, stars] || left("pay \(form), 12/27") != ["pay \(stars), 12/27", "pay \(stars), 12/27"]
            }
            record("typed text: \(brand) numbers are taken out, plain, spaced, dashed and dotted", missed.isEmpty, "\(missed)")
        }
        /// two fields' texts as a state holds them: each its length, its size in bytes, then two bytes a character
        func fields(_ first: String, _ second: String) -> Data {
            [first, second].reduce(into: Data()) { state, text in
                state += Data(count: (4 - state.count % 4) % 4)
                withUnsafeBytes(of: UInt32(text.utf16.count).littleEndian) { state += $0 }
                state += Data(count: (8 - state.count % 8) % 8)
                withUnsafeBytes(of: UInt64(text.utf16.count * 2).littleEndian) { state += $0 }
                state += text.data(using: .utf16LittleEndian)!
            }
        }
        // as a length, 48 to 57 reads as a digit
        let uneven = ["4242424242424242", "pay 4242 4242 4242 4242", "378282246310005", "no 378282246310005"].flatMap { text in
            [0, 1, 48, 50, 57].filter { length in
                let next = String(repeating: "w", count: length)
                return SecretText.cleaned(fields(text, next)) != fields(text.replacing(/\d/, with: "*"), next)
            }.map { "\(text) before \($0)" }
        }
        record("typed text: every digit of a card goes, and the length of the text after it stays", uneven.isEmpty, "\(uneven)")
        // bank numbers with a card's digits inside
        let lost = [
            "DE50 3665 8416 0281 7062 84", "GB94 NWBK 6380 4520 2806 44", "FI30 5018 0008 4854 32", "DE50\u{a0}3665\u{a0}8416\u{a0}0281\u{a0}7062\u{a0}84",
            "https://shop.example/4242.4242.4242.4242", "4242424242424241",
            "/post/5555555555554444", "https://shop.example/a?id=4242424242424242",
        ].filter { text in left(text) != [text, text] }
        // each adds up as a card's does, but is written as no card is
        let ordinary = [
            "order 5066036980585", "01681 367232 03811 603281", "63920 84478 61749 24636 92840", "35012296-68962087-42948930-36526379",
            "579 666 886 950 350", "4242-4242 4242-4242",
        ].filter { left($0) != [$0, $0] }
        record("typed text: order numbers, telephone numbers and lists of figures stay", ordinary.isEmpty, "\(ordinary)")
        let named = ["https://shop.example/a?cardnumber=4242424242424242&x=1", "/pay?card_no=4242-4242-4242-4242"]
            .filter { left($0).contains($0) }
        record("typed text: bank numbers and numbers in addresses stay, unless the address calls it a card's",
            lost.isEmpty && named.isEmpty, "lost \(lost), missed \(named)")
    }
}
#endif
