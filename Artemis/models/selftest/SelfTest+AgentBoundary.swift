// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    private static let boundaryPage = #"""
        <html><head><title>Boundary</title></head><body><script>
        const port = location.port, path = location.pathname;
        document.write({
          '/login': `<form method=post action=/done><input name=user autocomplete=username aria-label="User"><input type=password name=pass autocomplete=current-password aria-label="Pass"><input id=otp autocomplete=one-time-code aria-label="Verify"><button>Sign in</button></form>`,
          '/other': `<p>Other page</p>`,
          '/signup': `<form method=post action=/done><input name=user autocomplete=username aria-label="User"><input type=password name=fresh autocomplete=new-password aria-label="New"><button>Join</button></form>`,
          '/card': `<form method=post action=/pay><input name=cardname autocomplete=cc-name aria-label="Name"><input name=cardnumber autocomplete=cc-number aria-label="Number"><input name=exp autocomplete=cc-exp aria-label="Expiry"><input name=cvc autocomplete=cc-csc aria-label="CVC"><button>Pay</button></form>`,
          '/reveal': `<input type=password id=k aria-label="Key"><input name=pwd aria-label="Word"><input name=pass aria-label="Phrase"><input id=pw aria-label="Entry">`,
          '/framed': `<p>Embed</p><iframe src="http://localhost:${port}/inner" width=480 height=200></iframe>`,
          '/plainframe': `<p>Embed</p><iframe src="http://localhost:${port}/other" width=480 height=200></iframe>`,
          '/inner': `<input autocomplete=one-time-code aria-label="Verify" value="482913"><input type=password id=k aria-label="Key">`,
          '/hop': `<input id=a aria-label="Note"><input type=password id=pw aria-label="Key"><input id=b aria-label="Plain">`,
        }[path] ?? '');
        if (path === '/reveal' || path === '/inner') {
          const k = document.getElementById('k');
          k.setAttribute('value', 'Fake-' + 'Reveal-9');
          k.type = 'text';
        }
        if (path === '/reveal') {
          document.querySelector('[name=pwd]').value = 'Fake-' + 'Pwd-8';
          document.querySelector('[name=pass]').value = 'Fake-' + 'Pass-7';
          document.getElementById('pw').value = 'Fake-' + 'Pw-6';
        }
        if (path === '/hop') document.getElementById('a').addEventListener('focus', () => document.getElementById('pw').focus());
        </script></body></html>
        """#

    /// what agents reach of a page Artemis filled for the user or an agent, of secrets a page reveals or frames, and of native typing
    static func testAgentBoundary(manager: TabManager) async {
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard, passwords = PasswordStore.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, scripts = bridge.allowsScripts
        let powers = bridge.powers, check = OwnerUnlock.check, previous = manager.selectedTabID
        let outsideFills = defaults.object(forKey: AgentBridge.fillsSavedKey)
        let (cards, restoreCards) = scratchAutofill()
        guard let site = serveLoopback(boundaryPage) else {
            restoreCards()
            return record("agent boundary: the pages are served", false)
        }
        let origin = "http://127.0.0.1:\(site.port)"
        var opened: [BrowserTab] = [], saved: [SavedLogin] = [], checks = 0, approves = true
        OwnerUnlock.check = { _ in
            checks += 1
            return approves
        }
        AgentBridge.forgetSites()
        defaults.set(true, forKey: AgentBridge.fillsSavedKey)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.allowsScripts = true
        let agent = agentConnect(task: nil)
        defer {
            agent.map { _ = close($0) }
            shutdown(site.socket, SHUT_RDWR)
            close(site.socket)
            for login in saved { passwords.delete(login) }
            for tab in opened {
                tab.labForgetFills()
                manager.close(tab)
            }
            manager.selectedTabID = previous
            OwnerUnlock.check = check
            AgentBridge.forgetSites()
            defaults.set(outsideFills, forKey: AgentBridge.fillsSavedKey)
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.allowsScripts = scripts
            bridge.powers = powers
            restoreCards()
        }
        func open(_ path: String) async -> BrowserTab {
            let tab = manager.newTab(url: URL(string: origin + path)!, select: true)
            opened.append(tab)
            await tab.settle()
            await settle(.seconds(10)) { tab.url?.path == path && !tab.webView.isLoading && manager.onScreenTabIDs.contains(tab.id) }
            return tab
        }
        func shut(_ tab: BrowserTab) {
            tab.labForgetFills()
            manager.close(tab)
            opened.removeAll { $0 === tab }
        }
        let first = await open("/login")
        guard let agent, let profile = first.profileID else { return record("agent boundary: an outside agent attaches", false) }
        bridge.powers[profile] = AgentPower.stops.last
        func call(_ tab: BrowserTab, _ name: String, _ extra: [String: Any] = [:]) async -> (text: String, failed: Bool) {
            await agentCall(agent, name, extra.merging(["tab": tab.id.uuidString]) { mine, _ in mine })
        }
        let login = passwords.save(origin: origin, username: "selftest-boundary", password: "Fake-Agent-Fill-4", in: first.loginProfile)
        passwords.setOneTimeCode(OneTimeCode("otpauth://totp/Boundary:selftest?secret=JBSWY3DPEHPK3PXP"), for: login)
        saved.append(login)
        let readPass = "() => document.querySelector('[type=password]')?.value ?? 'none'"
        // the person's own pick of the code field: a trusted ↓ in it
        func pickCode(_ tab: BrowserTab) async {
            _ = await holdCall(tab, "document.getElementById('otp').focus(); return '';")
            guard let window = tab.webView.window else { return }
            window.makeFirstResponder(tab.webView)
            let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: down, charactersIgnoringModifiers: down,
                    isARepeat: false, keyCode: 125)
                else { continue }
                if type == .keyDown { tab.webView.keyDown(with: event) } else { tab.webView.keyUp(with: event) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }

        let one = await bridge.labSavedFill("login", on: first, pick: 0)
        let two = await bridge.labSavedFill("login", on: first, pick: 0)
        await pickCode(first)
        let three = await bridge.labSavedFill("code", on: first, pick: 0)
        let checkout = await open("/card")
        cards.save(
            SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "",
                profileID: PasswordStore.stored(checkout.loginProfile)),
            number: "4242 4242 4242 4242", code: "737")
        let four = await bridge.labSavedFill("card", on: checkout, pick: 0)
        let asked = checks
        approves = false
        _ = await holdCall(first, "document.querySelector('[type=password]').value = ''; return '';")
        let refused = await bridge.labSavedFill("login", on: first, pick: 0)
        let left = await holdCall(first, "return document.querySelector('[type=password]').value;")
        approves = true
        record(
            "agent boundary: every agent fill, login, code or card, asks the device owner again, and a refusal fills nothing",
            [one, two, three, four].allSatisfy(\.isEmpty) && asked == 4 && !refused.isEmpty && left.isEmpty,
            "\([one, two, three, four, refused]) \(asked) '\(left)'")

        shut(first)
        shut(checkout)
        let after = await open("/other")
        let cookies = await call(after, "get_cookies")
        let fetched = await agentCall(agent, "repl", ["code": "await fetch('\(origin)/other', { tab: '\(after.id.uuidString)' })", "timeout_ms": 15_000])
        record(
            "agent boundary: once the tab Artemis filled for an agent closes, cookie tools and signed fetch still refuse its site until relaunch",
            cookies.failed && cookies.text.contains("filled a saved login") && fetched.text.contains("fetch won't send its sign-ins"),
            "\(cookies.text.prefix(120)) | \(fetched.text.prefix(160))")
        shut(after)

        AgentBridge.forgetSites()
        let secret = "Fake-User-Fill-3"
        let sibling = await open("/other")
        let user = await open("/login")
        await PasswordAutofill.shared.fill(
            username: "selftest-boundary", password: secret, into: LoginTarget(frame: nil, origin: origin, focused: true), in: user)
        let filled = await holdCall(user, "return document.querySelector('[type=password]').value;")
        let script = await call(user, "evaluate_script", ["function": readPass])
        let shot = await call(user, "screenshot")
        let cookie = await call(user, "get_cookies")
        let near = await call(sibling, "evaluate_script", ["function": "() => 6 * 7"])
        record(
            "agent boundary: a page Artemis filled for the user is bare to agents, and its site's other tabs run no agent script",
            filled == secret && script.failed && !script.text.contains(secret) && shot.failed && cookie.failed && near.failed,
            "'\(filled)' \(script.text.prefix(90)) | \(shot.text.prefix(60)) | \(cookie.text.prefix(60)) | \(near.text.prefix(60))")
        _ = await holdCall(user, "history.pushState({}, '', '/pushed'); return '';")
        await settle(.seconds(3)) { user.url?.path == "/pushed" }
        let pushed = await call(user, "evaluate_script", ["function": readPass])
        record(
            "agent boundary: a pushState in the page Artemis filled for the user keeps it bare",
            pushed.failed && !pushed.text.contains(secret), pushed.text.prefix(120).description)
        user.load(URL(string: origin + "/other")!)
        await user.settle()
        await settle(.seconds(10)) { user.url?.path == "/other" && !user.webView.isLoading }
        let moved = await call(user, "evaluate_script", ["function": "() => location.pathname"])
        let movedShot = await call(user, "screenshot")
        record(
            "agent boundary: once that tab loads another page, agents reach it again",
            !moved.failed && moved.text.contains("/other") && !movedShot.failed, "\(moved.text.prefix(90)) | \(movedShot.text.prefix(90))")
        user.webView.goBack()
        await settle(.seconds(10)) { user.url?.path == "/pushed" && !user.webView.isLoading }
        let back = await call(user, "evaluate_script", ["function": readPass])
        let backShot = await call(user, "screenshot")
        record(
            "agent boundary: going back to the page Artemis filled for the user makes it bare again",
            back.failed && !back.text.contains(secret) && backShot.failed, "\(back.text.prefix(90)) | \(backShot.text.prefix(90))")
        shut(user)
        shut(sibling)

        func userKind(_ path: String, _ fill: (BrowserTab) async -> Bool) async -> String {
            AgentBridge.forgetSites()
            let tab = await open(path)
            let wrote = await fill(tab)
            let refused = await call(tab, "evaluate_script", ["function": "() => 1"])
            shut(tab)
            return wrote && refused.text.contains("in this tab") ? "" : "\(path) wrote \(wrote): \(refused.text.prefix(80))"
        }
        let generated = await userKind("/signup") { tab in
            await PasswordAutofill.shared.fill(
                username: "", password: "Fake-Generated-2", generated: true, into: LoginTarget(frame: nil, origin: origin, focused: true), in: tab)
        }
        let code = await userKind("/login") { tab in
            await pickCode(tab)
            return await PasswordAutofill.shared.fillCode(login, into: LoginTarget(frame: nil, origin: origin, focused: true), in: tab)
        }
        let card = await userKind("/card") { tab in
            await Autofill.shared.refresh(tab)
            guard let frame = tab.autofillFrames.values.first(where: { $0.frame.isMainFrame && $0.kinds["card"] != nil }),
                let choice = Autofill.shared.choices("card", for: AutofillTarget(frame: frame.frame, origin: frame.origin), in: tab).first
            else { return false }
            return await Autofill.shared.fill(choice, into: AutofillTarget(frame: frame.frame, origin: frame.origin), in: tab)
        }
        record(
            "agent boundary: a generated password, a code or a card Artemis filled for the user makes its page bare too",
            [generated, code, card].allSatisfy(\.isEmpty), [generated, code, card].joined(separator: " | "))

        AgentBridge.forgetSites()
        let hidden = ["Fake-Reveal-9", "Fake-Pwd-8", "Fake-Pass-7", "Fake-Pw-6"]
        func reveals(deep: Bool) async -> String {
            bridge.powers[profile] = deep ? AgentPower.stops.last : AgentPower.stops[0]
            let tab = await open("/reveal")
            var replies = [await call(tab, "take_snapshot"), await call(tab, "screenshot")]
            if deep { replies += [await call(tab, "locate", ["selector": "input", "attribute": "value"]), await call(tab, "page_content")] }
            shut(tab)
            let leaked = replies.filter { reply in hidden.contains { reply.text.contains($0) } }.map { $0.text.prefix(300) }
            return leaked.isEmpty && replies[1].failed ? "" : "\(deep ? "deep" : "plain"): screenshot \(!replies[1].failed), leaked \(leaked)"
        }
        let plainWorld = await reveals(deep: false), deepWorld = await reveals(deep: true)
        record(
            "agent boundary: a password revealed before the agent's first look, and pass, pwd or pw fields, stay secret in both worlds",
            plainWorld.isEmpty && deepWorld.isEmpty, plainWorld + " " + deepWorld)

        let framed = await open("/framed")
        try? await Task.sleep(for: .seconds(1))
        let captures = [await call(framed, "screenshot"), await call(framed, "annotated_screenshot"), await call(framed, "pdf")]
        shut(framed)
        let clean = await open("/plainframe")
        try? await Task.sleep(for: .seconds(1))
        let cleanShot = await call(clean, "screenshot")
        shut(clean)
        record(
            "agent boundary: a code or revealed password in another site's frame keeps screenshots and PDFs from agents; a plain frame doesn't",
            captures.allSatisfy { $0.failed } && !cleanShot.failed,
            captures.map { "\($0.failed) \($0.text.prefix(60))" }.joined(separator: " | ") + " | clean \(cleanShot.text.prefix(60))")

        let unlisted = await open("/framed")
        try? await Task.sleep(for: .seconds(1))
        var blind: [(text: String, failed: Bool)] = []
        if let method = class_getInstanceMethod(WKWebView.self, NSSelectorFromString("_frames:")) {
            let none: @convention(block) (WKWebView, @escaping @convention(block) (AnyObject?) -> Void) -> Void = { _, done in done(nil) }
            let real = method_setImplementation(method, imp_implementationWithBlock(none))
            for name in ["screenshot", "annotated_screenshot", "pdf"] { blind.append(await call(unlisted, name)) }
            method_setImplementation(method, real)
        }
        shut(unlisted)
        let empty = await open("/empty")
        let emptyShot = await call(empty, "screenshot")
        shut(empty)
        let fresh = manager.newTab(url: URL(string: origin + "/empty")!, select: true)
        opened.append(fresh)
        let freshShot = await call(fresh, "screenshot")
        shut(fresh)
        record(
            "agent boundary: a page whose frames can't be listed isn't pictured; a blank page and one just opened are",
            blind.count == 3 && blind.allSatisfy { $0.failed && $0.text.contains("picture") } && !emptyShot.failed && !freshShot.failed,
            blind.map { "\($0.failed) \($0.text.prefix(60))" }.joined(separator: " | ")
                + " | blank \(emptyShot.text.prefix(60)) | fresh \(freshShot.text.prefix(60))")

        let shown = await open("/login")
        shown.holdsAgentFill = true
        let entity = TabEntity(shown)
        shut(shown)
        record(
            "agent boundary: Shortcuts see neither the title nor the page address of a tab Artemis filled",
            !entity.title.contains("Boundary") && entity.url?.path != "/login", "\(entity.title) \(entity.url?.absoluteString ?? "nil")")

        let hop = await open("/hop")
        let outline = await call(hop, "take_snapshot").text
        let moving = await call(hop, "fill", ["uid": uidOf("Note", in: outline), "value": "agent-words", "mode": "native"])
        let key = await holdCall(hop, "return document.getElementById('pw').value;")
        let plain = await call(hop, "fill", ["uid": uidOf("Plain", in: outline), "value": "agent-plain", "mode": "native"])
        let typed = await holdCall(hop, "return document.getElementById('b').value;")
        shut(hop)
        record(
            "agent boundary: native typing whose field a page swaps for a password field types nothing; a plain field still takes it",
            key.isEmpty && moving.failed && !plain.failed && typed == "agent-plain",
            "'\(key)' \(moving.text.prefix(100)) | \(plain.text.prefix(60)) '\(typed)'")
    }
}
#endif
