// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a press answers only the ask it was drawn on, pressed in the real windows
    static func testAskIdentity(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("asks: the window is up", false) }
        let previous = manager.selectedTabID
        let left = manager.newTab(url: nil, select: true), right = manager.newTab(url: nil, select: false)
        for tab in [left, right] { await load(tab, html: "<html><body>Asker</body></html>") }
        guard manager.createSplit([left, right]) != nil else { return record("asks: two pages split", false) }
        manager.selectedTabID = left.id
        await testPermissionPresses("a split", manager, window, [left, right])
        await testFillPresses(manager, window, [left, right])
        manager.close(right, files: false)
        manager.selectedTabID = left.id
        await testDialogPresses(left, window)
        await testCertificatePresses(left, window)
        await testPeekAsks(manager, window, over: left)
        await testSplitAsks(manager, window)
        manager.close(left, files: false)
        manager.selectedTabID = previous
        await testLockedAsks(manager, window)
        await testLockedPanels(manager, window)
        await testLeavePrompt(manager)

        let scoutWindow = ScoutWindow.open(URL(string: "about:blank")!)
        await settle { BrowserWindows.shared.manager(for: scoutWindow)?.selectedTab != nil }
        if let scout = BrowserWindows.shared.manager(for: scoutWindow), let tab = scout.selectedTab {
            await testPermissionPresses("Scout", scout, scoutWindow, [tab, tab])
        } else {
            record("asks: a Scout window opens", false)
        }
        scoutWindow.close()
    }

    private static func value(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }

    /// the outermost elements of `window`, web content aside, that `matches` picks
    private static func elements(in window: NSWindow, where matches: (NSObject) -> Bool) -> [NSObject] {
        func walk(_ e: NSObject, _ depth: Int) -> [NSObject] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            if matches(e) { return [e] }
            return (value(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { walk($0, depth + 1) }
        }
        return window.contentView.map { walk($0, 0) } ?? []
    }

    private static func controls(_ label: String, in window: NSWindow) -> [NSObject] {
        elements(in: window) { e in
            ["accessibilityLabel", "accessibilityTitle"].contains { value(e, $0) as? String == label }
                && e.responds(to: Selector(("accessibilityPerformPress")))
        }
    }

    private static func says(_ text: String, in window: NSWindow) -> Bool {
        let keys = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
        return !elements(in: window) { e in keys.contains { (value(e, $0) as? String)?.contains(text) == true } }.isEmpty
    }

    private static func press(_ controls: [NSObject]) {
        for control in controls { _ = control.perform(Selector(("accessibilityPerformPress"))) }
    }

    private static func arm() async { try? await Task.sleep(for: PermissionPrompt.armDelay + .milliseconds(400)) }
    private static func redraw() async { try? await Task.sleep(for: .milliseconds(100)) }

    private static func testPermissionPresses(_ place: String, _ manager: TabManager, _ window: NSWindow, _ askers: [BrowserTab]) async {
        let hosts = ["first.asks.example", "second.asks.example"], origins = hosts.map { "https://" + $0 }
        let store = askers[0].sitePermissions
        var heard: [PermissionDecision?] = [nil, nil]
        func ask() async {
            origins.forEach { store?.forget($0) }
            heard = [nil, nil]
            for i in 0...1 { manager.requestPermission([.camera], origin: origins[i], tab: askers[i]) { heard[i] = $0 } }
            await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
            await arm()
        }
        func remembered(_ i: Int) -> PermissionDecision? { store?.decision(for: origins[i], .camera, ephemeral: askers[i].isPrivate) }
        func settleAll() { askers.forEach(manager.denyPermissions) }

        await ask()
        press(controls("Remember this for \(hosts[0])", in: window))
        await redraw()
        var allow = controls("Allow", in: window)
        press(allow)
        press(allow)
        await redraw()
        record(
            "asks: a double-click on Allow answers only the site it was drawn for (\(place))",
            allow.count == 1 && heard == [.allow, nil] && remembered(0) == .allow && remembered(1) == nil, "\(allow.count) \(heard)")
        settleAll()

        await ask()
        press(controls("Remember this for \(hosts[0])", in: window))
        await redraw()
        allow = controls("Allow", in: window)
        press(allow)
        await redraw()
        let box = controls("Remember this for \(hosts[1])", in: window).last?.value(forKey: "accessibilityValue")
        let ticked = (box as? NSNumber)?.boolValue
        press(allow + controls("Allow", in: window))
        await redraw()
        record(
            "asks: the next site's prompt starts unticked, and an Allow at once grants it nothing (\(place))",
            heard == [.allow, nil] && ticked == false && remembered(1) == nil, "\(heard), box \(String(describing: box))")
        await arm()
        press(controls("Allow", in: window))
        await redraw()
        record(
            "asks: once armed, the next site's Allow allows it, unremembered (\(place))",
            heard == [.allow, .allow] && remembered(1) == nil, "\(heard)")
        settleAll()

        await ask()
        press(controls("Don't Allow", in: window))
        await redraw()
        record("asks: Don't Allow refuses the site drawn and leaves the next waiting (\(place))", heard == [.deny, nil], "\(heard)")
        settleAll()

        // one page moves on as its Allow is pressed
        if askers[0] !== askers[1] {
            await ask()
            allow = controls("Allow", in: window)
            manager.denyPermissions(of: askers[0])
            press(allow)
            await redraw()
            press(allow)
            await redraw()
            record("asks: a late Allow for a page that moved on answers nothing else (\(place))", heard == [.deny, nil], "\(heard)")
            settleAll()
        }
        origins.forEach { store?.forget($0) }
    }

    /// a real click at the middle of `control`; false when nothing is there to click
    private static func click(_ control: NSObject?, in window: NSWindow) -> Bool {
        guard let control, let frame = (value(control, "accessibilityFrame") as? NSValue)?.rectValue, !frame.isEmpty else { return false }
        let spot = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }
        return true
    }

    private static func inside(_ control: NSObject?, _ tab: BrowserTab, _ window: NSWindow) -> Bool {
        guard let control, let frame = (value(control, "accessibilityFrame") as? NSValue)?.rectValue else { return false }
        return window.convertToScreen(tab.webView.convert(tab.webView.bounds, to: nil)).contains(frame)
    }

    /// a Peek's page asks on the Peek, where a click reaches it; the page underneath asks on its own
    private static func testPeekAsks(_ manager: TabManager, _ window: NSWindow, over page: BrowserTab) async {
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        becomeKey(window)
        await settle(.seconds(60)) { window.isOnActiveSpace && window.isKeyWindow }
        let origins = ["https://page.asks.example", "https://peek.asks.example"]
        func open() async -> BrowserTab? {
            manager.peek(URL(string: "about:blank")!)
            guard let peek = manager.peekTab else { return nil }
            await load(peek, html: "<html><body>Peeked</body></html>", at: origins[1])
            origins.forEach { peek.sitePermissions?.forget($0) }
            await settle(.seconds(5)) { peek.webView.window != nil }
            try? await Task.sleep(for: .milliseconds(600))
            return peek
        }
        guard let peek = await open() else { return record("asks: a Peek opens", false) }
        defer { manager.closePeek() }

        var heard: PermissionDecision?
        manager.requestPermission([.camera], origin: origins[1], tab: peek) { heard = $0 }
        await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
        await arm()
        var allow = controls("Allow", in: window)
        let within = inside(allow.first, peek, window), clicked = click(allow.first, in: window)
        await settle(.seconds(2)) { heard != nil }
        record(
            "asks: a Peek's page asks on the Peek, and a click on Allow answers it",
            allow.count == 1 && within && clicked && heard == .allow,
            "\(allow.count) buttons, on the Peek \(within), heard \(String(describing: heard))")
        manager.denyPermissions(of: peek)

        for order in [[0, 1], [1, 0]] {
            var both: [PermissionDecision?] = [nil, nil]
            let askers = [page, peek]
            for i in order { manager.requestPermission([.camera], origin: origins[i], tab: askers[i]) { both[i] = $0 } }
            await settle(.seconds(5)) { controls("Allow", in: window).count == 2 }
            await arm()
            allow = controls("Allow", in: window)
            _ = click(allow.first { inside($0, peek, window) }, in: window)
            await settle(.seconds(2)) { both[1] != nil }
            record(
                "asks: with the page underneath asking \(order[0] == 0 ? "first" : "second"), a click on the Peek's Allow answers it alone",
                allow.count == 2 && both == [nil, .allow], "\(allow.count) buttons, heard \(both)")
            askers.forEach(manager.denyPermissions)
            await settle(.seconds(5)) { controls("Allow", in: window).isEmpty }
        }

        var filled: Int?
        AgentBridge.shared.setFills([
            AgentFillRequest(
                tabID: peek.id, session: AgentSession.ID(), agent: "Self-test", kind: "login",
                site: "peek.asks.example", labels: ["someone"]
            ) { filled = $1 }
        ])
        await settle(.seconds(5)) { !controls("Fill", in: window).isEmpty }
        await arm()
        let fill = controls("Fill", in: window)
        _ = click(fill.first, in: window)
        await settle(.seconds(2)) { filled != nil }
        record(
            "asks: an agent's saved fill for a Peek is on the Peek, and a click fills it", fill.count == 1 && filled == 0,
            "\(fill.count) \(String(describing: filled))")
        AgentBridge.shared.setFills([])

        heard = nil
        manager.requestPermission([.microphone], origin: origins[1], tab: peek) { heard = $0 }
        await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
        manager.closePeek()
        await settle(.seconds(5)) { controls("Allow", in: window).isEmpty }
        record(
            "asks: closing a Peek refuses its question and takes it off screen", heard == .deny && controls("Allow", in: window).isEmpty,
            "\(String(describing: heard))")

        guard let kept = await open() else { return record("asks: a Peek opens again", false) }
        heard = nil
        manager.requestPermission([.microphone], origin: origins[1], tab: kept) { heard = $0 }
        await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
        let tab = manager.promotePeek()
        await settle(.seconds(5)) { manager.peekTab == nil && inside(controls("Allow", in: window).first, kept, window) }
        await arm()
        allow = controls("Allow", in: window)
        press(allow)
        await redraw()
        record(
            "asks: a Peek made a tab keeps its question, and its Allow works there", tab === kept && allow.count == 1 && heard == .allow,
            "same page \(tab === kept), \(allow.count) buttons, heard \(String(describing: heard))")
        origins.forEach { kept.sitePermissions?.forget($0) }
        manager.close(kept, files: false)
        manager.selectedTabID = page.id
    }

    /// a split's question is over the pane that asked, names its site, and leaves the other panes their clicks
    private static func testSplitAsks(_ manager: TabManager, _ window: NSWindow) async {
        let old = window.frame, sites = ["one.split.example", "two.split.example"]
        window.setFrame(NSRect(x: old.minX, y: old.minY, width: 1280, height: 800), display: true)
        var tabs: [BrowserTab] = []
        for site in sites {
            let tab = manager.newTab(url: nil, select: true)
            await load(tab, html: "<html><title>Pane</title><body>Pane</body></html>", at: "https://\(site)/")
            tab.sitePermissions?.forget("https://\(site)")
            tabs.append(tab)
        }
        // open, the command bar takes every click on the page
        manager.isCommandBarVisible = false
        defer {
            tabs.forEach { manager.close($0, files: false) }
            window.setFrame(old, display: true)
        }
        var heard: [PermissionDecision?] = [nil, nil]
        func ask(_ i: Int) { manager.requestPermission([.camera], origin: "https://\(sites[i])", tab: tabs[i]) { heard[i] = $0 } }
        func up() async {
            await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
            await arm()
        }
        func gone() async { await settle(.seconds(5)) { controls("Allow", in: window).isEmpty } }
        func names(_ i: Int) -> Bool { controls("Remember this for \(sites[i])", in: window).count == 1 }
        func over(_ i: Int) -> Bool {
            ["Allow", "Don't Allow"].allSatisfy { label in
                let buttons = controls(label, in: window)
                return buttons.count == 1 && inside(buttons[0], tabs[i], window)
            } && names(i)
        }
        /// what a click on `tab`'s pane lands on, nil for its page
        func inTheWay(of tab: BrowserTab) -> String? {
            guard let content = window.contentView else { return "no content" }
            let page = tab.webView.convert(tab.webView.bounds, to: nil)
            // where the card would lie on this pane
            let hit = content.hitTest(content.superview?.convert(NSPoint(x: page.minX + 120, y: page.maxY - 60), from: nil) ?? .zero)
            return hit?.isDescendant(of: tab.webView) == true ? nil : hit.map { "\(type(of: $0))".prefix(40) + "" } ?? "nothing"
        }

        for axis in [SplitOrientation.columns, .rows] {
            guard let group = manager.createSplit(tabs, anchor: tabs[0], orientation: axis) else {
                return record("asks: a split opens", false)
            }
            await settle(.seconds(5)) { tabs.allSatisfy { $0.webView.window === window } }
            try? await Task.sleep(for: .milliseconds(800))
            for i in 0...1 {
                heard = [nil, nil]
                // the last question slides out over this pane after its controls are gone
                await settle(.seconds(2)) { inTheWay(of: tabs[1 - i]) == nil }
                let before = inTheWay(of: tabs[1 - i])
                ask(i)
                await up()
                let placed = over(i), during = inTheWay(of: tabs[1 - i])
                let clicked = click(controls("Allow", in: window).first, in: window)
                await settle(.seconds(2)) { heard[i] != nil }
                record(
                    "asks: in \(axis), pane \(i + 1)'s question is over it, and a click on Allow answers it",
                    placed && clicked && heard[i] == .allow && heard[1 - i] == nil, "over it \(placed), heard \(heard)")
                record(
                    "asks: in \(axis), pane \(i + 1)'s question leaves the other pane its clicks", before == nil && during == nil,
                    "before \(before ?? "the page"), during \(during ?? "the page")")
                await gone()
            }
            if axis == .columns { await inColumns(group) }
            manager.dissolveSplit(group)
            await settle(.seconds(5)) { manager.displayedSplitGroup == nil }
        }

        func inColumns(_ group: SplitGroup) async {
            heard = [nil, nil]
            ask(1)
            ask(0)
            await up()
            let first = over(1)
            press(controls("Don't Allow", in: window))
            await settle(.seconds(5)) { names(0) && controls("Allow", in: window).count == 1 }
            await arm()
            let second = over(0)
            press(controls("Don't Allow", in: window))
            await gone()
            record(
                "asks: with both panes asking, one question shows at a time, each over its own pane",
                first && second && heard == [.deny, .deny], "\(first) \(second), heard \(heard)")

            var filled: Int?
            AgentBridge.shared.setFills([
                AgentFillRequest(
                    tabID: tabs[1].id, session: AgentSession.ID(), agent: "Self-test", kind: "login", site: sites[1], labels: ["someone"]
                ) { filled = $1 }
            ])
            await settle(.seconds(5)) { !controls("Fill", in: window).isEmpty }
            await arm()
            let fill = controls("Fill", in: window), placed = inside(fill.first, tabs[1], window)
            _ = click(fill.first, in: window)
            await settle(.seconds(2)) { filled != nil }
            AgentBridge.shared.setFills([])
            record(
                "asks: an agent's saved fill is over the pane it is for", fill.count == 1 && placed && filled == 0,
                "\(fill.count), over it \(placed), \(String(describing: filled))")

            heard = [nil, nil]
            ask(1)
            await up()
            group.resize(path: [], boundary: 0, by: 0.1)
            try? await Task.sleep(for: .milliseconds(500))
            let follows = over(1)
            group.resize(path: [], boundary: 0, by: 0.18)
            group.endResize()
            try? await Task.sleep(for: .milliseconds(500))
            let pane = window.convertToScreen(tabs[1].webView.convert(tabs[1].webView.bounds, to: nil))
            let allow = controls("Allow", in: window)
            let edge = (allow.first.flatMap { value($0, "accessibilityFrame") } as? NSValue)?.rectValue ?? .zero
            let fits = pane.width < 340 && names(1) && !edge.isEmpty && edge.maxX <= pane.maxX && edge.maxX > pane.minX
            _ = click(allow.first, in: window)
            await settle(.seconds(2)) { heard[1] != nil }
            record("asks: a question follows its pane as the divider moves", follows)
            record(
                "asks: in a pane narrower than the card, the whole question stays in the window and works", fits && heard[1] == .allow,
                "pane \(pane), Allow \(edge), heard \(heard)")
            await gone()
        }
    }

    private static func testFillPresses(_ manager: TabManager, _ window: NSWindow, _ askers: [BrowserTab]) async {
        var heard: [Int?] = [nil, nil]
        let asks = askers.indices.map { i in
            AgentFillRequest(
                tabID: askers[i].id, session: AgentSession.ID(), agent: "Self-test", kind: "login",
                site: "site\(i).asks.example", labels: ["someone"]
            ) { heard[i] = $1 }
        }
        AgentBridge.shared.setFills(asks)
        defer { AgentBridge.shared.setFills([]) }
        await settle(.seconds(5)) { !controls("Fill", in: window).isEmpty }
        await arm()
        let fill = controls("Fill", in: window)
        press(fill)
        await redraw()
        press(fill + controls("Fill", in: window))
        await redraw()
        record(
            "asks: the next saved fill isn't filled by a press at once",
            fill.count == 1 && heard == [0, nil] && !asks[1].isAnswered, "\(fill.count) \(heard) \(asks[1].isAnswered)")
        await arm()
        press(controls("Fill", in: window))
        await redraw()
        record("asks: once armed, the next saved fill's button fills it", heard == [0, 0], "\(heard)")
    }

    private static func testDialogPresses(_ tab: BrowserTab, _ window: NSWindow) async {
        tab.webView.evaluateJavaScript("setTimeout(() => { window.__said = [confirm('one'), confirm('two')].join() }, 0); 0") { _, _ in }
        await settle(.seconds(5)) { !controls("OK", in: window).isEmpty }
        let ok = controls("OK", in: window)
        press(ok)
        await settle(.seconds(5)) { tab.pendingDialog?.message == "two" }
        press(ok)
        await redraw()
        let waits = tab.pendingDialog?.message == "two"
        await settle(.seconds(5)) { !controls("Cancel", in: window).isEmpty }
        press(controls("Cancel", in: window).suffix(1))
        var said: String?
        await settle(.seconds(5)) {
            said = try? await tab.webView.evaluateJavaScript("window.__said") as? String
            return said != nil
        }
        record(
            "asks: a second press on a page dialog's OK doesn't answer the page's next one",
            ok.count == 1 && waits && said == "true,false", "\(ok.count) \(waits) \(said ?? "-")")
        if tab.pendingDialog != nil { tab.answerDialog(false) }
    }

    /// Continue Anyway trusts the host and certificate of the error page it was drawn on, or nothing
    private static func testCertificatePresses(_ tab: BrowserTab, _ window: NSWindow) async {
        guard let trusts = tab.certificateTrust else { return record("asks: the page has a profile", false) }
        let hosts = ["first.certs.example", "second.certs.example"]
        func present(_ host: String, renewed: Bool = false) {
            let space = TrustSpace(
                host: host, port: 443, protocol: NSURLProtectionSpaceHTTPS, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodServerTrust)
            space.trust = refusedTrust(for: host, renewed: renewed)
            let challenge = URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                error: nil, sender: SilentChallengeSender())
            tab.webView(tab.webView, didReceive: challenge) { _, _ in }
        }
        func fail(_ host: String) {
            let error = NSError(
                domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(host)/")!])
            tab.webView(tab.webView, didFailProvisionalNavigation: nil, withError: error)
        }
        func applies(_ host: String, renewed: Bool = false) -> Bool {
            refusedTrust(for: host, renewed: renewed).map { trusts.applyException(to: $0, host: host, ephemeral: false) } == true
        }
        func drawn() async -> [NSObject] {
            // a tooltip's words are its button's accessible name
            let name = "Trust this certificate for this site"
            await settle(.seconds(5)) { !controls(name, in: window).isEmpty }
            await redraw()
            return controls(name, in: window)
        }
        func start() async -> [NSObject] {
            hosts.forEach { trusts.forget($0) }
            present(hosts[0])
            fail(hosts[0])
            return await drawn()
        }
        defer { hosts.forEach { trusts.forget($0) } }

        var button = await start()
        present(hosts[1])
        fail(hosts[1])
        await redraw()
        press(button)
        await redraw()
        tab.webView.stopLoading()
        record(
            "asks: a late Continue Anyway trusts neither its own site nor the one whose error replaced it",
            button.count == 1 && !hosts.contains { trusts.hasException(for: $0) },
            "\(button.count) buttons, trusted \(hosts.filter { trusts.hasException(for: $0) })")

        button = await start()
        present(hosts[0], renewed: true)
        press(button)
        await redraw()
        tab.webView.stopLoading()
        record(
            "asks: Continue Anyway trusts nothing once the site presents another certificate",
            button.count == 1 && !trusts.hasException(for: hosts[0]), "\(button.count) buttons")

        button = await start()
        press(button)
        await redraw()
        tab.webView.stopLoading()
        record(
            "asks: Continue Anyway trusts the site and certificate it was drawn for, and no other",
            button.count == 1 && applies(hosts[0]) && !applies(hosts[0], renewed: true) && !trusts.hasException(for: hosts[1]))
    }

    /// a locked space's page asks nothing on screen, and names no site, until the space opens
    private static func testLockedAsks(_ manager: TabManager, _ window: NSWindow) async {
        let home = manager.currentSpace, site = "vault.asks.example", origin = "https://vault.asks.example"
        let vault = Space(name: "SelfTest Locked Asks", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        let camera = manager.newTab(url: nil, select: false, in: vault), dialog = manager.newTab(url: nil, select: false, in: vault)
        await load(camera, html: "<html><body>Vault</body></html>", at: origin)
        await load(dialog, html: "<html><body>Vault</body></html>", at: origin)
        defer {
            manager.selectSpace(home)
            for tab in [camera, dialog] { manager.close(tab, files: false) }
            manager.spaces.removeAll { $0 === vault }
        }
        manager.selectSpace(vault)
        manager.selectedTabID = camera.id
        camera.sitePermissions?.forget(origin)
        var heard: PermissionDecision?
        manager.requestPermission([.camera], origin: origin, tab: camera) { heard = $0 }
        await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
        await arm()
        let allow = controls("Allow", in: window)
        vault.requiresUnlock = true
        await settle(.seconds(5)) { !controls("Click to unlock", in: window).isEmpty }
        await arm()
        let shown = !controls("Allow", in: window).isEmpty || says(site, in: window)
        press(allow)
        await redraw()
        record(
            "asks: a space that locks hides its page's question and the site's name, and a late Allow does nothing",
            allow.count == 1 && !shown && heard == nil, "\(allow.count) buttons, shown \(shown), heard \(String(describing: heard))")

        SpaceLock.shared.requireUnlock(for: vault)
        await settle(.seconds(5)) { !controls("Allow", in: window).isEmpty }
        let back = says(site, in: window)
        await arm()
        press(controls("Allow", in: window))
        await redraw()
        record(
            "asks: once the space opens the question is back, and its Allow works", back && heard == .allow,
            "\(back) \(String(describing: heard))")

        manager.selectedTabID = dialog.id
        dialog.webView.evaluateJavaScript("setTimeout(() => confirm('\(site) asks'), 0); 0") { _, _ in }
        await settle(.seconds(5)) { !controls("OK", in: window).isEmpty }
        let ok = controls("OK", in: window)
        vault.requiresUnlock = true
        SpaceLock.shared.relock()
        await settle(.seconds(5)) { controls("OK", in: window).isEmpty }
        await arm()
        let leaks = !controls("OK", in: window).isEmpty || says(site, in: window)
        record(
            "asks: a locked space's page dialog is out of sight too, and still waits",
            ok.count == 1 && !leaks && dialog.pendingDialog != nil, "\(ok.count) buttons, shown \(leaks)")
        SpaceLock.shared.requireUnlock(for: vault)
        dialog.answerDialog(false)
    }

    /// puts up `host`'s "sign-in" or "app link" panel over `tab`; `heard` gets what the sign-in answers
    private static func raise(
        _ panel: String, on tab: BrowserTab, host: String, heard: @escaping (URLSession.AuthChallengeDisposition) -> Void
    ) async {
        if panel == "sign-in" {
            let space = URLProtectionSpace(
                host: host, port: 443, protocol: "https", realm: "Admin", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            let challenge = URLAuthenticationChallenge(
                protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                error: nil, sender: SilentChallengeSender())
            tab.webView(tab.webView, didReceive: challenge) { disposition, _ in heard(disposition) }
        } else {
            await pressNatively(on: tab.webView)
            tab.webView.evaluateJavaScript("location.href = 'mailto:someone@example.com'; 0") { _, _ in }
        }
        await settle(.seconds(5)) { tab.pendingDialog != nil }
    }

    /// a sign-in or app-link panel leaves the screen with its space, and is the same question when it opens
    private static func testLockedPanels(_ manager: TabManager, _ window: NSWindow) async {
        let home = manager.currentSpace, site = "panel.asks.example"
        let vault = Space(name: "SelfTest Locked Panels", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        let handOver = ExternalSchemes.open
        var opened = 0
        ExternalSchemes.open = { _ in opened += 1 }
        defer {
            ExternalSchemes.open = handOver
            manager.selectSpace(home)
            manager.spaces.removeAll { $0 === vault }
        }
        for (panel, button) in [("sign-in", "Sign In"), ("app link", "Open")] {
            vault.requiresUnlock = false
            manager.selectSpace(vault)
            let tab = manager.newTab(url: nil, select: true, in: vault)
            await load(tab, html: "<html><body>Vault</body></html>", at: "https://\(site)/")
            var answers: [URLSession.AuthChallengeDisposition] = []
            await raise(panel, on: tab, host: site) { answers.append($0) }
            let request = tab.pendingDialog
            await settle(.seconds(5)) { !controls(button, in: window).isEmpty }
            await arm()
            let up = controls(button, in: window), named = says(site, in: window)
            vault.requiresUnlock = true
            SpaceLock.shared.relock()
            await settle(.seconds(5)) { controls(button, in: window).isEmpty }
            await arm()
            let leaks = !controls(button, in: window).isEmpty || says(site, in: window) || manager.unlockedContentTab != nil
            record(
                "asks: a \(panel) panel leaves the screen with its space, site and all", up.count == 1 && named && !leaks,
                "\(up.count) buttons, named \(named), shown \(leaks)")
            press(up)
            await redraw()
            let waits = request != nil && tab.pendingDialog === request && answers.isEmpty && opened == 0
            record(
                "asks: a late press on the locked space's \(panel) panel does nothing", waits,
                "\(answers.map(\.rawValue)), \(opened) opened")
            SpaceLock.shared.requireUnlock(for: vault)
            await settle(.seconds(5)) { !controls(button, in: window).isEmpty }
            await arm()
            let back = controls(button, in: window), again = says(site, in: window)
            press(back)
            await redraw()
            // Sign In with no name typed is a cancel
            let answered = panel == "sign-in" ? answers == [.cancelAuthenticationChallenge] : opened == 1
            record(
                "asks: the \(panel) panel is back once the space opens, and answers once",
                back.count == 1 && again && answered && tab.pendingDialog == nil,
                "\(back.count) buttons, named \(again), \(answers.map(\.rawValue)), \(opened) opened")
            manager.close(tab, files: false)
        }
    }

    /// a page with unsaved work asks before it closes, whatever panel is already up
    private static func testLeavePrompt(_ manager: TabManager) async {
        let previous = manager.selectedTabID
        defer { manager.selectedTabID = previous }
        let handOver = ExternalSchemes.open
        var opened = 0
        ExternalSchemes.open = { _ in opened += 1 }
        defer { ExternalSchemes.open = handOver }
        let guarded = "addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = '' })"
        for panel in ["sign-in", "app link"] {
            let tab = manager.newTab(url: nil, select: true)
            await load(tab, html: "<html><body>draft<script>\(guarded)</script></body></html>", at: "https://draft.asks.example/")
            var answers: [URLSession.AuthChallengeDisposition] = []
            await raise(panel, on: tab, host: "draft.asks.example") { answers.append($0) }
            let up = tab.pendingDialog?.kind.stallsPage == false
            manager.requestClose(tab)
            func isOpen() -> Bool { manager.allTabs.contains { $0 === tab } }
            await settle(.seconds(5)) { tab.pendingDialog?.kind == .leaveConfirm || !isOpen() }
            let asks = tab.pendingDialog?.kind == .leaveConfirm
            if asks { tab.answerDialog(false) }
            await redraw()
            record(
                "asks: closing a page with unsaved work asks first while its \(panel) panel is up",
                up && asks && isOpen(), "panel \(up), asked \(asks), open \(isOpen())")
            record(
                "asks: the \(panel) panel dropped for it is answered once, as cancelled",
                panel == "sign-in" ? answers == [.cancelAuthenticationChallenge] : tab.pendingDialog == nil && opened == 0,
                "\(answers.map(\.rawValue)), \(opened) opened")
            if isOpen() { manager.close(tab, files: false) }
        }
    }
}
#endif
