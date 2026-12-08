// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// file pickers, `alert`, `confirm` and `prompt`: WebKit refuses each on the page's
    /// behalf when the delegate is silent, and the page fails silently
    static func testWebPlatformPanels(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }

        // WebKit dispatches by selector; a renamed or mistyped one is not a
        // compile error, it is a silently dead delegate
        record(
            "panels: the file-picker delegate is reachable",
            tab.responds(
                to: Selector(("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:"))
            ))
        record(
            "panels: the beforeunload delegate is reachable",
            tab.responds(
                to: Selector((
                    "_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:"
                ))))
        // the `accept` attribute reaches the picker only through these two —
        // public WKOpenPanelParameters carries the multiple/directories flags only
        record(
            "panels: the picker can read the input's accept list",
            WKOpenPanelParameters.instancesRespond(to: Selector(("_acceptedMIMETypes")))
                && WKOpenPanelParameters.instancesRespond(to: Selector(("_acceptedFileExtensions"))))

        let base = URL(string: "https://dialogs.selftest.example/")
        func load(_ script: String) async {
            tab.webView.loadHTMLString(
                "<html><body><script>\(script)</script></body></html>", baseURL: base)
            // a dialog raised during parse holds the load open until it is
            // answered, so a page that asks is "loaded" the moment it asks
            await settle(.seconds(6)) { tab.pendingDialog != nil || !tab.webView.isLoading }
        }
        func waitForDialog() async -> PageDialogRequest? {
            for _ in 0..<60 {
                if let dialog = tab.pendingDialog { return dialog }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }
        func read(_ expression: String) async -> String {
            ((try? await tab.webView.evaluateJavaScript(expression)) as? String) ?? "?"
        }

        // confirm() — the one whose silent default is destructive
        await load("window.__answer = String(confirm('delete everything?'));")
        let confirmDialog = await waitForDialog()
        record(
            "panels: a live confirm() reaches the app",
            confirmDialog?.kind == .confirm, confirmDialog.map { "\($0.kind)" } ?? "nothing asked")
        record("panels: the dialog names the calling site", confirmDialog?.host == "dialogs.selftest.example")
        record("panels: the first dialog offers no suppression", confirmDialog?.checkbox == nil)
        tab.answerDialog(true)
        var answer = "?"
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            answer = await read("window.__answer")
            if answer != "?" { break }
        }
        record("panels: OK reaches the page as true", answer == "true", answer)
        record("panels: answering clears the panel", tab.pendingDialog == nil)

        // prompt() — carries a default in and text back
        await load("window.__answer = String(prompt('your name?', 'Fin'));")
        let promptDialog = await waitForDialog()
        record(
            "panels: prompt() carries its default text",
            promptDialog?.kind == .prompt(defaultText: "Fin"),
            promptDialog.map { "\($0.kind)" } ?? "nothing asked")
        tab.answerDialog(true, text: "Artemis")
        answer = "?"
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            answer = await read("window.__answer")
            if answer != "?" { break }
        }
        record("panels: the typed text reaches the page", answer == "Artemis", answer)

        // cancelling a prompt is null, not empty string — sites branch on it
        await load("window.__answer = String(prompt('again?', 'x'));")
        _ = await waitForDialog()
        tab.answerDialog(false)
        answer = "?"
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            answer = await read("window.__answer")
            if answer != "?" { break }
        }
        record("panels: cancelling a prompt is null", answer == "null", answer)

        // a page that keeps asking earns a way to be silenced, and silencing it
        // must not hang the page — every refused call still gets its answer
        await load(
            """
            window.__count = 0;
            window.__done = "no";
            setTimeout(() => {
              for (let i = 0; i < 3; i++) { alert('spam ' + i); window.__count++; }
              window.__done = "yes";
            }, 0);
            """)
        let first = await waitForDialog()
        record("panels: an alert() reaches the app", first?.kind == .alert)
        tab.answerDialog(true)
        let second = await waitForDialog()
        record(
            "panels: the second dialog offers suppression", second?.checkbox == .silencePage,
            second == nil
                ? "no second dialog arrived"
                : "checkbox=\(String(describing: second?.checkbox)), "
                    + "dialogs this page=\(tab.dialogsRaisedThisPage)")
        tab.answerDialog(true, checked: true)
        // drain the page's queue before reading: a page blocked in `alert()` has its JS
        // suspended and `evaluateJavaScript` queues behind it, so a missed dialog hangs the run
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(200))
            guard tab.pendingDialog != nil else { break }
            tab.answerDialog(true, checked: true)
        }
        record("panels: nothing is left on screen", tab.pendingDialog == nil)
        var done = "no"
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            done = await read("window.__done")
            if done == "yes" { break }
        }
        record("panels: a silenced page runs on instead of hanging", done == "yes", done)

        // a fresh document gets a fresh budget — silencing is per page, not per tab
        await load("window.__answer = String(confirm('after navigation?'));")
        let afterNavigation = await waitForDialog()
        record("panels: navigating clears the silence", afterNavigation?.kind == .confirm)
        tab.answerDialog(false)

        // a tab closing with a question up must still answer WebKit's handler
        await load("window.__answer = String(confirm('abandoned?'));")
        _ = await waitForDialog()
        tab.abandonDialog()
        record("panels: abandoning clears the panel", tab.pendingDialog == nil)
        answer = "?"
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            answer = await read("window.__answer")
            if answer != "?" { break }
        }
        record("panels: an abandoned confirm answers false", answer == "false", answer)

        // a Peek closed mid-question answers both what its page and what its site asked
        if let base { manager.peek(base) }
        if let peek = manager.peekTab {
            peek.webView.loadHTMLString("<html><body><script>confirm('peek?')</script></body></html>", baseURL: base)
            await settle(.seconds(6)) { peek.pendingDialog != nil }
            var decided: PermissionDecision?
            manager.requestPermission([.camera], origin: "https://peek.dialogs.selftest.example", tab: peek) {
                decided = $0
            }
            let asked = peek.pendingDialog != nil && manager.permissionQueue.contains { $0.tabID == peek.id }
            manager.closePeek()
            record(
                "panels: closing a Peek answers its dialog and its permission prompt",
                asked && peek.pendingDialog == nil && decided == .deny
                    && !manager.permissionQueue.contains { $0.tabID == peek.id },
                "asked=\(asked) decided=\(decided.map { "\($0)" } ?? "nil")")
        } else {
            record("panels: closing a Peek answers its dialog and its permission prompt", false, "no Peek")
        }
        // a popup needs the user's press; script the app runs counts as one
        record(
            "popups: pages can't open windows on their own",
            !BrowserTab.defaultConfiguration().preferences.javaScriptCanOpenWindowsAutomatically)
        let tabsBefore = manager.currentSpace.tabs.count
        await load("window.__opened = String(window.open('about:blank') === null);")
        let blocked = await read("window.__opened")
        record(
            "popups: window.open on load opens nothing",
            blocked == "true" && manager.currentSpace.tabs.count == tabsBefore, blocked)

        // an app link from a popup names its opener, and an empty site is never remembered
        let existing = Set(manager.currentSpace.tabs.map(\.id))
        await settle { tab.webView.window != nil }
        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.callAsyncJavaScript("window.open('mailto:someone@example.com')", contentWorld: .page)
        var popup: BrowserTab?
        await settle(.seconds(5)) {
            popup = manager.currentSpace.tabs.first { !existing.contains($0.id) && $0.pendingDialog != nil }
            return popup != nil
        }
        record(
            "schemes: a popup's app link names the site that opened it",
            popup?.pendingDialog?.host == "dialogs.selftest.example", popup?.pendingDialog?.host ?? "nothing was offered")
        popup?.answerDialog(false)
        for opened in manager.currentSpace.tabs where !existing.contains(opened.id) { manager.close(opened) }

        // a blank popup its opener writes into names the opener
        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.callAsyncJavaScript(
            "const w = window.open(''); w.document.write('<p>written</p>'); w.document.close()", contentWorld: .page)
        var written: BrowserTab?
        await settle(.seconds(5)) {
            written = manager.currentSpace.tabs.first { !existing.contains($0.id) }
            return written != nil
        }
        record(
            "popups: a blank popup names the site that opened it",
            written.map { UrlField.displayText(for: $0) } == "dialogs.selftest.example",
            written.map { "\($0.url?.absoluteString ?? "no url") shows \(UrlField.displayText(for: $0))" } ?? "no popup")
        for opened in manager.currentSpace.tabs where !existing.contains(opened.id) { manager.close(opened) }
        ExternalSchemes.allow(site: "", scheme: "zoommtg", in: Profile.defaultID)
        record("schemes: no site is never remembered", !ExternalSchemes.isAllowed(site: "", scheme: "zoommtg", in: Profile.defaultID))

        // the pill reads the committed page while a page's own load is still out; 192.0.2.1 is TEST-NET
        tab.webView.loadHTMLString(
            "<html><body><script>location = 'https://192.0.2.1:81/';</script></body></html>", baseURL: base)
        await settle { tab.webView.url?.host() == "192.0.2.1" }
        if tab.webView.url?.host() == "192.0.2.1" {
            record(
                "address: a page's uncommitted load leaves the pill on the page shown",
                tab.url?.host() == "dialogs.selftest.example"
                    && UrlField.displayText(for: tab) == "dialogs.selftest.example",
                UrlField.displayText(for: tab))
        } else {
            note("address: skipped the uncommitted-load check; the load ended at once")
        }
        tab.stopLoading()
        if let unreachable = URL(string: "https://192.0.2.1:81/") { tab.load(unreachable) }
        record(
            "address: a load the user asked for shows at once, port and all",
            UrlField.displayText(for: tab) == "192.0.2.1:81", UrlField.displayText(for: tab))
        tab.stopLoading()
        record(
            "address: stopping it puts the pill back",
            tab.requestedURL == nil && UrlField.displayText(for: tab) == "dialogs.selftest.example",
            UrlField.displayText(for: tab))
        // a scheme no app claims: the policy cancels it with no failure callback
        if let elsewhere = URL(string: "artemis-selftest-nowhere:join") { tab.load(elsewhere) }
        await settle { tab.requestedURL == nil }
        record(
            "address: a load the policy turns away puts the pill back",
            tab.requestedURL == nil, UrlField.displayText(for: tab))
        if tab.pendingDialog != nil { tab.answerDialog(false) }
        if let jump = URL(string: "https://dialogs.selftest.example/#selftest") { tab.load(jump) }
        await settle { tab.requestedURL == nil }
        record("address: a jump within the page leaves nothing requested", tab.requestedURL == nil)

        // a sign-in popup opened by a click still opens
        await load(
            """
            document.body.innerHTML = '<button id=b style="position:fixed;inset:0">sign in</button>';
            document.getElementById('b').onclick = () => {
              window.__clicked = true;
              window.__popup = window.open('about:blank', 'signin', 'width=480,height=600');
            };
            """)
        await settle { tab.webView.window != nil }
        if let window = tab.webView.window { becomeKey(window) }
        // a click on a window that isn't key only activates it; the page never sees it
        if tab.webView.window?.isKeyWindow == true {
            await pressNatively(on: tab.webView)
            await settle { await read("String(!!window.__popup)") == "true" }
            record(
                "popups: a sign-in popup opened by a click opens", await read("String(!!window.__popup)") == "true",
                "the page saw the click: \(await read("String(!!window.__clicked)"))")
        } else {
            note("popups: skipped the click-opened popup (the window isn't key, so a click only activates it)")
        }
        _ = try? await tab.webView.evaluateJavaScript("window.__popup && window.__popup.close(); 'closed'")

        // links belonging to another app: mailto:, zoommtg:, slack:
        record(
            "schemes: the web's own schemes stay in the browser",
            ExternalSchemes.isInternal("https") && ExternalSchemes.isInternal("about")
                && ExternalSchemes.isInternal("blob") && ExternalSchemes.isInternal("file"))
        record("schemes: an app scheme is not internal", !ExternalSchemes.isInternal("mailto"))
        record(
            "schemes: a mailto link can be offered",
            ExternalSchemes.canOffer(URL(string: "mailto:someone@example.com")!))
        record(
            "schemes: shell-reaching schemes are never offered",
            !ExternalSchemes.canOffer(URL(string: "ssh://box.example")!)
                && !ExternalSchemes.canOffer(URL(string: "shortcuts://run-shortcut?name=x")!))
        record(
            "schemes: System Settings and Terminal's man pages are never offered",
            ["x-apple.systempreferences:com.apple.preference.security", "settings-navigation://privacy",
             "x-man-page://ls"].allSatisfy { !ExternalSchemes.canOffer(URL(string: $0)!) })
        record(
            "schemes: no spelling of a network share is offered",
            ["smb://share.example/a", "cifs://share.example/a", "nfs://share.example/a", "afp://share.example/a"]
                .allSatisfy { !ExternalSchemes.canOffer(URL(string: $0)!) })
        record(
            "schemes: a web link is never offered out",
            !ExternalSchemes.canOffer(URL(string: "https://example.com")!))
        // an extension's own pages look alien but are ours: cancelling them as
        // "someone else's scheme" would break every options page and popup
        record(
            "schemes: extension pages stay in the browser",
            ExternalSchemes.isInternal("webkit-extension")
                && ExternalSchemes.isInternal("chrome-extension")
                && ExternalSchemes.isInternal("moz-extension")
                && !ExternalSchemes.canOffer(
                    URL(string: "webkit-extension://abc/options.html")!))
        // whatever is set as the default browser claims https, so this resolving
        // proves the lookup itself works on this machine
        record(
            "schemes: macOS is asked which app would open it",
            ExternalSchemes.handlerName(for: URL(string: "https://example.com")!) != nil)

        ExternalSchemes.forgetAll(in: Profile.defaultID)
        record(
            "schemes: nothing is allowed to start with",
            !ExternalSchemes.isAllowed(site: "schemes.selftest.example", scheme: "mailto", in: Profile.defaultID))
        ExternalSchemes.allow(site: "schemes.selftest.example", scheme: "mailto", in: Profile.defaultID)
        record(
            "schemes: an allowance is remembered per site and scheme",
            ExternalSchemes.isAllowed(site: "schemes.selftest.example", scheme: "mailto", in: Profile.defaultID)
                && !ExternalSchemes.isAllowed(site: "schemes.selftest.example", scheme: "zoommtg", in: Profile.defaultID)
                && !ExternalSchemes.isAllowed(site: "elsewhere.example", scheme: "mailto", in: Profile.defaultID))
        ExternalSchemes.forgetAll(in: Profile.defaultID)
        record(
            "schemes: clearing site permissions forgets them",
            !ExternalSchemes.isAllowed(site: "schemes.selftest.example", scheme: "mailto", in: Profile.defaultID))

        // and the live path: a page navigating to one on a press is offered, not swallowed
        await pressNatively(on: tab.webView)
        await load("location.href = 'mailto:someone@example.com';")
        let external = await waitForDialog()
        if case .openExternal(let scheme, _) = external?.kind {
            record("schemes: a live mailto: link raises the offer", scheme == "mailto", scheme)
        } else {
            record("schemes: a live mailto: link raises the offer", false, "nothing was offered")
        }
        record(
            "schemes: the offer says which site asked",
            external?.host == "dialogs.selftest.example", external?.host ?? "?")
        record("schemes: the offer can be trusted", external?.checkbox == .rememberChoice)
        // always no: a yes would launch Mail
        tab.answerDialog(false)
        record("schemes: declining clears the panel", tab.pendingDialog == nil)
        record(
            "schemes: declining remembers nothing",
            !ExternalSchemes.isAllowed(site: "dialogs.selftest.example", scheme: "mailto", in: Profile.defaultID))
        // one launch for each press: with the last one spent, the page gets no offer and no app
        let handOver = ExternalSchemes.open
        var opened: [String] = []
        ExternalSchemes.open = { opened.append($0.absoluteString) }
        defer { ExternalSchemes.open = handOver }
        func unpressed() async -> Bool {
            await load("location.href = 'mailto:someone@example.com';")
            try? await Task.sleep(for: .seconds(1))
            return tab.pendingDialog == nil && opened.isEmpty
        }
        let quiet = await unpressed()
        record("schemes: a page nobody pressed is offered no app", quiet, "offered \(tab.pendingDialog != nil), opened \(opened)")
        tab.answerDialog(false)
        ExternalSchemes.allow(site: "dialogs.selftest.example", scheme: "mailto", in: Profile.defaultID)
        let held = await unpressed()
        await pressNatively(on: tab.webView)
        await load("location.href = 'mailto:someone@example.com';")
        await settle { !opened.isEmpty }
        record(
            "schemes: a site set to always open its app does so on a press, and not without one",
            held && opened == ["mailto:someone@example.com"], "unpressed held \(held), opened \(opened)")
        ExternalSchemes.forgetAll(in: Profile.defaultID)

        let asker = "dialogs.selftest.example", mail = "mailto:someone@example.com"
        /// a pressed link to `link` on the page: the question it raised, if any
        func pressed(_ link: String) async -> PageDialogRequest? {
            // the last question's panel fades off the page before a press can land
            try? await Task.sleep(for: .milliseconds(500))
            await pressNatively(on: tab.webView)
            await load("location.href = '\(link)';")
            try? await Task.sleep(for: .seconds(1))
            return tab.pendingDialog
        }
        let allowed = { (site: String, scheme: String) in
            ExternalSchemes.isAllowed(site: site, scheme: scheme, in: Profile.defaultID)
        }
        opened = []
        let asked = await pressed(mail)
        let waited = opened.isEmpty
        tab.answerDialog(true)
        record(
            "schemes: Open launches the app once and trusts nothing",
            asked != nil && waited && opened == [mail] && ExternalSchemes.grants(site: asker, in: Profile.defaultID).isEmpty,
            "asked \(asked != nil), before \(waited), opened \(opened)")
        opened = []
        _ = await pressed(mail)
        tab.answerDialog(false)
        record("schemes: Cancel launches nothing", opened.isEmpty, "opened \(opened)")
        try? await Task.sleep(for: .milliseconds(500))
        await pressNatively(on: tab.webView)
        await load("location.href = '\(mail)';")
        _ = await waitForDialog()
        tab.answerDialog(true)
        record("schemes: an app offer can't be opened the instant it appears",
            tab.pendingDialog != nil && opened.isEmpty, "opened \(opened)")
        try? await Task.sleep(for: .milliseconds(700))
        tab.answerDialog(false)

        // a second app this Mac has, for what one app's trust must not cover
        let other = ["tel:5550100", "facetime:5550100", "sms:5550100", "maps:?q=x"].first {
            ExternalSchemes.handlerName(for: URL(string: $0)!) != nil
        }
        _ = await pressed(mail)
        tab.answerDialog(true, trustEveryApp: false)
        opened = []
        let skipped = await pressed(mail) == nil && opened == [mail]
        var secondAsk: PageDialogRequest?
        if let other { secondAsk = await pressed(other) }
        let secondAsks = secondAsk != nil && opened == [mail]
        record(
            "schemes: trust in one app skips the question for that site and app only, in that profile only",
            skipped && secondAsks && !allowed("elsewhere.example", "mailto")
                && !ExternalSchemes.isAllowed(site: asker, scheme: "mailto", in: UUID()),
            "skipped \(skipped), second app \(other ?? "none on this Mac") asks \(secondAsks), opened \(opened)")
        // asked about the second app, another request for it is dropped
        if let other { tab.load(URL(string: other + "1")!) }
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "schemes: a request while one is being asked is dropped",
            tab.pendingDialog != nil && tab.pendingDialog?.id == secondAsk?.id && opened == [mail], "opened \(opened)")
        tab.answerDialog(true, trustEveryApp: true)
        opened = []
        var everySkipped = false
        if let other { everySkipped = await pressed(other) == nil }
        record(
            "schemes: trust in all apps covers every app from that site and no other site",
            everySkipped && opened == [other ?? ""] && allowed(asker, "zoommtg") && !allowed("elsewhere.example", "mailto"),
            "skipped \(everySkipped), opened \(opened)")
        opened = []
        let unclaimed = await pressed("artemis-selftest-unclaimed:x") == nil && opened.isEmpty
        record("schemes: a link no app claims is dropped unasked, even under trust in all apps", unclaimed, "opened \(opened)")
        let stillHeld = await unpressed()
        record("schemes: neither trust opens an app nobody pressed for", stillHeld, "opened \(opened)")
        ExternalSchemes.forget(site: asker, scheme: "mailto", in: Profile.defaultID)
        let oneLeft = ExternalSchemes.grants(site: asker, in: Profile.defaultID)
        ExternalSchemes.forget(site: asker, in: Profile.defaultID)
        record(
            "schemes: a site's trusts are listed and removed one at a time or together",
            oneLeft == [ExternalSchemes.everyApp] && ExternalSchemes.grants(site: asker, in: Profile.defaultID).isEmpty,
            "\(oneLeft)")

        opened = []
        let bar = CommandBarEngine(manager: manager)
        // the bar reads only `scheme://` as an address
        let entered = "mailto://typed@example.com"
        if let item = bar.items(input: entered, scope: nil, textHits: [], suggestions: []).first {
            bar.run(item, input: entered, launch: bar.launch(for: [], address: false))
        }
        record(
            "schemes: an app link entered in the command bar opens unasked",
            opened == [entered] && tab.pendingDialog == nil, "opened \(opened)")
        opened = []
        tab.load(URL(string: "mailto:typed@example.com")!)
        let typed = await waitForDialog()
        record("schemes: a load the app started is offered with no press", typed != nil && opened.isEmpty, "opened \(opened)")
        tab.answerDialog(false)
        ExternalSchemes.allow(site: asker, scheme: "mailto", in: Profile.defaultID)
        if let blank = URL(string: "about:blank") { tab.load(blank) }
        try? await Task.sleep(for: .seconds(11))
        await load("location.href = '\(mail)';")
        let late = await waitForDialog()
        record("schemes: a load the app started asks, and opens nothing unasked, once its moment has passed",
            late != nil && opened.isEmpty, "offered \(late != nil), opened \(opened)")
        ExternalSchemes.forget(site: asker, in: Profile.defaultID)
        if tab.pendingDialog != nil { tab.answerDialog(false) }
        let once = await unpressed()
        record("schemes: and asks only once", once, "offered \(tab.pendingDialog != nil), opened \(opened)")
        if tab.pendingDialog != nil { tab.answerDialog(false) }
        // an incognito page may open the app but never write its site down
        let ghost = BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()))
        // in no window it can't be pressed: a load the app started is the act its launch goes on
        ghost.load(URL(string: "about:blank")!)
        ghost.webView.loadHTMLString(
            "<html><body><script>location.href = 'mailto:someone@example.com';</script></body></html>",
            baseURL: base)
        await settle(.seconds(6)) { ghost.pendingDialog != nil }
        record(
            "schemes: an incognito page's offer can't be remembered",
            ghost.pendingDialog != nil && ghost.pendingDialog?.checkbox == nil,
            ghost.pendingDialog.map { "\($0.checkbox.map { "\($0)" } ?? "no checkbox")" } ?? "nothing was offered")
        opened = []
        try? await Task.sleep(for: .milliseconds(700))
        ghost.answerDialog(true, trustEveryApp: true)
        record(
            "schemes: an incognito page's app opens this once and no trust is stored",
            opened == [mail] && ExternalSchemes.grants(site: asker, in: Profile.defaultID).isEmpty, "opened \(opened)")
        // local files. `file:` is the fourth silently-dead scheme: it has to be
        // recognised as a path, loaded through loadFileURL (a plain URLRequest is
        // refused), and reachable from Finder
        record(
            "files: a typed absolute path resolves to a file url",
            URLInput.directURL("/System/Library/CoreServices/SystemVersion.plist")?.isFileURL == true)
        record(
            "files: a path that doesn't exist is still a search",
            URLInput.directURL("/definitely/not/here/\(UUID().uuidString)") == nil)
        record(
            "files: an explicit file: url is used as-is",
            URLInput.directURL("file:///tmp/x.html")?.isFileURL == true)

        let localPage = AppStorageLocation.file("selftest-local.html")
        try? "<html><head><title>local</title></head><body>hi</body></html>"
            .write(to: localPage, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: localPage) }
        tab.load(localPage)
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading { break }
        }
        let localTitle =
            ((try? await tab.webView.evaluateJavaScript("document.title")) as? String) ?? ""
        record("files: a local page renders", localTitle == "local", localTitle)
        record("files: the tab reports the file url", tab.webView.url?.isFileURL == true)

        // a folder of pages: the stylesheet beside a page applies, and a link up and out of its folder opens
        let site = AppStorageLocation.file("selftest-site-\(UUID().uuidString)")
        let docs = site.appending(path: "docs")
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try? "body { color: rgb(1, 2, 3) }".write(to: docs.appending(path: "style.css"), atomically: true, encoding: .utf8)
        try? """
            <html><head><link rel="stylesheet" href="style.css"></head>
            <body><a id="up" href="../home.html">home</a></body></html>
            """.write(to: docs.appending(path: "page.html"), atomically: true, encoding: .utf8)
        try? "<html><head><title>home</title></head></html>"
            .write(to: site.appending(path: "home.html"), atomically: true, encoding: .utf8)
        func idle() async {
            for _ in 0..<80 {
                try? await Task.sleep(for: .milliseconds(100))
                if !tab.webView.isLoading { break }
            }
        }
        tab.load(docs.appending(path: "page.html"))
        await idle()
        let colour =
            ((try? await tab.webView.evaluateJavaScript("getComputedStyle(document.body).color")) as? String) ?? ""
        record("files: a page's own stylesheet loads", colour == "rgb(1, 2, 3)", colour)
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('up').click()")
        try? await Task.sleep(for: .milliseconds(300))
        await idle()
        let landed = ((try? await tab.webView.evaluateJavaScript("document.title")) as? String) ?? ""
        record("files: a link out of the page's folder opens", landed == "home", "\(landed) at \(tab.webView.url?.path ?? "?")")

        // an archive naming a site: its page would say where it ran, reach the network many ways, and post a form
        var hits: [String] = []
        guard let remote = serveLoopback("", seen: { line in Task { @MainActor in hits.append(line) } }) else {
            return record("files: a loopback server starts", false)
        }
        defer { close(remote.socket) }
        let net = "http://127.0.0.1:\(remote.port)"
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR4nGP4z8DwH4QZYAwAR8oH+Rq28akAAAAASUVORK5CYII=")!
        let archived = """
            <html><head><title>saved</title><link rel=stylesheet href="https://cdn.selftest.example/s.css">
            <link rel=stylesheet href="\(net)/sheet"><link rel=preload as=image href="\(net)/preload">
            <style>body { background: url(\(net)/background) }</style>
            <script>document.title = "ran as " + location.host; fetch("\(net)/fetch"); parent.postMessage("framed", "*")</script></head>
            <body><p id=t>saved text</p><img id=i src="https://archive.selftest.example/img.png"><img id=r src="pic.png">
            <img src="\(net)/img"><iframe src="\(net)/frame"></iframe><a id=l href="/next">next</a>
            <form id=f action="\(net)/form" method=post><input name=q value=1></form></body></html>
            """
        func resource(_ url: String, _ type: String, _ data: Data) -> [String: Any] {
            ["WebResourceData": data, "WebResourceMIMEType": type, "WebResourceURL": url]
        }
        let plist: [String: Any] = [
            "WebMainResource": resource("https://archive.selftest.example/", "text/html", Data(archived.utf8)),
            "WebSubresources": [
                resource("https://cdn.selftest.example/s.css", "text/css", Data("#t { color: rgb(1, 2, 3) }".utf8)),
                resource("https://archive.selftest.example/img.png", "image/png", png),
                resource("https://archive.selftest.example/pic.png", "image/png", png),
            ],
        ]
        let archive = site.appending(path: "page.webarchive")
        try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: archive)
        let jar = tab.dataStore.httpCookieStore
        let planted = HTTPCookie(properties: [.domain: "archive.selftest.example", .path: "/", .name: "planted", .value: "1"])!
        await jar.setCookie(planted)
        tab.load(archive)
        await settle { tab.reader != nil }
        await idle()
        try? await Task.sleep(for: .milliseconds(500))
        // the page's own world runs nothing in a sandbox; the app reads it from a world of its own
        func inside(_ js: String) async -> String {
            ((try? await tab.webView.evaluateJavaScript(js, in: nil, contentWorld: .defaultClient)) ?? nil).map { "\($0)" } ?? "nil"
        }
        let shown = await inside(
            #"[document.getElementById("t").textContent, getComputedStyle(document.getElementById("t")).color, document.getElementById("i").naturalWidth, document.getElementById("r").naturalWidth].join("|")"#)
        record(
            "files: a local web archive opens as a saved copy of its site, its text, styles and images from the file",
            shown == "saved text|rgb(1, 2, 3)|2|2" && tab.url == archive && tab.loadError == nil
                && tab.reader?.saved?.absoluteString == "https://archive.selftest.example/",
            "\(shown), at \(tab.url?.absoluteString ?? "nil"), error \(tab.loadError ?? "none")")
        record("files: a saved copy's own script does not run", tab.webView.title == "saved", tab.webView.title ?? "nil")
        let origin = await inside("self.origin + '|' + document.cookie")
        record(
            "files: a saved copy is not its site's origin, and reads none of that site's cookies",
            origin == "null|" && tab.webView.url?.host() != "archive.selftest.example"
                && tab.webView.configuration.websiteDataStore !== tab.dataStore,
            "\(origin) at \(tab.webView.url?.absoluteString ?? "nil")")
        await jar.deleteCookie(planted)
        record(
            "files: no extension or autofill script reaches a saved copy",
            tab.webView.configuration.webExtensionController == nil && tab.webView.configuration.userContentController.userScripts.isEmpty)
        let routed = tab.onOpenLink
        var followed: [URL] = []
        tab.onOpenLink = { url, _ in followed.append(url) }
        _ = await inside("document.getElementById('f').submit(); document.getElementById('l').click(); 1")
        try? await Task.sleep(for: .seconds(1))
        tab.onOpenLink = routed
        record(
            "files: a link in a saved copy opens its live page elsewhere, and its form does not submit",
            followed == [URL(string: "https://archive.selftest.example/next")!] && tab.url == archive, "\(followed)")
        record("files: nothing in a saved copy reaches the network", hits.isEmpty, "\(hits)")
        record("files: a saved copy keeps no page history to restore", tab.persistableInteractionState == nil)

        try? Data("not a plist".utf8).write(to: site.appending(path: "broken.webarchive"))
        tab.load(site.appending(path: "broken.webarchive"))
        await settle { tab.loadError != nil }
        record(
            "files: a file that isn't a web archive is refused with a reason",
            tab.loadError == WebArchiveReader.Failure.unreadable.message && tab.reader == nil, tab.loadError ?? "none")
        if let served = serveLoopback(
            String(decoding: (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data(), as: UTF8.self),
            type: "application/x-webarchive")
        {
            defer { close(served.socket) }
            tab.load(URL(string: "http://127.0.0.1:\(served.port)/page.webarchive")!)
            await idle()
            try? await Task.sleep(for: .milliseconds(300))
            record(
                "files: an archive served over http is still refused",
                tab.loadError == BrowserTab.webArchiveError && tab.reader == nil && tab.webView.title != "saved",
                "error \(tab.loadError ?? "none"), title \(tab.webView.title ?? "nil")")
        }
        try? """
            <html><head><title>frames</title></head><body><script>onmessage = e => { document.title = e.data }</script>
            <iframe src="page.webarchive"></iframe></body></html>
            """.write(to: site.appending(path: "frames.html"), atomically: true, encoding: .utf8)
        tab.load(site.appending(path: "frames.html"))
        await idle()
        try? await Task.sleep(for: .milliseconds(500))
        let framed = ((try? await tab.webView.evaluateJavaScript("document.title")) as? String) ?? ""
        record("files: nor does one framed by a local page, which itself loads", framed == "frames" && tab.loadError == nil, "\(framed), error \(tab.loadError ?? "none")")
    }
}
#endif
