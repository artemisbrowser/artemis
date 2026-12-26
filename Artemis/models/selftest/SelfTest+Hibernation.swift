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
    static func testHibernation(manager: TabManager) async {
        let tab = manager.newTab(url: URL(string: "https://example.com/"), select: false)
        defer { manager.close(tab) }
        _ = await loadRemote(tab, "https://example.com/")

        let before = tab.url
        let held = "loading=\(tab.isLoading) media=\(tab.isPlayingMediaContent) capturing=\(tab.isCapturing) "
            + "keepsLoaded=\(tab.keepsLoaded) miniPlayer=\(tab.isMiniPlayerActive) agent=\(tab.agentName ?? "nil")"
        tab.hibernate()
        record("hibernation: tab reports hibernated", tab.isHibernated, held)
        record("hibernation: url is remembered", tab.pendingURL != nil || tab.url != nil)
        record(
            "hibernation: web view released",
            tab.webView.url == nil, "\(tab.webView.url?.absoluteString ?? "nil")")
        tab.activateIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "hibernation: wakes back to the same page",
            !tab.isHibernated && (tab.url ?? tab.lastAttemptedURL) != nil,
            "was \(before?.absoluteString ?? "nil")")

        // the last window closing leaves its manager as the seed with its pages asleep; the next window takes it
        let shownBefore = manager.selectedTabID
        let shown = manager.newTab(url: nil, select: true)
        await load(shown, html: "<title>Shown</title>")
        shown.hibernate()
        let slept = shown.isHibernated
        BrowserWindows.shared.seed = manager
        let reopened = BrowserWindows.shared.nextManager(startingOn: nil)
        record(
            "hibernation: a window opened after the last one closed wakes the page it shows",
            slept && reopened === manager && !shown.isHibernated && shown.pendingURL == nil,
            "slept=\(slept) same=\(reopened === manager) asleep=\(shown.isHibernated)")
        manager.close(shown)
        manager.selectedTabID = shownBefore

        // the idle clocks run from when a tab was left, not from when it was chosen
        let previous = manager.selectedTabID
        let read = manager.newTab(url: nil, select: true)
        let next = manager.newTab(url: nil, select: false)
        read.lastAccessed = .distantPast
        manager.selectedTabID = next.id
        record("hibernation: the tab you leave is stamped as just used", read.lastAccessed.timeIntervalSinceNow > -60)
        manager.toggleEssential(read)
        read.lastAccessed = .distantPast
        manager.close(read)
        record("hibernation: leaving a favourite stamps it as just used", read.lastAccessed.timeIntervalSinceNow > -60)
        manager.removeEssential(read)
        manager.close(next)

        await testSleepingSelection(manager: manager)
        await testUnsentText(manager: manager)
        manager.selectedTabID = previous
    }

    /// what counts as unsent text to the automatic sleep, and a page too stuck to say
    private static func testUnsentText(manager: TabManager) async {
        let front = manager.newTab(url: nil, select: true)
        defer { manager.close(front) }
        /// whether a page sleeps once `text` is typed where `focus` puts the cursor, in its frame if it has one
        func sleeps(_ html: String, typing text: String? = nil, focus: String = "", then: String = "''") async -> Bool? {
            let tab = manager.newTab(url: nil, select: true)
            defer { manager.close(tab) }
            tab.activateIfNeeded()
            tab.webView.loadHTMLString(html, baseURL: URL(string: "http://unsent.selftest.example/"))
            await settle(.seconds(5)) { !tab.isLoading && tab.webView.url?.host == "unsent.selftest.example" }
            if let text {
                tab.webView.window?.makeFirstResponder(tab.webView)
                guard let frame = await PageTranslation.allFrames(in: tab.webView)?.last,
                    let field = tab.webView as AnyObject as? NSTextInputClient,
                    (try? await tab.webView.evaluateJavaScript(focus + "; ''", in: frame, contentWorld: .defaultClient)) != nil
                else { return nil }
                field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(300))
            }
            _ = try? await tab.webView.evaluateJavaScript(then)
            manager.selectedTabID = front.id
            guard tab.canHibernate else { return nil }
            await tab.sleepIfIdle { true }
            return tab.isHibernated
        }
        func shown(_ slept: Bool?) -> String { slept.map { $0 ? "asleep" : "awake" } ?? "not tried" }

        if let server = serveLoopback("<textarea id=t></textarea>", type: "text/html") {
            defer {
                shutdown(server.socket, SHUT_RDWR)
                close(server.socket)
            }
            let framed = "<iframe src='http://localhost:\(server.port)/'></iframe>"
            let typed = await sleeps(framed, typing: "a comment", focus: "t.focus()"), empty = await sleeps(framed)
            record("hibernation: text typed in another site's frame keeps its tab awake", typed == false && empty == true,
                "typed \(shown(typed)), empty \(shown(empty))")
        } else {
            record("hibernation: a frame from another site is served", false)
        }

        let rich = "<div id=r contenteditable></div>"
        let left = await sleeps(rich, typing: "a post", focus: "r.focus()", then: "r.blur(); ''")
        let sent = await sleeps(rich, typing: "a post", focus: "r.focus()", then: "r.innerHTML = '<p><br></p>'; ''")
        let filled = await sleeps(rich, then: "r.focus(); document.execCommand('insertText', false, 'a template'); ''")
        record("hibernation: a rich text box counts once typed in, not when the page filled or emptied it",
            left == false && sent == true && filled == true,
            "typed and left \(shown(left)), emptied \(shown(sent)), filled by the page \(shown(filled))")

        let form = "<form><input id=name><input id=pass type=password></form>"
        let name = await sleeps(form, typing: "me", focus: "document.getElementById('name').focus()")
        let password = await sleeps(form, typing: "fixture", focus: "pass.focus()")
        let autofilled = await sleeps(form, then: "document.getElementById('name').value = 'me'; pass.value = 'fixture'; ''")
        record("hibernation: a form with a password box counts what was typed in it, not what was filled in",
            name == false && password == false && autofilled == true,
            "name \(shown(name)), password \(shown(password)), filled in \(shown(autofilled))")

        // React keeps `defaultValue` equal to what is typed
        let react = "<input id=t value='was' oninput='this.defaultValue = this.value'>"
        let reacted = await sleeps(react, typing: "a reply", focus: "t.focus()")
        let answered = await sleeps(react, typing: "a reply", focus: "t.focus()", then: "t.value = t.defaultValue = ''")
        record("hibernation: a box whose page adopts each letter as its default still counts until it is emptied",
            reacted == false && answered == true, "typed \(shown(reacted)), emptied \(shown(answered))")

        let editor = "r.innerHTML = `<p><span contenteditable=false>Write something</span><span>\\u200b"
        let blank = await sleeps(rich, typing: "a post", focus: "r.focus()", then: editor + "</span></p>`; ''")
        let labelled = await sleeps(rich, typing: "a post", focus: "r.focus()", then: editor + "a post</span></p>`; ''")
        record("hibernation: a rich text box's placeholder and zero-width space aren't text",
            blank == true && labelled == false, "emptied \(shown(blank)), with words \(shown(labelled))")

        let step = await sleeps(form, typing: "fixture", focus: "pass.focus()", then: "document.forms[0].style.display = 'none'; ''")
        record("hibernation: a typed password stops counting once its box is hidden", step == true, shown(step))

        await testStuckPage(manager: manager)
        await testStuckPages(manager: manager)
        await testStuckTypedPage(manager: manager)
    }

    /// a page typed in, then too stuck to say so
    private static func testStuckTypedPage(manager: TabManager) async {
        let front = manager.newTab(url: nil, select: true), tab = manager.newTab(url: nil, select: true)
        let patience = BrowserTab.stuckPatience
        defer {
            for tab in [tab, front] { manager.close(tab) }
            BrowserTab.stuckPatience = patience
        }
        BrowserTab.stuckPatience = .zero
        func load(_ title: String) async {
            manager.selectedTabID = tab.id
            tab.activateIfNeeded()
            tab.webView.loadHTMLString(
                "<title>\(title)</title><textarea id=t></textarea>", baseURL: URL(string: "http://typed.selftest.example/"))
            await settle(.seconds(25)) { tab.title == title && !tab.isLoading }
        }
        func type() async {
            manager.selectedTabID = tab.id
            tab.webView.window?.makeFirstResponder(tab.webView)
            _ = try? await tab.webView.evaluateJavaScript("t.focus(); ''")
            (tab.webView as AnyObject as? NSTextInputClient)?.insertText(
                "a comment", replacementRange: NSRange(location: NSNotFound, length: 0))
            try? await Task.sleep(for: .milliseconds(300))
        }
        /// busy for `ms` from now, in the background; what its box holds
        func hang(_ ms: Int) async -> String {
            manager.selectedTabID = front.id
            let text = try? await tab.webView.evaluateJavaScript(
                "setTimeout(() => { const end = Date.now() + \(ms); while (Date.now() < end); }, 100); t.value") as? String
            try? await Task.sleep(for: .milliseconds(300))
            return text ?? "none"
        }
        func sleepsByPolicy() async -> Bool {
            for _ in 0..<3 { await tab.sleepIfIdle { true } }
            return tab.isHibernated
        }

        await load("typed 1")
        await type()
        let text = await hang(20000), slept = await sleepsByPolicy()
        await manager.relieveMemoryPressure()
        let sleptCritical = tab.isHibernated
        await tab.sleepIfIdle(asked: true) { true }
        record("hibernation: a page typed in, then stuck, stays awake even when memory is critical, until the user asks",
            text == "a comment" && !slept && !sleptCritical && tab.isHibernated,
            "held '\(text)', asleep: by itself \(slept), critical \(sleptCritical), asked \(tab.isHibernated)")

        await load("typed 2")
        await type()
        _ = try? await tab.webView.evaluateJavaScript("t.value = ''; ''")
        manager.selectedTabID = front.id
        // answers that it holds nothing, but isn't idle any more when that is in
        var asks = 0
        await tab.sleepIfIdle { asks += 1; return asks == 1 }
        await type()
        let again = await hang(7000), sleptAgain = await sleepsByPolicy()
        record("hibernation: a page emptied, then typed in again and stuck, stays awake", asks == 2 && again == "a comment" && !sleptAgain,
            "asked \(asks) times, held '\(again)', asleep \(sleptAgain)")

        await load("typed 3")
        await type()
        await load("typed 4")
        let fresh = await hang(7000), sleptFresh = await sleepsByPolicy()
        record("hibernation: typing in a page doesn't keep the next one in its tab awake", fresh.isEmpty && sleptFresh,
            "held '\(fresh)', asleep \(sleptFresh)")
    }

    /// several stuck pages when memory is critical
    private static func testStuckPages(manager: TabManager) async {
        let tabs = (0..<3).map { _ in manager.newTab(url: nil, select: false) }
        defer { for tab in tabs { manager.close(tab) } }
        for (i, tab) in tabs.enumerated() {
            tab.activateIfNeeded()
            tab.webView.loadHTMLString("<title>one of three</title>", baseURL: URL(string: "http://stuck\(i).selftest.example/"))
            await settle(.seconds(10)) { tab.title == "one of three" && !tab.isLoading }
        }
        for tab in tabs {
            _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => { const end = Date.now() + 25000; while (Date.now() < end); }, 500); ''")
        }
        try? await Task.sleep(for: .milliseconds(800))
        let could = tabs.allSatisfy(\.canHibernate)
        let start = ContinuousClock.now
        await manager.relieveMemoryPressure()
        let took = ContinuousClock.now - start
        record("hibernation: three stuck pages cost one wait between them when memory is critical",
            could && tabs.allSatisfy(\.isHibernated) && took >= .seconds(4) && took < .seconds(10),
            "could \(could), asleep \(tabs.map(\.isHibernated)) after \(took)")
    }

    /// a page whose script never lets it say whether it holds text
    private static func testStuckPage(manager: TabManager) async {
        let stuck = manager.newTab(url: nil, select: false), patience = BrowserTab.stuckPatience
        defer {
            manager.close(stuck)
            BrowserTab.stuckPatience = patience
        }
        BrowserTab.stuckPatience = .zero
        var pages = 0
        /// a new page, its box holding `text`, busy for `ms` from soon after it loads
        func hang(_ ms: String, text: String = "") async {
            pages += 1
            let title = "stuck \(pages)"
            stuck.activateIfNeeded()
            stuck.webView.loadHTMLString("""
                <title>\(title)</title><textarea id=t></textarea><script>
                t.value = '\(text)'
                onload = () => setTimeout(() => { const end = Date.now() + \(ms); while (Date.now() < end); }, 400)
                </script>
                """, baseURL: URL(string: "http://stuck.selftest.example/"))
            // the page before may be busy still
            await settle(.seconds(25)) { stuck.title == title && !stuck.isLoading }
            try? await Task.sleep(for: .milliseconds(700))
        }
        /// whether the page is asleep after each of `checks`
        func check(_ checks: Int) async -> [Bool] {
            var asleep: [Bool] = []
            for _ in 0..<checks {
                await stuck.sleepIfIdle { true }
                asleep.append(stuck.isHibernated)
            }
            return asleep
        }

        await hang("4000")
        let twice = await check(2)
        _ = try? await stuck.webView.evaluateJavaScript("t.value = 'a comment'; ''")
        let held = await check(1)
        await hang("9000")
        let again = await check(3)
        record("hibernation: a page too stuck to answer sleeps at the third check in a row, counted anew once it answers",
            twice == [false, false] && held == [false] && again == [false, false, true],
            "asleep: stuck \(twice), holding text \(held), stuck again \(again)")

        await hang("15000")
        BrowserTab.stuckPatience = .seconds(5)
        let early = await check(3)
        try? await Task.sleep(for: .milliseconds(2500))
        let late = await check(1)
        record("hibernation: three unanswered checks close together don't sleep a page before it has been stuck for long enough",
            patience == .seconds(120) && early == [false, false, false] && late == [true],
            "patience \(patience), asleep: early \(early), late \(late)")

        await hang("3000", text: "a comment")
        await manager.relieveMemoryPressure()
        record("hibernation: a page slow to answer keeps its unsent text when memory is critical", !stuck.isHibernated,
            "asleep \(stuck.isHibernated)")

        await hang("15000")
        let could = stuck.canHibernate
        await manager.relieveMemoryPressure()
        record("hibernation: a stuck page sleeps at once when memory is critical", could && stuck.isHibernated,
            "could \(could), asleep \(stuck.isHibernated)")

        await hang("60000")
        let process = stuck.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0
        let start = ContinuousClock.now
        await stuck.sleepIfIdle(asked: true) { true }
        let took = ContinuousClock.now - start
        record("hibernation: a page stuck for long sleeps when asked, without waiting on it",
            stuck.isHibernated && took < .seconds(3), "asleep \(stuck.isHibernated) after \(took)")
        guard process > 0 else { return }
        await settle(.seconds(30)) { kill(process, 0) != 0 }
        let isGone = kill(process, 0) != 0
        note("hibernation: the process of a page stuck for 60 s is \(isGone ? "gone" : "still there") \(ContinuousClock.now - start) later")
        if !isGone { kill(process, SIGKILL) }
    }

    /// "Put N Tabs to Sleep" with a tab in use among them
    private static func testSleepingSelection(manager: TabManager) async {
        let front = manager.newTab(url: nil, select: true), busy = manager.newTab(url: nil, select: true)
        defer {
            manager.clearSelection()
            for tab in [front, busy] { manager.close(tab) }
        }
        func fill(_ page: BrowserTab) async {
            page.activateIfNeeded()
            page.webView.loadHTMLString("<input id=note>", baseURL: URL(string: "https://sleep.selftest.example/"))
            await settle(.seconds(5)) { !page.isLoading && page.webView.url?.host == "sleep.selftest.example" }
        }
        /// whether `busy` slept when put to sleep with an idle tab; nil if the idle one didn't, or
        /// what stayed selected isn't what stayed awake
        func sleeps() async -> Bool? {
            manager.selectedTabID = front.id
            let quiet = manager.newTab(url: nil, select: false)
            defer { manager.close(quiet) }
            await fill(quiet)
            manager.selection = [busy.id, quiet.id]
            manager.hibernateSelection()
            await settle(.seconds(5)) { quiet.isHibernated }
            try? await Task.sleep(for: .milliseconds(1500))
            return quiet.isHibernated && manager.selection == (busy.isHibernated ? [] : [busy.id]) ? busy.isHibernated : nil
        }
        func shown(_ slept: Bool?) -> String { slept.map { "busy asleep=\($0)" } ?? "the idle tab stayed awake, or the wrong tabs stayed selected" }

        await fill(busy)
        let played = (try? await busy.webView.callAsyncJavaScript(
            silentLoop + " window.__sleepAudio = a; await a.play(); return true;", contentWorld: .page)) as? Bool == true
        await settle(.seconds(5)) { busy.isPlayingMediaContent }
        let playing = busy.isPlayingMediaContent, playingSlept = await sleeps()
        record("hibernation: putting selected tabs to sleep spares one that is playing",
            played && playing && playingSlept == false, "played \(played) playing \(playing), \(shown(playingSlept))")
        _ = try? await busy.webView.evaluateJavaScript("window.__sleepAudio.pause(); ''")
        await settle(.seconds(5)) { !busy.isPlayingMediaContent }

        if let server = serveLoopback(
            String(repeating: "x", count: 4000), type: "application/octet-stream",
            status: "200 OK\r\nContent-Disposition: attachment; filename=\"selftest-sleep.bin\"", trickle: 30) {
            defer {
                shutdown(server.socket, SHUT_RDWR)
                close(server.socket)
            }
            let before = Set(DownloadManager.shared.items.map(\.id))
            await withCheckedContinuation { (made: CheckedContinuation<Void, Never>) in
                busy.webView.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/")!)) { download in
                    busy.webView(busy.webView, contextMenuDidCreateDownload: download)
                    made.resume()
                }
            }
            let running = DownloadManager.shared.isDownloading(from: busy.webView), could = busy.canHibernate
            let downloadingSlept = await sleeps(), stillRunning = DownloadManager.shared.isDownloading(from: busy.webView)
            record("hibernation: putting selected tabs to sleep spares one that is downloading",
                running && could && stillRunning && downloadingSlept == false,
                "running \(running)→\(stillRunning), could \(could), \(shown(downloadingSlept))")
            for item in DownloadManager.shared.items where !before.contains(item.id) {
                item.cancel()
                DownloadManager.shared.remove(item)
                if let file = item.destination { try? FileManager.default.removeItem(at: file) }
            }
        } else {
            record("hibernation: a slow download is served", false)
        }

        _ = try? await busy.webView.evaluateJavaScript("note.focus(); document.execCommand('insertText', false, 'half a letter'); ''")
        let could = busy.canHibernate, unsentSlept = await sleeps()
        record("hibernation: putting selected tabs to sleep spares one with unsent text", could && unsentSlept == false,
            "could \(could), \(shown(unsentSlept))")
        await fill(busy)

        // a near-silent tone with no media element; a page starts one only on screen
        manager.selectedTabID = busy.id
        let context = (try? await busy.webView.callAsyncJavaScript("""
            const c = new AudioContext(), o = c.createOscillator(), g = c.createGain();
            g.gain.value = 0.0005; o.frequency.value = 30; o.connect(g).connect(c.destination); o.start();
            await Promise.race([c.resume(), new Promise(r => setTimeout(r, 1000))]); return c.state
            """, contentWorld: .page)) as? String ?? "failed"
        await settle(.seconds(5)) { busy.isPlayingMedia }
        manager.selectedTabID = front.id
        let sounding = busy.isPlayingMedia && !busy.isPlayingMediaContent && busy.canHibernate
        await busy.sleepIfIdle { true }
        let toneSlept = busy.isHibernated, toneAsked = await sleeps(), stillSounding = busy.isPlayingMedia
        busy.setMuted(true)
        try? await Task.sleep(for: .seconds(2))
        let muted = busy.isPlayingMedia
        busy.setMuted(false)
        record("hibernation: a tab playing Web Audio stays awake, by itself and when asked",
            sounding && stillSounding && !toneSlept && toneAsked == false,
            "context \(context), sounding \(sounding)→\(stillSounding), by itself asleep=\(toneSlept), \(shown(toneAsked)), still sounding with the tab muted \(muted)")
        await fill(busy)

        // a stand-in for WebKit's own answer: a real share raises the Screen Recording prompt
        if let state = class_getInstanceMethod(WKWebView.self, NSSelectorFromString("_displayCaptureState")) {
            let page = busy.webView
            let sharing: @convention(block) (WKWebView) -> Int = { $0 === page ? 1 : 0 }
            let real = method_setImplementation(state, imp_implementationWithBlock(sharing))
            defer { method_setImplementation(state, real) }
            let could = busy.canHibernate
            await busy.sleepIfIdle { true }
            let slept = busy.isHibernated, asked = await sleeps()
            record("hibernation: a tab WebKit says is sharing the screen stays awake, by itself and when asked",
                could && !slept && asked == false, "could \(could), by itself asleep=\(slept), \(shown(asked))")
        } else {
            record("hibernation: WebKit says whether a page shares the screen", false)
        }
        await fill(busy)

        let site = "https://sleep.selftest.example"
        manager.currentProfile.sitePermissions.set(.allow, for: site, .notifications, ephemeral: false)
        defer { manager.currentProfile.sitePermissions.forget(site) }
        busy.setAppBadge(.count(3), origin: site)
        await busy.sleepIfIdle { true }
        let marked = busy.mayNotify && busy.appBadge != nil, sleptAlone = busy.isHibernated, asked = await sleeps()
        record("hibernation: a tab that may notify and has a badge sleeps when asked, never by itself",
            marked && !sleptAlone && asked == true, "marked \(marked), by itself asleep=\(sleptAlone), \(shown(asked))")
    }
}
#endif
