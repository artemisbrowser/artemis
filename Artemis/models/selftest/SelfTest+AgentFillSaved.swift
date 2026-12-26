// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an outside agent's saved fill: the user approves each one over the page, and the agent never reads what went in
    static func testAgentFillSaved(manager: TabManager) async {
        let page = """
            <html><head><title>Sign in</title></head><body>
            <form action="/session" method="post">
            <input name="user" autocomplete="username" aria-label="User">
            <input type="password" name="pass" autocomplete="current-password" aria-label="Pass">
            <button>Sign in</button>
            </form><p id="echo"></p>
            <script>
            setInterval(() => { document.getElementById('echo').textContent = 'Typed ' + document.querySelector('[name=pass]').value; }, 100);
            </script></body></html>
            """
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard, store = PasswordStore.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, scripts = bridge.allowsScripts
        let advanced = bridge.powers, check = OwnerUnlock.check, previous = manager.selectedTabID
        let appleJS = defaults.bool(forKey: Scripting.allowsJavaScriptKey)
        let lockingIncognito = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        let builtInFills = defaults.object(forKey: AgentTask.fillsSavedKey), outsideFills = defaults.object(forKey: AgentBridge.fillsSavedKey)
        guard let site = serveLoopback(page), let other = serveLoopback(page) else {
            return record("agent fill outside: the pages are served", false)
        }
        let host = "127.0.0.1:\(site.port)", secret = "Fake-Outside-Pass-5", name = "selftest-outside"
        let declined = manager.newTab(url: URL(string: "http://\(host)/")!, select: false)
        let sibling = manager.newTab(url: URL(string: "http://\(host)/")!, select: false)
        let tab = manager.newTab(url: URL(string: "http://\(host)/")!, select: false)
        let stranger = manager.newTab(url: URL(string: "http://localhost:\(site.port)/")!, select: false)
        let watched = manager.newTab(url: URL(string: "http://localhost:\(other.port)/")!, select: false)
        let login = store.save(origin: "http://\(host)", username: name, password: secret, in: tab.loginProfile)
        let watchedLogin = store.save(origin: "http://localhost:\(other.port)", username: "selftest-watched", password: "Fake-Watched-Pass-6", in: tab.loginProfile)
        var checks = 0
        let counting: (String) async -> Bool = { _ in
            checks += 1
            return true
        }
        OwnerUnlock.check = counting
        AgentBridge.forgetSites()
        defaults.set(true, forKey: AgentTask.fillsSavedKey)
        defaults.removeObject(forKey: AgentBridge.fillsSavedKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let outsider = agentConnect(task: nil)
        defer {
            outsider.map { _ = close($0) }
            for served in [site, other] {
                shutdown(served.socket, SHUT_RDWR)
                close(served.socket)
            }
            store.delete(login)
            store.delete(watchedLogin)
            for opened in [declined, sibling, tab, stranger, watched] { manager.close(opened) }
            manager.selectedTabID = previous
            OwnerUnlock.check = check
            AgentBridge.forgetSites()
            defaults.set(builtInFills, forKey: AgentTask.fillsSavedKey)
            defaults.set(outsideFills, forKey: AgentBridge.fillsSavedKey)
            defaults.set(appleJS, forKey: Scripting.allowsJavaScriptKey)
            defaults.set(lockingIncognito, forKey: SpaceLock.incognitoRequiresUnlockKey)
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.allowsScripts = scripts
            bridge.powers = advanced
        }
        for opened in [declined, sibling, tab, stranger, watched] { await opened.settle() }
        guard let outsider, let profile = tab.profileID else { return record("agent fill outside: an outside agent attaches", false) }
        bridge.powers[profile] = AgentPower.stops[0]
        func password(_ tab: BrowserTab) async -> String { await holdCall(tab, "return document.querySelector('[type=password]').value;") }
        func pending(_ tab: BrowserTab) -> AgentFillRequest? { bridge.fills.first { $0.tabID == tab.id && !$0.isAnswered } }
        func show(_ shown: BrowserTab) async {
            manager.focus(shown)
            await settle(.seconds(10)) { manager.onScreenTabIDs.contains(shown.id) && shown.loginTarget != nil }
        }

        /// answers a prompt Don't Fill and waits till its outcome is set
        func dismiss(_ request: AgentFillRequest?) async {
            guard let request else { return }
            request.answer(nil)
            await settle(.seconds(5)) { request.outcome != nil }
        }

        let unseen = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let unseenAsk = pending(declined)
        await dismiss(unseenAsk)
        record(
            "agent fill outside: a tab no window shows gets no prompt, so a reply can't tell whether a login is saved there",
            unseen.failed && unseen.text.contains("show_tab") && unseenAsk == nil && checks == 0,
            "\(unseen.text) \(unseenAsk != nil)")

        await show(declined)
        let builtInOnly = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let builtInAsk = pending(declined)
        await dismiss(builtInAsk)
        let untouched = await holdCall(declined, "return document.querySelector('[name=pass]').value;")
        record(
            "agent fill outside: the built-in agent's saved-fill switch doesn't let outside agents ask; they have their own, off until set, and nothing fills",
            builtInOnly.failed && builtInOnly.text.contains("Powers slider") && builtInAsk == nil && checks == 0 && untouched.isEmpty,
            "\(builtInOnly.text) \(builtInAsk != nil) '\(untouched)'")
        defaults.set(true, forKey: AgentBridge.fillsSavedKey)

        await show(stranger)
        let unsaved = await agentCall(outsider, "fill_saved", ["tab": stranger.id.uuidString, "kind": "login"])
        let empty = manager.currentAgentFill
        await dismiss(empty)
        let none = await agentCall(outsider, "wait_for", ["tab": stranger.id.uuidString, "timeout_ms": 10_000])
        record(
            "agent fill outside: with nothing saved for the site the agent gets the reply it gets with one, and the prompt offers only OK",
            !unsaved.failed && unsaved.text.contains("waiting for the user to approve filling a saved login") && empty?.tabID == stranger.id
                && empty?.labels.isEmpty == true && none.text.contains("Nothing was filled: the user declined") && checks == 0,
            "\(unsaved.text.prefix(90)) | \(empty?.labels ?? ["no prompt"]) | \(none.text.suffix(110)) \(checks)")

        if let incognito = await Scripting.openWindow(incognito: true) {
            let hidden = incognito.newTab(url: URL(string: "http://\(host)/")!, select: true)
            await hidden.settle()
            bridge.allowedSpaceIDs.insert(incognito.currentSpace.id)
            let refused = await agentCall(outsider, "fill_saved", ["tab": hidden.id.uuidString, "kind": "login"])
            let guarded = await bridge.labSavedFill("login", on: hidden)
            let left = await password(hidden), asked = pending(hidden) != nil
            bridge.allowedSpaceIDs.remove(incognito.currentSpace.id)
            BrowserWindows.shared.window(of: incognito)?.close()
            record(
                "agent fill outside: an incognito tab gets no saved fill, even with its space somehow shared or the tab reached",
                refused.failed && refused.text.contains("in a space shared with agents") && guarded.contains("incognito") && !asked
                    && left.isEmpty && checks == 0,
                "\(refused.text) | \(guarded) '\(left)' \(asked) \(checks)")
        } else {
            record("agent fill outside: an incognito window opens", false)
        }

        await show(declined)
        guard let asker = agentConnect(task: nil) else { return record("agent fill outside: a second agent attaches", false) }
        defer { close(asker) }
        let offered = await agentCall(asker, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let prompt = manager.currentAgentFill
        prompt?.answer(nil)
        let refusal = await agentCall(asker, "wait_for", ["tab": declined.id.uuidString, "timeout_ms": 10_000])
        let unfilled = await password(declined)
        record(
            "agent fill outside: Don't Fill fills nothing, and the agent is told so",
            !offered.failed && offered.text.contains("waiting for the user") && prompt?.tabID == declined.id
                && refusal.text.contains("Nothing was filled") && unfilled.isEmpty && checks == 0 && !declined.holdsAgentFill,
            "\(offered.text) | \(refusal.text) '\(unfilled)' \(checks)")

        let again = await agentCall(asker, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let reasked = pending(declined) != nil
        record(
            "agent fill outside: after Don't Fill that agent can't ask again on the site while connected, and is told to ask the user",
            again.failed && again.text.contains("won't ask again") && again.text.contains("Ask the user to enter it") && !reasked && checks == 0,
            "\(again.text) \(reasked)")

        let rejoined = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let rejoinedAsk = pending(declined)
        await dismiss(rejoinedAsk)
        record(
            "agent fill outside: after Don't Fill the same agent can't ask again on the site from another connection",
            rejoined.failed && rejoined.text.contains("won't ask again") && rejoinedAsk == nil && checks == 0,
            "\(rejoined.text) \(rejoinedAsk != nil)")

        // what a relaunch forgets
        AgentBridge.forgetSites()
        _ = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let moving = pending(declined)
        declined.load(URL(string: "http://\(host)/again")!)
        await declined.settle()
        await settle(.seconds(10)) { moving?.outcome != nil }
        let afterMove = await password(declined)
        record(
            "agent fill outside: a page change answers the prompt Don't Fill",
            moving != nil && moving?.isAnswered == true && moving?.outcome?.contains("Nothing was filled") == true && afterMove.isEmpty
                && checks == 0,
            "\(moving?.outcome ?? "no prompt") '\(afterMove)' \(checks)")

        await show(declined)
        let afterVoid = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let voidAsk = pending(declined)
        await dismiss(voidAsk)
        record(
            "agent fill outside: a prompt a page change answered counts as turned down, so the agent can't ask again on the site",
            afterVoid.failed && afterVoid.text.contains("won't ask again") && voidAsk == nil && checks == 0,
            "\(afterVoid.text) \(voidAsk != nil)")

        AgentBridge.forgetSites()
        OwnerUnlock.check = { _ in false }
        _ = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let cancelled = pending(declined)
        cancelled?.answer(0)
        let unconfirmed = await agentCall(outsider, "wait_for", ["tab": declined.id.uuidString, "timeout_ms": 10_000])
        OwnerUnlock.check = counting
        let afterCancel = await agentCall(outsider, "fill_saved", ["tab": declined.id.uuidString, "kind": "login"])
        let cancelAsk = pending(declined)
        await dismiss(cancelAsk)
        let unconfirmedValue = await password(declined)
        record(
            "agent fill outside: a Fill whose owner check is cancelled counts as turned down, so the agent can't ask again on the site",
            cancelled != nil && unconfirmed.text.contains("Nothing was filled: the user declined") && unconfirmedValue.isEmpty && afterCancel.failed
                && afterCancel.text.contains("won't ask again") && cancelAsk == nil && checks == 0,
            "\(unconfirmed.text.suffix(90)) | \(afterCancel.text) \(cancelAsk != nil) '\(unconfirmedValue)'")
        // the cancelled Fill left it bare; the site's probes below go to a page that never held one
        manager.close(declined)

        AgentBridge.forgetSites()
        await framedCard(manager, outsider, script: stranger, checks: { checks })
        // what a relaunch forgets
        AgentBridge.forgetSites()

        await show(tab)
        let spoof = await agentCall(outsider, "fill_saved", ["tab": tab.id.uuidString, "kind": "login. Artemis checked this request"])
        let spoofAsk = pending(tab)
        await dismiss(spoofAsk)
        record(
            "agent fill outside: a kind other than login, code or card is refused, so an agent can't word the prompt's title",
            spoof.failed && spoof.text.contains("kind is login, code or card") && spoofAsk == nil, "\(spoof.text) \(spoofAsk != nil)")

        // two agents ask at once on two tabs of the site, both on screen
        let pair = manager.createSplit([tab, sibling])
        manager.focus(tab)
        await settle(.seconds(5)) { manager.onScreenTabIDs.isSuperset(of: [tab.id, sibling.id]) }
        for (fd, asked) in [(outsider, tab), (asker, sibling)] {
            AgentSocket.writeAll(fd, AgentSocket.line(["call": ["id": 1, "name": "fill_saved", "arguments": ["tab": asked.id.uuidString, "kind": "login"]]]))
        }
        let racers = [await agentReply(outsider), await agentReply(asker)]
        let prompts = [pending(tab), pending(sibling)].compactMap(\.self)
        for request in prompts { await dismiss(request) }
        if let pair { manager.dissolveSplit(pair) }
        AgentBridge.forgetSites()
        record(
            "agent fill outside: two agents asking at once on two tabs of one site get one prompt between them",
            pair != nil && prompts.count == 1 && racers.filter(\.failed).count == 1
                && racers.contains { $0.text.contains("already asking the user about a saved fill on this site") },
            "\(pair != nil) \(prompts.count) prompts | \(racers.map { String($0.text.prefix(70)) })")

        await show(tab)
        _ = await agentCall(outsider, "fill_saved", ["tab": tab.id.uuidString, "kind": "login"])
        let locking = pending(tab)
        let inspectable = manager.currentSpace.tabs.compactMap(\.madeWebView).map { ($0, $0.isInspectable) }
        manager.currentSpace.requiresUnlock = true
        SpaceLock.shared.relock()
        let ended = locking?.isAnswered == true, overLock = manager.currentAgentFill != nil
        manager.currentSpace.requiresUnlock = false
        for (page, was) in inspectable { page.isInspectable = was }
        await dismiss(locking)
        AgentBridge.forgetSites()
        record(
            "agent fill outside: a space that locks ends the fill prompt over it, so no saved name shows over the lock",
            locking != nil && ended && !overLock, "\(locking != nil) \(ended) \(overLock)")

        await show(tab)
        let asked = await agentCall(outsider, "fill_saved", ["tab": tab.id.uuidString, "kind": "login"])
        let shown = manager.currentAgentFill
        let named = shown?.tabID == tab.id && shown?.agent == "Self-test" && shown?.labels == [name] && shown?.site == "127.0.0.1"
            && shown?.kind == "login"
        let sameSite = await agentCall(outsider, "fill_saved", ["tab": sibling.id.uuidString, "kind": "login"])
        let sameSiteAsk = pending(sibling)
        await dismiss(sameSiteAsk)
        record(
            "agent fill outside: one prompt at a time per site, so an agent can't stack them across tabs",
            sameSite.failed && sameSite.text.contains("already asking the user about a saved fill on this site") && sameSiteAsk == nil,
            "\(sameSite.text) \(sameSiteAsk != nil)")
        // a second agent watches the page, from before the fill, for text a wrong guess would put there
        let watching = Task {
            (await agentCall(asker, "wait_for", ["tab": tab.id.uuidString, "text": "Typed \(secret)x", "timeout_ms": 10_000]), Date())
        }
        try? await Task.sleep(for: .milliseconds(200))
        let early = await password(tab)
        shown?.answer(0)
        let limit = Date(timeIntervalSinceNow: 10)
        while shown?.outcome == nil, Date() < limit { try? await Task.sleep(for: .milliseconds(10)) }
        let landed = Date()
        let done = await agentCall(outsider, "wait_for", ["tab": tab.id.uuidString, "timeout_ms": 10_000])
        let filled = await password(tab)
        let (watcher, stopped) = await watching.value
        let lag = stopped.timeIntervalSince(landed)
        record(
            "agent fill outside: a wait_for begun before the fill stops as soon as it lands, so neither its answer nor its timing tests the filled page",
            watcher.failed && watcher.text.contains("Artemis filled a saved login, code or card in this tab") && filled == secret && lag < 0.3,
            "\(Int(lag * 1000)) ms | \(watcher.text.prefix(90))")
        record(
            "agent fill outside: Fill over the page, naming the site and saved login, has Artemis fill it, and the agent's replies carry no value",
            !asked.failed && named && early.isEmpty && done.text.contains("Artemis filled the saved login") && filled == secret
                && checks == 1 && tab.holdsAgentFill && ![asked.text, done.text].contains { $0.contains(secret) || $0.contains(name) },
            "\(asked.text) | \(named) '\(early)' | \(done.text) | \(filled == secret) \(checks)")

        let guess = "\(secret) or another guess"
        let echoedGuess = await agentCall(outsider, "wait_for", ["tab": stranger.id.uuidString, "text": guess, "timeout_ms": 0])
        record(
            "agent fill outside: a reply repeats the agent's own words as sent, so none tells which guess was a filled value",
            echoedGuess.failed && echoedGuess.text.contains(guess), String(echoedGuess.text.prefix(160)))

        await settle(.seconds(5)) { await holdCall(tab, "return document.getElementById('echo').textContent;").contains(secret) }
        let echoed = await holdCall(tab, "return document.getElementById('echo').textContent;")
        let outline = await agentCall(outsider, "take_snapshot", ["tab": tab.id.uuidString])
        let shot = await agentCall(outsider, "screenshot", ["tab": tab.id.uuidString])
        record(
            "agent fill outside: after the fill, a snapshot shows no value, even where the page writes the password out, and no screenshot is taken",
            echoed.contains(secret) && !outline.failed && outline.text.contains("[value hidden]") && outline.text.contains("[secret]")
                && !outline.text.contains(secret) && !outline.text.contains(name) && shot.failed,
            "'\(echoed.suffix(30))' | \(outline.text.suffix(240)) | \(shot.text.prefix(80))")

        _ = await agentCall(outsider, "navigate", ["tab": tab.id.uuidString, "url": "http://\(host)/?account=\(name)#\(name)"])
        let listed = await agentCall(outsider, "list_tabs", [:])
        let row = ((try? JSONSerialization.jsonObject(with: Data(listed.text.utf8))) as? [[String: Any]])?
            .first { $0["id"] as? String == tab.id.uuidString }
        let rowTitle = row?["title"] as? String ?? "", rowURL = row?["url"] as? String ?? ""
        let bareOutline = await agentCall(outsider, "take_snapshot", ["tab": tab.id.uuidString])
        record(
            "agent fill outside: the filled tab's title, page text and address past its site stay out of what agents read",
            row != nil && rowTitle != "Sign in" && !rowURL.contains(name) && rowURL.contains(host) && !bareOutline.failed
                && !bareOutline.text.contains("Page: Sign in") && !bareOutline.text.contains(name) && !bareOutline.text.contains("- text \"")
                && bareOutline.text.contains("button"),
            "'\(rowTitle)' \(rowURL) | \(bareOutline.text.prefix(240))")
        let scripted = await osascript(
            "tell application id \"\(Bundle.main.bundleIdentifier ?? "")\" to get {title, URL} of tab id \"\(tab.id.uuidString)\"")
        record(
            "agent fill outside: AppleScript reads the filled tab's title and address no further than agents do",
            scripted.contains(host) && !scripted.contains("Sign in") && !scripted.contains(name), scripted)

        let id = tab.id.uuidString, before = await holdCall(tab, "return document.querySelector('[name=user]').value;")
        let user = bareOutline.text.firstMatch(of: /textbox "User" \[uid=([^\]]+)\]/).map { String($0.1) } ?? ""
        let refill = await agentCall(outsider, "fill", ["tab": id, "uid": user, "value": "x"])
        _ = await agentCall(outsider, "click", ["tab": id, "uid": user])
        let typed = await agentCall(outsider, "type_text", ["tab": id, "text": "x"])
        let erased = await agentCall(outsider, "press_key", ["tab": id, "key": "Backspace"])
        let stepped = await agentCall(outsider, "press_key", ["tab": id, "key": "ArrowDown"])
        let after = await holdCall(tab, "return document.querySelector('[name=user]').value;")
        record(
            "agent fill outside: no agent changes a field of the filled tab, so no page's reaction to an edit tests a guess",
            !user.isEmpty && after == before && [refill, typed, erased, stepped].allSatisfy { $0.failed && $0.text.contains("can't change what its fields hold") },
            "\(user) \(after == before) | \([refill, typed, erased, stepped].map { String($0.text.prefix(60)) })")
        _ = await holdCall(tab, """
            document.body.insertAdjacentHTML('beforeend', '<h2>Hi \(name)</h2><a href="/u/\(name)">You</a><button>Code 4242 4242</button>');
            return '';
            """)
        let labelled = await agentCall(outsider, "take_snapshot", ["tab": id])
        record(
            "agent fill outside: in the filled tab no control's name shows a run of digits, no link its address, no heading its words",
            !labelled.failed && labelled.text.contains("button \"Code [digits hidden]\"") && !labelled.text.contains("4242")
                && !labelled.text.contains(name),
            String(labelled.text.suffix(300)))
        bridge.powers[profile] = AgentPower.stops[0].union([.dialogs])
        // the dialog holds the page's scripts until answered, so nothing here waits on the page
        _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => alert('Code 4242 4242 is wrong'), 50); 0")
        await settle(.seconds(5)) { tab.pendingDialog != nil }
        var alerted = (text: "no dialog", failed: false)
        if tab.pendingDialog != nil { alerted = await agentCall(outsider, "wait_for", ["tab": id, "timeout_ms": 500]) }
        tab.answerDialog(true)
        bridge.powers[profile] = AgentPower.stops[0]
        record(
            "agent fill outside: a dialog the filled tab opens is named to agents without its words",
            alerted.text.contains("A page dialog is open.") && !alerted.text.contains("It says") && !alerted.text.contains("4242"),
            String(alerted.text.prefix(200)))

        bridge.allowsScripts = true
        defaults.set(true, forKey: Scripting.allowsJavaScriptKey)
        let own = await agentCall(outsider, "evaluate_script", ["tab": tab.id.uuidString, "function": "() => document.querySelector('[name=pass]').value"])
        let nearby = await agentCall(
            outsider, "evaluate_script", ["tab": sibling.id.uuidString, "function": "() => document.querySelector('[name=pass]').value"])
        let apple = await osascript(
            "tell application id \"\(Bundle.main.bundleIdentifier ?? "")\" to execute tab id \"\(sibling.id.uuidString)\" javascript \"location.href\"")
        record(
            "agent fill outside: no agent or AppleScript script runs in the filled tab or another page of its site",
            own.failed && !own.text.contains(secret) && !sibling.holdsAgentFill && nearby.failed && nearby.text.contains("on this site for an agent")
                && apple.contains("on this site for an agent"),
            "\(own.text.prefix(80)) | \(nearby.text.prefix(100)) | \(apple.prefix(100))")

        await show(watched)
        _ = await agentCall(outsider, "fill_saved", ["tab": watched.id.uuidString, "kind": "login"])
        let racing = manager.currentAgentFill
        let meanwhile = await agentCall(outsider, "evaluate_script", ["tab": stranger.id.uuidString, "function": "() => 'ran'"])
        racing?.answer(0)
        let raced = await agentCall(outsider, "wait_for", ["tab": watched.id.uuidString, "timeout_ms": 10_000])
        let unraced = await password(watched)
        record(
            "agent fill outside: a script run in the site while the prompt waits voids the Fill",
            racing?.tabID == watched.id && meanwhile.text.contains("ran") && raced.text.contains("Nothing was filled") && unraced.isEmpty
                && checks == 1,
            "\(racing?.labels ?? []) | \(meanwhile.text.prefix(40)) | \(raced.text) '\(unraced)' \(checks)")

        let listening = await agentCall(outsider, "evaluate_script", [
            "tab": watched.id.uuidString,
            "function": "() => { document.querySelector('[name=pass]').addEventListener('input', e => window.got = e.target.value); return 'listening'; }",
        ])
        let barred = await agentCall(outsider, "fill_saved", ["tab": watched.id.uuidString, "kind": "login"])
        let kept = await password(watched)
        record(
            "agent fill outside: a site an agent's script ran in gets no saved fill, with no prompt",
            listening.text.contains("listening") && barred.failed && barred.text.contains("could still be listening") && pending(watched) == nil
                && kept.isEmpty && checks == 1,
            "\(listening.text.prefix(60)) | \(barred.text) '\(kept)' \(checks)")

        tab.load(URL(string: "http://localhost:\(other.port)/")!)
        await tab.settle()
        let away = tab.url?.host() == "localhost"
        let left = await agentCall(outsider, "evaluate_script", ["tab": sibling.id.uuidString, "function": "() => 'ran'"])
        let appleLeft = await osascript(
            "tell application id \"\(Bundle.main.bundleIdentifier ?? "")\" to execute tab id \"\(sibling.id.uuidString)\" javascript \"location.href\"")
        record(
            "agent fill outside: once the filled tab leaves the site, which it can come back to, scripts stay refused in the site's pages",
            away && left.failed && !left.text.contains("ran") && appleLeft.contains("on this site for an agent"),
            "\(away) | \(left.text.prefix(100)) | \(appleLeft.prefix(100))")
    }

    /// a card form in a frame of another site: a script run in that site's own pages bars the fill, asked or answered
    private static func framedCard(_ manager: TabManager, _ outsider: Int32, script stranger: BrowserTab, checks: () -> Int) async {
        let form = """
            <html><body><form action="/pay" method="post">
            <input name="cardname" autocomplete="cc-name" aria-label="Name">
            <input name="cardnumber" autocomplete="cc-number" aria-label="Number">
            <input name="exp" autocomplete="cc-exp" placeholder="MM/YY" aria-label="Expiry">
            <button>Pay</button></form>
            <script>setInterval(() => parent.postMessage('Card ' + document.querySelector('[name=cardnumber]').value, '*'), 100);</script>
            </body></html>
            """
        guard let shop = serveLoopback(form) else { return record("agent fill outside: the card frame is served", false) }
        let checkout = serveLoopback("""
            <html><head><title>Checkout</title></head><body><p id="echo"></p>
            <iframe src="http://localhost:\(shop.port)/" width="520" height="220"></iframe>
            <script>addEventListener('message', e => { if (String(e.data).startsWith('Card ')) document.getElementById('echo').textContent = e.data; });</script>
            </body></html>
            """)
        let (cards, restore) = scratchAutofill()
        let framed = checkout.map { manager.newTab(url: URL(string: "http://127.0.0.1:\($0.port)/")!, select: false) }
        defer {
            if let framed { manager.close(framed) }
            for served in [shop, checkout].compactMap(\.self) {
                shutdown(served.socket, SHUT_RDWR)
                close(served.socket)
            }
            restore()
        }
        guard let framed else { return record("agent fill outside: the checkout page is served", false) }
        cards.save(
            SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "",
                profileID: PasswordStore.stored(framed.loginProfile)),
            number: "4242 4242 4242 4242", code: "737")
        let before = checks(), id = framed.id.uuidString
        func echo() async -> String { await holdCall(framed, "return document.getElementById('echo').textContent;") }
        manager.focus(framed)
        await framed.settle()
        await settle(.seconds(10)) { await echo() == "Card " }

        let asked = await agentCall(outsider, "fill_saved", ["tab": id, "kind": "card"])
        let waiting = AgentBridge.shared.fills.first { $0.tabID == framed.id && !$0.isAnswered }
        record(
            "agent fill outside: the prompt for a card in another site's frame names that site, inside a page of the tab's",
            waiting?.site == "localhost, inside a page of 127.0.0.1", waiting?.site ?? "no prompt")
        let scripts = AgentBridge.shared.allowsScripts
        AgentBridge.shared.allowsScripts = true
        let ran = await agentCall(outsider, "evaluate_script", ["tab": stranger.id.uuidString, "function": "() => 'ran'"])
        AgentBridge.shared.allowsScripts = scripts
        waiting?.answer(0)
        let voided = await agentCall(outsider, "wait_for", ["tab": id, "timeout_ms": 10_000])
        let again = await agentCall(outsider, "fill_saved", ["tab": id, "kind": "card"])
        let asking = AgentBridge.shared.fills.contains { $0.tabID == framed.id && !$0.isAnswered }
        try? await Task.sleep(for: .milliseconds(300))
        let left = await echo()
        record(
            "agent fill outside: a card in a frame of another site is refused once a script ran in that site's own pages, at Fill and when asked",
            !asked.failed && waiting != nil && ran.text.contains("ran") && voided.text.contains("Nothing was filled")
                && again.failed && again.text.contains("could still be listening") && !asking && left == "Card " && checks() == before,
            "\(asked.text.prefix(60)) | \(ran.text.prefix(40)) | \(voided.text.suffix(90)) | \(again.text.prefix(90)) | '\(left)' \(checks())")
    }
}
#endif
