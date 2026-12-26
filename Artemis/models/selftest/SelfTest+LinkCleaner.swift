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
    /// clicked links lose click ids and the site still sees where the visit is from; an address the app was given names no page
    static func testLinkCleaner(manager: TabManager) async {
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: LinkCleaner.enabledKey)
        let query = "id=7&fbclid=A1&gclid=B2&msclkid=C3&mkt_tok=D4&utm_source=E5&_hsenc=F6&mc_eid=G7&yclid=H8"
        let clean = "id=7&mkt_tok=D4&utm_source=E5"
        guard
            let server = LiveLoopback(reply: { path, port in
                let ad = path.split(separator: "&").first { $0.hasPrefix("ad=") }?.dropFirst(3)
                if path.hasPrefix("/hop") || ad != nil {
                    let name = ad ?? path.dropFirst(4).prefix { $0 != "?" }
                    let host = name == "local" ? "127.0.0.1:\(port)" : "shop.example"
                    return Data("HTTP/1.1 302 Found\r\nLocation: http://\(host)/to\(name)?\(query)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                let body = Data("<!doctype html><title>\(path.prefix(6))</title><p>page <a id=go>go</a>".utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            }), let endpoint = NWEndpoint.Port(rawValue: server.port)
        else { return record("linkclean: a loopback server starts", false) }
        let previous = manager.selectedTabID, before = Set(manager.tabs.map(\.id))
        let tab = manager.newTab(url: nil, select: true)
        defaults.removeObject(forKey: LinkCleaner.enabledKey)
        // made-up public sites, all answered by the server on this Mac
        let store = tab.webView.configuration.websiteDataStore, routes = store.proxyConfigurations
        store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: endpoint))]
        defer {
            store.proxyConfigurations = routes
            defaults.set(saved, forKey: LinkCleaner.enabledKey)
            ContentBlocker.shared.forgetSite("shop.example")
            server.close()
            for opened in manager.tabs where !before.contains(opened.id) { manager.close(opened) }
            manager.selectedTabID = previous
        }
        /// the query and headers the clicked link's site received
        func visit(_ name: String, from page: String = "news.example", newTab: Bool = false, href: (String) -> String = { $0 }) async -> (query: String?, head: [String]) {
            tab.load(URL(string: "http://\(page)/from\(name)")!)
            await settle(.seconds(8)) { !tab.isLoading && tab.url?.path == "/from\(name)" }
            let link = href("http://shop.example/to\(name)?\(query)")
            _ = try? await tab.webView.evaluateJavaScript("go.href = '\(link)'; go.target = '\(newTab ? "_blank" : "")'; go.click(); 1")
            await settle(.seconds(8)) { manager.tabs.contains { $0.url?.path == "/to\(name)" && !$0.isLoading } }
            let lines = server.heads.last { $0.hasPrefix("GET /to\(name)") }?.components(separatedBy: "\r\n") ?? []
            return (lines.first?.split(separator: " ").dropFirst().first?.split(separator: "?").last.map(String.init), lines.map { $0.lowercased() })
        }

        let untouched = await visit("default")
        let compiled = try? await WKContentRuleListStore.default().availableIdentifiers()
        record("linkclean: off until someone turns it on, with no rules compiled",
            untouched.query == query && compiled?.contains { $0.hasPrefix("artemis.clean-links.") } == false, "\(untouched) \(compiled ?? ["no store"])")
        defaults.set(true, forKey: LinkCleaner.enabledKey)

        let click = await visit("click")
        record("linkclean: a clicked link loses its ids and keeps the rest", click.query == clean, "\(click)")
        // the ad counters' names below must never be asked for past the server on this Mac
        guard !click.head.isEmpty else { return record("linkclean: made-up sites are answered on this Mac", false) }
        record("linkclean: the address shows the clean link", tab.url?.query() == clean, "\(tab.url?.absoluteString ?? "none")")
        let hop = await visit("hop") { $0.replacingOccurrences(of: "shop.example/to", with: "go.example/hop") }
        record("linkclean: a redirect's ids go too", hop.query == clean, "\(hop)")
        let same = await visit("same", from: "shop.example")
        record("linkclean: a site's own links are left alone", same.query == query, "\(same)")

        let blank = await visit("blank", newTab: true) { $0.replacingOccurrences(of: "shop.example/to", with: "go.example/hop") }
        let opened = manager.tabs.first { $0.url?.path == "/toblank" }
        record("linkclean: a link that opens a new tab is cleaned there", blank.query == clean && opened != nil && opened !== tab, "\(blank)")

        let signature = "ai=D1&gclid=B2&msclkid=C3&sig=AOD64_x%2By%3D&adurl=https%3A%2F%2Fshop.example%2F%3Fa%3D1%20b"
        for (name, counter) in [
            ("services", "www.googleadservices.com/pagead/aclk"), ("click", "ad.doubleclick.net/ddm/clk/1"),
        ] {
            let ad = "sa=L&ad=\(name)ad&\(signature)"
            let behind = await visit("\(name)ad") { _ in "http://\(counter)?\(ad)" }
            let asked = server.heads.compactMap { $0.components(separatedBy: "\r\n").first }.filter { $0.contains("&ad=\(name)ad&") }
            record("linkclean: \(counter) gets its signed link untouched",
                asked == ["GET /\(counter.split(separator: "/", maxSplits: 1)[1])?\(ad) HTTP/1.1"], "\(asked)")
            record("linkclean: \(counter): the page behind it is still cleaned", behind.query == clean, "\(behind)")
        }
        let signed = "back=https%3A%2F%2Fa.example%2Fin%3Fx%3D1%26gclid%3DB2&who=a%2Bb%20c&sig=A%2Bx%2F%3D%3D&none=&t=~1"
        let whole = await visit("signed") { _ in "http://shop.example/tosigned?\(signed)" }
        record("linkclean: a signed link with no ids arrives byte for byte", whole.query == signed, "\(whole.query ?? "none")")
        let tagged = await visit("tagged") { _ in "http://shop.example/totagged?\(signed)&fbclid=A1" }
        record("linkclean: a signed link loses an id added to it and nothing else", tagged.query == signed, "\(tagged.query ?? "none")")

        for host in ["127.0.0.1:\(server.port)", "localhost:\(server.port)", "shop.test"] {
            let name = "local\(host.prefix(4).filter(\.isLetter))"
            let local = await visit(name) { _ in "http://\(host)/to\(name)?\(query)" }
            record("linkclean: a link to \(host.prefix { $0 != ":" }) is left alone", local.query == query, "\(local)")
        }
        let inward = await visit("local") { _ in "http://go.example/hoplocal?id=7" }
        record("linkclean: a redirect to an address on this Mac is left alone", inward.query == query, "\(inward)")
        func isLeftAlone(_ address: String) -> Bool {
            URLInput.leftAlone.contains { address.range(of: $0, options: .regularExpression) != nil }
        }
        let near = [
            "http://10.0.0.8/", "http://192.168.1.4:3000/", "http://172.16.0.1/", "http://172.29.3.1/", "http://172.31.0.1/",
            "http://169.254.7.7/", "http://nas.local/", "https://app.localhost:8443/", "http://[::1]:8080/", "http://[fd12:3456::1]/", "http://printer/",
        ]
        let far = [
            "http://10.example.com/", "http://172.15.0.1/", "http://172.32.0.1/", "http://192.169.1.1/", "http://110.0.0.1/", "https://notlocalhost.com/",
            "https://test.example.com/", "https://notdoubleclick.net/", "https://www.bing.com/search?q=1", "https://www.google.com/url?q=1",
            "https://shop.example/?u=http://localhost/", "https://shop.example/doubleclick.net/",
        ]
        record("linkclean: private addresses are left alone, and names that only look like one aren't",
            near.allSatisfy(isLeftAlone) && !far.contains(where: isLeftAlone), "\(near.filter { !isLeftAlone($0) }) \(far.filter(isLeftAlone))")

        // each address goes through a counter of its own, with a page of another site open
        let engine = CommandBarEngine(manager: manager)
        func enter(_ text: String) {
            guard let item = engine.items(input: text, scope: nil, textHits: [], suggestions: []).first else { return }
            engine.run(item, input: text, launch: .current)
        }
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        let routing = defaults.string(forKey: "externalLinkRouting")
        defaults.set(ExternalLinkRouting.scout.rawValue, forKey: "externalLinkRouting")
        defer { defaults.set(routing, forKey: "externalLinkRouting") }
        let bridge = AgentBridge.shared, enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let agent = agentConnect(task: nil)
        defer {
            agent.map { _ = close($0) }
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
        }
        let ways: [(name: String, open: (URL) async -> Void)] = [
            ("typed", { enter($0.absoluteString) }),
            ("pasted", { enter("  \($0.absoluteString)\n") }),
            ("pinned", { url in
                tab.pinnedURL = url
                manager.returnToPinnedURL(tab)
            }),
            ("extension", { tab.load($0, byExtension: true) }),
            ("agent", { url in
                guard let agent else { return }
                _ = await agentCall(agent, "open_tab", ["space": manager.currentSpace.id.uuidString, "url": url.absoluteString, "show": true])
            }),
            ("app", { AppDelegate.shared?.application(NSApp, open: [$0]) }),
        ]
        for way in ways {
            manager.selectedTabID = tab.id
            tab.load(URL(string: "http://news.example/open\(way.name)")!)
            await settle(.seconds(8)) { !tab.isLoading && tab.url?.path == "/open\(way.name)" }
            if way.name == "pinned" { manager.togglePin(tab) }
            await way.open(URL(string: "http://go.example/hop\(way.name)?\(query)")!)
            await settle(.seconds(10)) { server.heads.contains { $0.hasPrefix("GET /to\(way.name)") } }
            let heads = server.heads.filter { $0.hasPrefix("GET /hop\(way.name)") || $0.hasPrefix("GET /to\(way.name)") }
            record("linkclean: \(way.name): neither the counter nor the page behind it hears of the open page",
                heads.count == 2 && !heads.contains { $0.lowercased().contains("referer:") || $0.contains("news.example") }, "\(heads)")
            record("linkclean: \(way.name): both get a clean address",
                heads.count == 2 && heads.allSatisfy { $0.contains("?\(clean) ") }, "\(heads.compactMap { $0.components(separatedBy: "\r\n").first })")
            if way.name == "pinned" { manager.togglePin(tab) }
        }
        if let scout = await scoutArrival(after: known) { scout.performClose(nil) }

        tab.load(URL(string: "http://shop.example/opensame")!)
        await settle(.seconds(8)) { !tab.isLoading && tab.url?.path == "/opensame" }
        enter("http://shop.example/totypedsame?\(query)")
        await settle(.seconds(8)) { !tab.isLoading && tab.url?.path == "/totypedsame" }
        record("linkclean: an address typed over a page of the same site is cleaned", tab.url?.query() == clean, "\(tab.url?.absoluteString ?? "none")")

        enter("http://127.0.0.1:\(server.port)/totypedlocal?\(query)")
        await settle(.seconds(8)) { !tab.isLoading && tab.url?.path == "/totypedlocal" }
        record("linkclean: an address on this Mac is left as it was typed", tab.url?.query() == query, "\(tab.url?.absoluteString ?? "none")")

        ContentBlocker.shared.setBlocksAnything(false, on: "shop.example", ephemeral: false)
        let off = await visit("siteoff")
        record("linkclean: a site with blocking off gets the link as it was", off.query == query, "\(off)")
        ContentBlocker.shared.forgetSite("shop.example")
        defaults.set(false, forKey: LinkCleaner.enabledKey)
        let switched = await visit("switchoff")
        record("linkclean: the switch off leaves links alone", switched.query == query, "\(switched)")
        defaults.set(true, forKey: LinkCleaner.enabledKey)

        let secure = Process(), folder = FileManager.default.temporaryDirectory.appending(path: "linkclean-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            if secure.isRunning { secure.terminate() }
            tab.certificateTrust?.forget("shop.example")
            try? FileManager.default.removeItem(at: folder)
        }
        let port = 20000 + Int.random(in: 0..<20000)
        secure.executableURL = URL(filePath: "/bin/sh")
        secure.currentDirectoryURL = folder
        secure.arguments = ["-c", """
            /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=shop.example -keyout k.pem -out c.pem 2>/dev/null
            exec /usr/bin/openssl s_server -accept \(port) -key k.pem -cert c.pem -www >/dev/null 2>&1
            """]
        try? secure.run()
        try? await Task.sleep(for: .seconds(3))
        server.securePort = UInt16(port)
        /// clicks through to an https address and gives the page it was clicked on
        func clickSecure(_ address: String, on site: String = "news.example") async -> String {
            tab.load(URL(string: "http://\(site)/fromsecure")!)
            await settle(.seconds(15)) { !tab.isLoading && tab.certificateFailure == nil && tab.url?.host() == site && tab.webView.title == "/froms" }
            let page = tab.webView.url?.absoluteString ?? "none"
            _ = try? await tab.webView.evaluateJavaScript("go.href = '\(address)'; go.click(); 1")
            await settle(.seconds(10)) { !tab.isLoading && (tab.certificateFailure != nil || tab.webView.url?.scheme == "https") }
            return page
        }
        // WebKit opens these two only over https, so the address it was refused at stands for the visit
        for counter in ["www.google.com/aclk", "www.bing.com/aclick"] {
            let ad = "https://\(counter)?sa=L&\(signature)"
            let page = await clickSecure(ad)
            record("linkclean: \(counter) gets its signed link untouched", tab.certificateFailure != nil && tab.lastAttemptedURL?.absoluteString == ad,
                "from \(page), \(tab.lastAttemptedURL?.absoluteString ?? "none")")
        }
        let own = await clickSecure("https://shop.example/?\(query)", on: "shop.example")
        record("linkclean: a site's own https links are left alone", tab.certificateFailure != nil && tab.lastAttemptedURL?.query() == query,
            "from \(own), \(tab.lastAttemptedURL?.absoluteString ?? "none")")
        for round in 1...5 {
            let page = await clickSecure("https://shop.example/?\(query)")
            record("linkclean: a cleaned link's certificate is still checked", secure.isRunning && tab.certificateFailure != nil && tab.lastAttemptedURL?.query() == clean,
                "\(round), server up \(secure.isRunning), from \(page), \(String(describing: tab.certificateFailure)), \(tab.lastAttemptedURL?.absoluteString ?? "none")")
        }
        tab.accept(tab.refusedCertificate)
        await settle(.seconds(10)) { !tab.isLoading && tab.webView.url?.scheme == "https" }
        _ = await clickSecure("https://shop.example/?\(query)")
        let arrival = try? await tab.webView.evaluateJavaScript("location.href + ' ' + document.referrer") as? String
        record("linkclean: the site still sees where the visit is from", arrival == "https://shop.example/?\(clean) http://news.example/", arrival ?? "none")
        record("linkclean: a cleaned page keeps WebKit's bad-site check", tab.webView.configuration.preferences.isFraudulentWebsiteWarningEnabled)
    }
}
#endif
