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
    /// the cookie-carrying fetch against a loopback server: cookies, redirects, caps and refusals
    static func testLiveFetch(manager: TabManager) async {
        let space = manager.currentSpace
        let profile = space.profileID
        let store = ProfileStore.dataStore(for: profile).httpCookieStore
        let rss = """
            <rss version="2.0"><channel><title>Loopback</title>
            <item><title>Served</title><link>/post</link><pubDate>Wed, 04 Nov 2026 10:30:00 +0000</pubDate></item>
            </channel></rss>
            """
        let big = Data(repeating: 0x61, count: ProfileFetch.maxBytes + 1)
        guard
            let server = LiveLoopback(reply: { path, port in
                func http(_ status: String, _ headers: [String] = [], _ body: Data = Data("ok".utf8)) -> Data {
                    Data((["HTTP/1.1 \(status)"] + headers + ["Connection: close", "", ""]).joined(separator: "\r\n").utf8)
                        + body
                }
                let length = { (body: Data) in "Content-Length: \(body.count)" }
                switch path {
                case "/echo": return http("200 OK", ["Content-Type: text/plain", length(Data("ok".utf8))])
                case "/same": return http("302 Found", ["Location: /echo", "Content-Length: 0"], Data())
                case "/hop": return http("302 Found", ["Location: http://localhost:\(port)/echo", "Content-Length: 0"], Data())
                case "/set": return http("200 OK", ["Set-Cookie: livefetchset=1; Path=/", length(Data("ok".utf8))])
                case "/set2": return http("200 OK", ["Set-Cookie: livefetchkept=1; Path=/", length(Data("ok".utf8))])
                case "/refuse":
                    return http(
                        "421 Misdirected Request",
                        ["Set-Cookie: livefetchrefused=1; Path=/", length(Data("ok".utf8))])
                case "/expire":
                    return http(
                        "200 OK",
                        ["Set-Cookie: livefetchset=; Path=/; Expires=Thu, 01 Jan 1970 00:00:01 GMT", length(Data("ok".utf8))])
                case "/big": return http("200 OK", [length(big)], big)
                case "/stream": return http("200 OK", [], big)
                case "/feed.xml":
                    return http("200 OK", ["Content-Type: application/rss+xml", length(Data(rss.utf8))], Data(rss.utf8))
                case "/page.html":
                    let page = Data(
                        #"<html><head><link rel="alternate" type="application/rss+xml" href="/feed.xml"></head></html>"#.utf8)
                    return http("200 OK", ["Content-Type: text/html", length(page)], page)
                case "/bare.html":
                    let page = Data("<html><head><title>No feed declared</title></head></html>".utf8)
                    return http("200 OK", ["Content-Type: text/html", length(page)], page)
                default: return http("404 Not Found", ["Content-Length: 0"], Data())
                }
            })
        else { return record("live fetch: a loopback server starts", false) }
        defer { server.close() }
        let base = "http://127.0.0.1:\(server.port)"
        func url(_ path: String) -> URL { URL(string: base + path)! }
        func attempt(_ address: URL, cookies: Bool) async -> Result<ProfileFetch.Response, LiveFailure> {
            do throws(LiveFailure) {
                return .success(try await ProfileFetch.send(address, accept: "text/plain", withCookies: cookies, in: profile))
            } catch {
                return .failure(error)
            }
        }
        func fetch(_ path: String, cookies: Bool) async -> Result<ProfileFetch.Response, LiveFailure> {
            await attempt(url(path), cookies: cookies)
        }
        func failure(_ result: Result<ProfileFetch.Response, LiveFailure>) -> LiveFailure? {
            if case .failure(let failure) = result { failure } else { nil }
        }
        func forgetTestCookies() async {
            for cookie in await store.allCookies() where cookie.domain == "127.0.0.1" || cookie.domain == "localhost" {
                await store.deleteCookie(cookie)
            }
        }
        await forgetTestCookies()
        await store.setCookie(HTTPCookie(properties: [.name: "livefetch", .value: "1", .domain: "127.0.0.1", .path: "/"])!)

        let withJar = await fetch("/echo", cookies: true)
        let withJarHead = server.heads.last ?? ""
        let response = try? withJar.get()
        record(
            "live fetch: a cookie fetch carries the profile's cookie for the host, and a browser's agent",
            response?.status == 200 && withJarHead.contains("Cookie: livefetch=1")
                && withJarHead.contains("Safari/605.1.15") && withJarHead.contains("Accept: text/plain")
                && response?.headers["content-type"] == "text/plain" && response?.body == Data("ok".utf8),
            withJarHead.replacingOccurrences(of: "\r\n", with: " | "))
        _ = await fetch("/echo", cookies: false)
        record(
            "live fetch: a cookieless fetch sends none, though the jar has one",
            server.heads.last?.contains("Cookie:") == false)
        _ = await fetch("/same", cookies: true)
        record(
            "live fetch: a redirect on the same host keeps the cookie",
            server.heads.suffix(2).allSatisfy { $0.contains("Cookie: livefetch=1") },
            server.heads.suffix(2).map { $0.prefix(40) }.joined(separator: " / "))
        let hopped = await fetch("/hop", cookies: true)
        let landed = server.heads.last ?? ""
        record(
            "live fetch: a redirect to another host arrives without the cookie",
            (try? hopped.get())?.url.host() == "localhost" && landed.hasPrefix("GET /echo")
                && !landed.contains("Cookie:"),
            landed.replacingOccurrences(of: "\r\n", with: " | "))

        _ = await fetch("/set", cookies: true)
        _ = await fetch("/set2", cookies: false)
        let jar = await store.allCookies().filter { $0.domain == "127.0.0.1" }.map(\.name)
        let setHeaders = (try? await fetch("/set", cookies: true).get())?.headers ?? [:]
        record(
            "live fetch: a cookie fetch keeps what the reply sets, a cookieless one keeps nothing, and neither shows it",
            jar.contains("livefetchset") && !jar.contains("livefetchkept") && setHeaders["set-cookie"] == nil,
            "\(jar)")

        _ = await fetch("/refuse", cookies: true)
        _ = await fetch("/expire", cookies: true)
        let kept = await store.allCookies().filter { $0.domain == "127.0.0.1" }.map(\.name)
        record(
            "live fetch: a refusal's cookies and an expiring cookie are never written to the profile",
            kept.contains("livefetchset") && !kept.contains("livefetchrefused"), "\(kept)")
        let posted = try? await ProfileFetch.send(
            url("/echo"), body: Data("{}".utf8), headers: ["Origin": "https://www.selftest.example"], accept: "application/json",
            withCookies: false, in: profile)
        let postedHead = server.heads.last ?? ""
        record(
            "live fetch: a body is POSTed with the headers asked for",
            posted?.status == 200 && postedHead.hasPrefix("POST /echo") && postedHead.contains("Origin: https://www.selftest.example")
                && postedHead.contains("Accept: application/json"),
            postedHead.replacingOccurrences(of: "\r\n", with: " | "))

        let declaredTooBig = await fetch("/big", cookies: false)
        let streamedTooBig = await fetch("/stream", cookies: false)
        let notWeb = failure(await attempt(URL(string: "file:///etc/hosts")!, cookies: true))
        let closed = failure(await attempt(URL(string: "http://127.0.0.1:1/")!, cookies: false))
        record(
            "live fetch: past the size cap, declared or streamed, is unreadable; a non-web url is refused unread; "
                + "a closed port is a network failure",
            failure(declaredTooBig) == .unreadable && failure(streamedTooBig) == .unreadable && notWeb == .unreadable
                && closed == .network,
            "\(String(describing: failure(declaredTooBig))) \(String(describing: failure(streamedTooBig))) "
                + "\(String(describing: notWeb)) \(String(describing: closed))")

        // the WebKit jar's own forms: a host-only cookie and a domain cookie, as pages set them
        let page = manager.newTab(url: nil, select: false)
        page.webView.loadHTMLString("<html><body>jar</body></html>", baseURL: URL(string: "https://www.jar.selftest.example/"))
        await settle { !page.webView.isLoading && page.webView.url != nil }
        _ = try? await page.webView.evaluateJavaScript(
            """
            document.cookie = "livehost=1; path=/";
            document.cookie = "livedomain=1; domain=jar.selftest.example; path=/";
            document.cookie = "livesecure=1; domain=jar.selftest.example; path=/; secure";
            document.cookie = "livepath=1; path=/docs";
            "set"
            """)
        await settle { await store.allCookies().contains { $0.name == "livepath" } }
        let forms = await store.allCookies().filter { $0.name.hasPrefix("live") && $0.domain.contains("jar.selftest") }
            .map { "\($0.name)@\($0.domain)" }.sorted()
        func header(_ address: String) async -> String {
            await ExtensionProxyBridge.cookieHeader(for: URL(string: address)!, in: profile) ?? ""
        }
        let own = await header("https://www.jar.selftest.example/x")
        let parent = await header("https://jar.selftest.example/")
        let deeper = await header("https://deep.www.jar.selftest.example/")
        let plain = await header("http://www.jar.selftest.example/")
        let docs = await header("https://www.jar.selftest.example/docs/a")
        let docsx = await header("https://www.jar.selftest.example/docsx")
        record(
            "live fetch: WebKit keeps a host-only cookie dotless and a domain cookie dotted",
            forms.contains("livehost@www.jar.selftest.example") && forms.contains("livedomain@.jar.selftest.example"),
            "\(forms)")
        record(
            "live fetch: a host-only cookie stays on its host, a domain cookie reaches subdomains, a secure one only https",
            own.contains("livehost=1") && own.contains("livedomain=1") && own.contains("livesecure=1")
                && !parent.contains("livehost") && parent.contains("livedomain=1")
                && !deeper.contains("livehost") && deeper.contains("livedomain=1")
                && plain.contains("livehost=1") && !plain.contains("livesecure"),
            "own [\(own)] parent [\(parent)] deeper [\(deeper)] http [\(plain)]")
        record(
            "live fetch: a path cookie reaches its path and below, longest path first, and nothing beside it",
            docs.hasPrefix("livepath=1") && !docsx.contains("livepath") && !own.contains("livepath"),
            "docs [\(docs)] docsx [\(docsx)]")
        for cookie in await store.allCookies() where cookie.domain.contains("jar.selftest.example") {
            await store.deleteCookie(cookie)
        }
        manager.close(page)

        // the whole path: gate, fetch, parse, cache
        let source = LiveSource.feed(url("/feed.xml"))
        var before = server.heads.count
        let loaded = await source.load(in: space)
        record(
            "live sources: a feed loads through the space's profile with no cookie sent",
            liveRows(loaded)?.first?.link.absoluteString == base + "/post" && server.heads.count == before + 1
                && server.heads.last?.contains("Cookie:") == false,
            describe(loaded))
        before = server.heads.count
        _ = await source.load(in: space, maxAge: 60)
        let reused = server.heads.count == before
        _ = await source.load(in: space)
        let refetched = server.heads.count == before + 1
        before = server.heads.count
        async let first = source.load(in: space)
        async let second = source.load(in: space)
        let both = await [first, second]
        record(
            "live sources: a result is reused within maxAge, refetched without it, and two loads at once share a fetch",
            reused && refetched && server.heads.count == before + 1 && both.allSatisfy { liveRows($0)?.count == 1 },
            "reused \(reused) refetched \(refetched) shared \(server.heads.count - before)")
        await PrivacyCleaner.clear([], range: .hour, in: BrowserCore.shared.profile(of: space), manager: manager)
        before = server.heads.count
        _ = await source.load(in: space, maxAge: 60)
        record(
            "live sources: clearing the profile's data drops what its sources fetched", server.heads.count == before + 1)

        before = server.heads.count
        let stray = Space(name: "Stray", icon: "star")
        let incognito = makeIncognito(from: manager)
        let scout = TabManager(core: manager.core, kind: .scout)
        scout.openScoutSpace(like: space)
        let wasLocked = space.requiresUnlock
        space.requiresUnlock = true
        let lockedNow = SpaceLock.shared.isLocked(space)
        let refused = [
            await source.load(in: stray), await source.load(in: incognito.currentSpace),
            await source.load(in: scout.currentSpace), await source.load(in: space, maxAge: 60),
            await LiveSource.history(host: "selftest.example").load(in: space),
        ]
        let discoveredLocked = await Feeds.discover(from: url("/page.html"), in: space)
        space.requiresUnlock = wasLocked
        incognito.windowWillClose()
        scout.windowWillClose()
        record(
            "live sources: an incognito, Scout, locked or unlisted space is refused before anything is read",
            lockedNow && refused.allSatisfy { liveFailure($0) == .refused } && discoveredLocked.isEmpty
                && server.heads.count == before,
            refused.map(describe).joined(separator: "; "))

        let viaLink = await Feeds.discover(from: url("/page.html"), in: space)
        let viaPath = await Feeds.discover(from: url("/bare.html"), in: space)
        let itself = await Feeds.discover(from: url("/feed.xml"), in: space)
        record(
            "feeds: discovery finds a declared feed, else one at a common path, else the page is the feed",
            viaLink.map { $0.url } == [url("/feed.xml")] && viaLink.first?.title == "Loopback"
                && viaPath.map { $0.url } == [url("/feed.xml")] && itself.map { $0.url } == [url("/feed.xml")],
            "\(viaLink.map { $0.url }) \(viaPath.map { $0.url }) \(itself.map { $0.url })")
        await forgetTestCookies()
    }
}
#endif
