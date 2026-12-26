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
    /// a site's service worker runs in its page's process, whose site a cross-site redirect into it
    /// must not have mixed: a worker-only process exits on every memory warning and relaunches
    static func testServiceWorkerHost(manager: TabManager) async {
        func processes() -> Int { BrowserTab.processPool.spiValue(forKey: "_webProcessCountIgnoringPrewarmedAndCached") as? Int ?? -1 }
        func pid(_ tab: BrowserTab) -> Int32 { tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0 }
        // each check's worker on a site no earlier check left a process for
        func check(_ name: String, on host: String, open: (_ worker: String, _ other: String) async -> BrowserTab) async {
            let terminate = Selector(("_terminateServiceWorkers"))
            if BrowserTab.processPool.responds(to: terminate) { BrowserTab.processPool.perform(terminate) }
            guard
                let server = LiveLoopback(reply: { path, _ in
                    if let to = path.range(of: "/redirect?to=").map({ String(path[$0.upperBound...]) }) {
                        return Data("HTTP/1.1 302 Found\r\nLocation: \(to)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    }
                    let (type, text) =
                        path.hasPrefix("/sw.js")
                        ? ("text/javascript", "onfetch = () => {}")
                        : ("text/html", "<!doctype html><title>page</title><a href=/x>x</a>")
                    let body = Data(text.utf8)
                    return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
                })
            else { return record("swhost: \(name): a loopback server starts", false) }
            defer { server.close() }
            let hosts = ["localhost", "127.0.0.1"].sorted { a, _ in a == host }.map { "http://\($0):\(server.port)" }
            let tab = await open(hosts[0], hosts[1])
            defer { manager.close(tab) }
            // a page on a third site, whose process ends while the worker is counted
            let ending = WKWebView(frame: .zero, configuration: BrowserTab.defaultConfiguration())
            ending.loadHTMLString("<title>ending</title>", baseURL: URL(string: "https://swhost-ending.example/"))
            for _ in 0..<50 where ending.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(300))
            let before = processes()
            let state = try? await tab.webView.callAsyncJavaScript(
                "await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready; return 'ready'",
                contentWorld: .page) as? String
            // a process ending elsewhere only lowers the count, so the worker shows in the higher of the two
            let ready = processes()
            if ending.responds(to: Selector(("_close"))) { ending.perform(Selector(("_close"))) }
            try? await Task.sleep(for: .milliseconds(300))
            let added = max(ready, processes()) - before
            record(
                "swhost: \(name): the page's service worker runs in its own process",
                state == "ready" && added == 0 && tab.webView.url?.host() == host,
                "\(state ?? "no worker"), \(tab.webView.url?.absoluteString ?? "nil") in \(pid(tab)), +\(added) processes")
        }
        await check("a new tab sent across sites by a redirect", on: "localhost") { worker, other in
            let tab = manager.newTab(url: URL(string: other + "/redirect?to=" + worker + "/page")!, select: false)
            await tab.settle()
            return tab
        }
        await check("a link sent across sites by a redirect", on: "127.0.0.1") { worker, other in
            let tab = manager.newTab(url: URL(string: other + "/page")!, select: false)
            await tab.settle()
            _ = try? await tab.webView.evaluateJavaScript(
                "document.querySelector('a').href = '\(other)/redirect?to=\(worker)/page'; document.querySelector('a').click(); 0")
            for _ in 0..<50 where tab.webView.url?.absoluteString.hasPrefix(worker) != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            await tab.settle()
            return tab
        }
        await check("a new tab", on: "localhost") { worker, _ in
            let tab = manager.newTab(url: URL(string: worker + "/page")!, select: false)
            await tab.settle()
            return tab
        }
        // a redirect's target across sites gets no SameSite=Strict cookie, whoever started the chain
        if let server = LiveLoopback(reply: { path, port in
            if let to = path.range(of: "/redirect?to=").map({ String(path[$0.upperBound...]) }) {
                return Data("HTTP/1.1 302 Found\r\nLocation: \(to)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            let link = "<a href='/redirect?to=http://localhost:\(port)/landing'>x</a>"
            let text =
                path.hasPrefix("/auto") ? link + "<script>onload = () => document.querySelector('a').click()</script>"
                : path.hasPrefix("/link") ? link : "<title>landing</title>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)".utf8)
        }) {
            defer { server.close() }
            let other = "http://127.0.0.1:\(server.port)"
            let tab = manager.newTab(url: URL(string: other + "/blank")!, select: false)
            defer { manager.close(tab) }
            await tab.settle()
            let jar = tab.dataStore.httpCookieStore
            let strict = HTTPCookie(properties: [
                .domain: "localhost", .path: "/", .name: "strict", .value: "1", .sameSitePolicy: HTTPCookieStringPolicy.sameSiteStrict,
            ])!
            await jar.setCookie(strict)
            func landing(_ go: () async -> Void) async -> String {
                let seen = server.heads.count
                await go()
                await settle(.seconds(5)) { server.heads.dropFirst(seen).contains { $0.hasPrefix("GET /landing") } }
                await tab.settle()
                return server.heads.dropFirst(seen).last { $0.hasPrefix("GET /landing") } ?? "no landing request"
            }
            let scripted = await landing { tab.load(URL(string: other + "/auto")!) }
            record(
                "swhost: a page's scripted link across sites keeps its initiator, so no SameSite=Strict cookie rides along",
                scripted.hasPrefix("GET") && !scripted.contains("strict=1"), scripted)
            tab.load(URL(string: other + "/link")!)
            await tab.settle()
            let clicked = await landing { _ = try? await tab.webView.evaluateJavaScript("document.querySelector('a').click(); 0") }
            let loaded = await landing { tab.load(URL(string: other + "/redirect?to=http://localhost:\(server.port)/landing")!) }
            let direct = await landing { tab.load(URL(string: "http://localhost:\(server.port)/landing")!) }
            record(
                "swhost: a click or a load restarted across sites sends no SameSite=Strict cookie; a direct load of the site does",
                [clicked, loaded].allSatisfy { $0.hasPrefix("GET") && !$0.contains("strict=1") } && direct.contains("strict=1"),
                "click: \(clicked) | load: \(loaded) | direct: \(direct)")
            await jar.deleteCookie(strict)
        } else {
            record("swhost: a loopback server starts for the SameSite check", false)
        }
        func hangs() -> [String] { Diagnostics.recent.map(\.message).filter { $0.hasPrefix("page stopped answering") } }
        let before = hangs().count
        let quick = BrowserTab(), stuck = BrowserTab()
        stuck.webView.loadHTMLString("<title>stuck</title>", baseURL: nil)
        await stuck.settle()
        quick.webViewWebProcessDidBecomeUnresponsive(quick.webView)
        stuck.webView.evaluateJavaScript("setTimeout(() => { for (;;) {} }, 0); 0", completionHandler: nil)
        try? await Task.sleep(for: .milliseconds(200))
        stuck.webView.reload()
        await settle(.seconds(20)) { hangs().count > before }
        try? await Task.sleep(for: BrowserTab.hangGrace + .seconds(1))
        let said = Array(hangs().dropFirst(before))
        record(
            "swhost: a page silent past the grace is logged with its state, and one that answers is not",
            said.count == 1 && said[0].hasPrefix("page stopped answering: in the background, unmounted, "), "\(said)")
        let kill = Selector(("_killWebContentProcess"))
        if stuck.webView.responds(to: kill) { stuck.webView.perform(kill) }
    }

    /// each switch installs its own lists and no other's. leaves ads on, the rest off
    static func testBlockingSwitches(_ tab: BrowserTab) async {
        let blocker = ContentBlocker.shared
        let extras = ContentBlocker.catalog
        let wereOn = extras.filter(blocker.isOn)
        func settle() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }
        // a cookie-list cosmetic rule and an annoyance-only one, on a page of our own
        func hidden() async -> String {
            _ = await loadRemote(tab, "https://example.com/?switches=\(UUID().uuidString)")
            let script = """
                (() => { const out = []; for (const id of ["cookie-banner", "push-notification"]) {
                  const el = document.createElement("div"); el.id = id; el.textContent = "x"; document.body.append(el);
                  out.push(getComputedStyle(el).display === "none" ? "hidden" : "shown") } return out.join(",") })()
                """
            return (try? await tab.webView.evaluateJavaScript(script)) as? String ?? "?"
        }

        for list in extras { blocker.setList(list, enabled: false) }
        blocker.isEnabled = false
        await settle()
        record(
            "blocker: with every switch off nothing is installed and nothing claims to have failed",
            blocker.ruleCount == 0 && !blocker.isActive && blocker.statusLine.hasPrefix("Blocking is off"),
            blocker.statusLine)

        blocker.setList(extras[0], enabled: true)
        await settle()
        let cookieRules = blocker.ruleCount
        let cookiesOnly = await hidden()
        let ads = await probe(tab.webView, urls: ["ad": "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"])
        record(
            "blocker: the cookie switch hides cookie banners with ads left alone",
            cookiesOnly == "hidden,shown" && ads["ad"] == "ok", "\(cookiesOnly), ad \(ads["ad"] ?? "?"), \(cookieRules) rules")

        blocker.setList(extras[1], enabled: true)
        await settle()
        let both = blocker.ruleCount
        blocker.setList(extras[0], enabled: false)
        await settle()
        let annoyances = await hidden()
        record(
            "blocker: annoyances already hold the cookie list, which is not compiled twice",
            both == blocker.ruleCount && both > cookieRules && annoyances == "hidden,hidden",
            "both \(both), annoyances alone \(blocker.ruleCount), \(annoyances)")

        blocker.setList(extras[1], enabled: true)
        blocker.isEnabled = true
        await settle()
        record(
            "blocker: ads and annoyances together leave no rule out at WebKit's limit",
            blocker.overCeilingCount == 0 && blocker.ruleCount > 0,
            "\(blocker.ruleCount) rules, \(blocker.overCeilingCount) left out")
        blocker.setList(extras[1], enabled: false)
        await settle()
        let popup = BrowserTab()
        _ = await loadRemote(popup, "https://popads.net/")
        let refusal = popup.loadError ?? "loaded"
        let control = await loadRemote(popup, "https://example.org/")
        let lists = UserDefaults.standard.array(forKey: "contentBlockingCompiledIDs")?.count ?? 0
        record(
            "blocker: a page on the pop-up ads list is blocked whole, by a rule list of its own",
            refusal.contains("content blocker") && control && lists == 3,
            "popads.net: \(refusal), control \(control ? "loaded" : "failed"), \(lists) lists")
        for list in wereOn { blocker.setList(list, enabled: true) }
        await settle()
    }

    /// a rule swap reloads the page on screen once, an off-screen page once when shown, and a
    /// page loaded after the swap never
    static func testRuleSwapReloads(_ manager: TabManager) async {
        let blocker = ContentBlocker.shared, list = ContentBlocker.catalog[0], wasOn = blocker.isOn(list)
        let previous = manager.selectedTabID
        let shown = manager.newTab(url: nil, select: true)
        let early = manager.newTab(url: nil, select: false), late = manager.newTab(url: nil, select: false)
        for tab in [shown, early] { _ = await loadRemote(tab, "https://example.com/?swap=\(UUID().uuidString)") }
        let before = [shown, early].map(\.userAgentDecisions)

        blocker.setList(list, enabled: !wasOn)
        try? await Task.sleep(for: .milliseconds(100))
        await blocker.waitForIdle()
        _ = await loadRemote(late, "https://example.com/?swap-late")
        let lateBefore = late.userAgentDecisions
        for _ in 0..<50 where shown.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        let atSwap = [shown.userAgentDecisions - before[0], early.userAgentDecisions - before[1]]

        for tab in [early, late] {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .milliseconds(300))
            for _ in 0..<50 where tab.webView.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let shownLater = [early.userAgentDecisions - before[1], late.userAgentDecisions - lateBefore]
        record(
            "blocker: a rule swap reloads the shown page now, a hidden one when shown, a newer one never",
            atSwap == [1, 0] && shownLater == [1, 0],
            "at swap shown/hidden \(atSwap), once shown hidden/newer \(shownLater)")

        manager.selectedTabID = previous
        for tab in [shown, early, late] { manager.close(tab) }
        blocker.setList(list, enabled: wasOn)
        try? await Task.sleep(for: .milliseconds(100))
        await blocker.waitForIdle()
    }

    /// against a stand-in list on loopback whose first ask fails: only looks hosts up, no page is loaded
    static func testAdultHistory() async {
        guard let manager = ExtensionManager.shared.tabManager else { return }
        let blocker = ContentBlocker.shared
        let earlier = URL(string: "https://adult.selftest.example/earlier")!
        let adult = URL(string: "https://adult.selftest.example/page")!
        let plain = URL(string: "https://adult-control.selftest.example/")!
        let asked = OSAllocatedUnfairLock(initialState: 0)
        guard
            let server = LiveLoopback(reply: { _, _ in
                let first = asked.withLock { $0 += 1; return $0 == 1 }
                let body = first ? "" : "||adult.selftest.example^\n"
                return Data(
                    "HTTP/1.1 \(first ? "503 Service Unavailable" : "200 OK")\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            })
        else { return record("adult sites: a loopback list server starts", false) }
        let standard = ContentBlocker.adultList
        ContentBlocker.adultList = Blocklist(
            id: "selftestadult", name: "", detail: "", url: URL(string: "http://127.0.0.1:\(server.port)/nsfw.txt")!)
        let copy = blocker.cacheURL(ContentBlocker.adultList)
        try? FileManager.default.removeItem(at: copy)
        let tab = manager.newTab(url: nil, select: false)
        defer {
            server.close()
            manager.history.forget { [earlier, adult, plain].contains($0.url) }
            manager.close(tab)
            ContentBlocker.adultList = standard
            try? FileManager.default.removeItem(at: copy)
            for key in ["etag", "expires"] { UserDefaults.standard.removeObject(forKey: "blocklist.selftestadult.\(key)") }
        }
        let engine = CommandBarEngine(manager: manager)
        func kept(_ url: URL) -> Bool { manager.history.entries.contains { $0.url == url } }
        func listed() -> Bool {
            engine.items(input: "", scope: .history, textHits: [], suggestions: []).contains { $0.url == earlier }
                || engine.items(input: "adult", scope: nil, textHits: [], suggestions: []).contains { $0.url == earlier }
        }
        func settled() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }

        tab.onDidNavigate?(earlier, "Before")
        let savedWhileOff = kept(earlier)
        blocker.keepsAdultSitesOutOfHistory = true
        await settled()
        tab.onDidNavigate?(adult, "Waiting")
        tab.onDidNavigate?(plain, "Waiting")
        record(
            "adult sites: while the list can't be had, a visit waits instead of landing in history",
            !kept(adult) && !kept(plain) && blocker.awaitsAdultList,
            "kept adult \(kept(adult)), other \(kept(plain)), list asked \(asked.withLock { $0 }), "
                + "row says paused \(blocker.awaitsAdultList)")
        await settled()
        record(
            "adult sites: once the list is in, the visits that waited land unless listed",
            !kept(adult) && kept(plain) && !blocker.awaitsAdultList,
            "kept adult \(kept(adult)), other \(kept(plain)), list asked \(asked.withLock { $0 })")
        record(
            "adult sites: an earlier visit stops being suggested once the switch is on",
            savedWhileOff && !listed() && engine.autofill(for: "adult.self") == nil,
            "saved while off \(savedWhileOff), on the list \(blocker.isAdult(earlier))")
        manager.history.forget { $0.url == plain }
        tab.onDidNavigate?(adult, "After")
        tab.onDidNavigate?(plain, "Control")
        record(
            "adult sites: a visit is kept out of history, any other page still lands there",
            !kept(adult) && kept(plain) && !blocker.isAdult(plain))
        blocker.keepsAdultSitesOutOfHistory = false
        await blocker.waitForIdle()
        record("adult sites: with the switch off nothing is looked up", !blocker.isAdult(adult))
    }

    /// the refresh schedule, against a list of our own on loopback: when a host is asked, and with what
    static func testBlocklistSchedule() async {
        let blocker = ContentBlocker.shared
        let hour: TimeInterval = 3600
        record(
            "blocklists: a list's Expires line is read in days or hours",
            ContentBlocker.expiry(in: "! Title: A\n! Expires: 4 days (update frequency)\n") == 96 * hour
                && ContentBlocker.expiry(in: "! Expires: 8 hours\n") == 8 * hour
                && ContentBlocker.expiry(in: "||ads.selftest.example^\n") == nil)

        let first = "! Title: Selftest\n! Expires: 1 hours\n||ads.selftest.example^\n"
        let second = first + "||more.selftest.example^\n"
        let asked = OSAllocatedUnfairLock(initialState: 0)
        guard
            let server = LiveLoopback(reply: { _, _ in
                func http(_ status: String, _ tag: String, _ body: String? = nil) -> Data {
                    let length = body.map { "Content-Length: \($0.utf8.count)\r\n" } ?? ""
                    return Data("HTTP/1.1 \(status)\r\nETag: \"\(tag)\"\r\n\(length)Connection: close\r\n\r\n\(body ?? "")".utf8)
                }
                switch asked.withLock({ $0 += 1; return $0 }) {
                case 1: return http("200 OK", "v1", first)
                case 2: return http("304 Not Modified", "v1")
                case 3: return http("200 OK", "v2", second)
                default: return http("304 Not Modified", "v2")
                }
            })
        else { return record("blocklists: a loopback server starts", false) }
        defer { server.close() }
        let list = Blocklist(
            id: "selftest", name: "Selftest", detail: "", url: URL(string: "http://127.0.0.1:\(server.port)/list.txt")!)
        let copy = blocker.cacheURL(list)
        defer {
            try? FileManager.default.removeItem(at: copy)
            for key in ["etag", "expires"] { UserDefaults.standard.removeObject(forKey: "blocklist.selftest.\(key)") }
        }
        func age(_ hours: Double) {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -hours * hour)], ofItemAtPath: copy.path)
        }
        func compared(_ request: Int, with tag: String) -> Bool {
            server.heads.indices.contains(request) && server.heads[request].contains("If-None-Match: \"\(tag)\"")
        }

        let fetched = await blocker.fetch(list, force: false)
        record(
            "blocklists: a list with no copy is downloaded, with no tag to compare",
            fetched?.text == first && fetched?.isNew == true && server.heads.count == 1
                && !server.heads[0].contains("If-None-Match"))

        age(20)
        let current = await blocker.fetch(list, force: false)
        record(
            "blocklists: a copy is current for a day at least, whatever its Expires line, and its host is not asked",
            current?.isNew == false && server.heads.count == 1, "\(server.heads.count) requests")

        age(25)
        let unchanged = await blocker.fetch(list, force: false)
        let after = await blocker.fetch(list, force: false)
        record(
            "blocklists: a copy past its period is due; an unchanged list answers 304, is not new, and its clock restarts",
            unchanged?.text == first && unchanged?.isNew == false && after?.isNew == false && server.heads.count == 2
                && compared(1, with: "v1"),
            "\(server.heads.count) requests")

        let changed = await blocker.fetch(list, force: true)
        _ = await blocker.fetch(list, force: true)
        record(
            "blocklists: a changed list is downloaded, and compared by its new tag from then on",
            changed?.text == second && changed?.isNew == true && compared(2, with: "v1") && compared(3, with: "v2"),
            "\(server.heads.count) requests")
    }
}
#endif
