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
    /// a pinned tab is at home wherever its home's page takes itself with no press behind the move,
    /// and away wherever the person takes it
    static func testPinnedHome(manager: TabManager) async {
        let previous = manager.selectedTabID
        let page = """
            <html><body><form id=post method=post action="/posted"></form><script>
            if (location.pathname == '/redirects') location.replace('/redirected')
            if (location.pathname == '/posts') document.getElementById('post').submit()
            setInterval(() => {
              if (location.pathname == '/late/over') location.href = 'http://localhost:' + location.port + '/over'
            }, 250)
            </script>page</body></html>
            """
        let gone = URL(string: "http://127.0.0.1:1/gone")!
        guard let served = serveLoopback(page), let failed = serveLoopback("", status: "302 Found\r\nLocation: \(gone)")
        else { return record("pinned home: serves its pages", false) }
        var opened: [BrowserTab] = []
        defer {
            close(served.socket)
            close(failed.socket)
            for tab in opened {
                manager.togglePin(tab)
                manager.close(tab)
            }
            manager.selectedTabID = previous
        }
        func at(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(served.port)\(path)")! }
        func place(_ tab: BrowserTab) -> String {
            "at \((tab.url ?? tab.lastAttemptedURL)?.absoluteString ?? "nil"), landing \(tab.homeLanding?.absoluteString ?? "nil")"
        }
        func open(_ url: URL, until loaded: (BrowserTab) -> Bool) async -> BrowserTab {
            let tab = manager.newTab(url: url, select: false)
            opened.append(tab)
            await settle(.seconds(5)) { loaded(tab) }
            return tab
        }
        // pinned on another page of the site, then sent to `path` as its home
        func pinned(home path: String, landing: String) async -> BrowserTab {
            let tab = await open(at("/start")) { $0.url?.path() == "/start" && !$0.isLoading }
            manager.togglePin(tab)
            tab.pinnedURL = at(path)
            tab.load(at(path))
            await settle(.seconds(5)) { tab.url?.path() == landing && !tab.isLoading }
            return tab
        }

        let late = await pinned(home: "/late", landing: "/late")
        let lateLoaded = ContinuousClock.now

        let redirecting = await pinned(home: "/redirects", landing: "/redirected")
        record(
            "pinned home: a home page sending itself on by script as it loads is at home where it lands",
            redirecting.url?.path() == "/redirected" && !redirecting.isOffPinnedURL, place(redirecting))
        let posting = await pinned(home: "/posts", landing: "/posted")
        record(
            "pinned home: a home page posting a form as it loads is at home where the form lands",
            posting.url?.path() == "/posted" && !posting.isOffPinnedURL, place(posting))

        let failingHome = URL(string: "http://127.0.0.1:\(failed.port)/")!
        let failing = await open(failingHome) { $0.loadError != nil }
        manager.togglePin(failing)
        failing.pinnedURL = failingHome
        failing.load(failingHome)
        await settle(.seconds(5)) { failing.loadError != nil && failing.lastAttemptedURL == gone }
        record(
            "pinned home: a home whose redirect fails to load is at home",
            failing.url == nil && failing.lastAttemptedURL == gone && !failing.isOffPinnedURL, place(failing))

        func rows(_ marker: String) -> [BrowserTab] {
            let file = Data(
                """
                {\(marker)"spaces":[{"id":"\(UUID().uuidString)","name":"Pinned Home","tabs":[\
                {"url":"https://pinned-home.selftest.example/inbox","pinnedURL":"https://pinned-home.selftest.example/",\
                "isPinned":true}]}]}
                """.utf8)
            return (try? JSONDecoder().decode(BrowsingSession.self, from: file))?.spaces.first
                .map { TabManager.makeSpace(from: $0).tabs } ?? []
        }
        let older = rows("")
        record(
            "pinned home: a pinned row an older build saved off its home, with no landing, is at home",
            older.count == 1 && older.first?.isOffPinnedURL == false,
            "\(older.count) rows, landing \(older.first?.homeLanding?.absoluteString ?? "nil")")
        let written = (try? JSONEncoder().encode(manager.sessionSnapshot())).map { String(decoding: $0, as: UTF8.self) }
        let kept = rows("\"landingsKnown\":true,")
        record(
            "pinned home: a file this build writes says its landings are known, and a row off its home there stays off",
            written?.contains("\"landingsKnown\":true") == true && kept.first?.isOffPinnedURL == true)

        // a connection that never sends, as WebKit's preconnect can leave beside the real request
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        var server = sockaddr_in()
        server.sin_family = sa_family_t(AF_INET)
        server.sin_addr.s_addr = inet_addr("127.0.0.1")
        server.sin_port = served.port.bigEndian
        _ = withUnsafePointer(to: &server) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(silent, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        defer { close(silent) }
        redirecting.load(at("/elsewhere"))
        await settle(.seconds(5)) { redirecting.url?.path() == "/elsewhere" && !redirecting.isLoading }
        record(
            "pinned home: sent to another page of its site, a pinned tab is off home",
            redirecting.url?.path() == "/elsewhere" && redirecting.isOffPinnedURL, place(redirecting))

        SelfTest.mainWindow()?.makeKeyAndOrderFront(nil)
        manager.selectedTabID = posting.id
        await pressNatively(on: posting.webView)
        _ = try? await posting.webView.evaluateJavaScript("location.href = '/read'; 1")
        await settle(.seconds(5)) { posting.url?.path() == "/read" && !posting.isLoading }
        record(
            "pinned home: after a press in its page, the page a pinned tab goes to is off home",
            posting.url?.path() == "/read" && posting.isOffPinnedURL, place(posting))

        let stepping = await open(at("/steps")) { $0.url?.path() == "/steps" && !$0.isLoading }
        _ = try? await stepping.webView.evaluateJavaScript("history.pushState(null, '', '/steps/on'); 1")
        await settle(.seconds(5)) { stepping.url?.path() == "/steps/on" }
        stepping.goBack()
        await settle(.seconds(5)) { stepping.url?.path() == "/steps" }
        manager.togglePin(stepping)
        stepping.goForward()
        await settle(.seconds(5)) { stepping.url?.path() == "/steps/on" }
        record(
            "pinned home: a step forward through history from home is off home",
            stepping.pinnedURL?.path() == "/steps" && stepping.url?.path() == "/steps/on" && stepping.isOffPinnedURL,
            place(stepping))

        try? await Task.sleep(until: lateLoaded + .seconds(21), clock: .continuous)
        _ = try? await late.webView.evaluateJavaScript("history.replaceState(null, '', '/late/moved'); 1")
        await settle { late.url?.path() == "/late/moved" }
        record(
            "pinned home: a home page rewriting its address long after loading is at home there",
            late.url?.path() == "/late/moved" && !late.isOffPinnedURL, place(late))
        // the page's timer leaves by itself, since a script run from here may carry a user gesture; shown, it isn't throttled
        manager.selectedTabID = late.id
        _ = try? await late.webView.evaluateJavaScript("history.replaceState(null, '', '/late/over'); 1")
        await settle(.seconds(10)) { late.url?.host() == "localhost" && !late.isLoading }
        record(
            "pinned home: a home page taking itself to another site long after loading is off home",
            late.url?.host() == "localhost" && late.isOffPinnedURL, place(late))

        let home = URL(string: "https://closed-pin.selftest.example/home")!
        let atHome = BrowserTab(restoring: home, pinned: true)
        atHome.adopt(restoredTitle: "Home Page Title")
        atHome.closeToPinned()
        let away = BrowserTab(restoring: home.appending(path: "elsewhere"), pinned: true, pinnedURL: home)
        away.adopt(restoredTitle: "Elsewhere Title")
        away.closeToPinned()
        record(
            "pinned home: a pin closed back to its page keeps the page's title, and one closed from elsewhere takes its host",
            atHome.title == "Home Page Title" && away.title == "closed-pin.selftest.example",
            "at home \(atHome.title), from elsewhere \(away.title)")
    }
}
#endif
