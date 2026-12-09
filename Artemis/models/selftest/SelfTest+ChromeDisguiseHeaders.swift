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
    /// a disguised page's own requests carry Chrome's headers, and its scripts see Chrome's surfaces
    static func testChromeDisguiseHeaders(manager: TabManager) async {
        guard let open = LiveLoopback(reply: { _, _ in
                Data("HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
            })
        else { return record("chrome disguise headers: a loopback server starts", false) }
        let page = Data((#"<html><body><img src="/pixel.png"><script>fetch("/fetched");"#
            + "window.cors = fetch('http://127.0.0.1:\(open.port)/cors').then((r) => r.text(), (e) => String(e));"
            + "</script></body></html>").utf8)
        let closedPort: UInt16 = {
            let closed = LiveLoopback(reply: { _, _ in Data() })
            defer { closed?.close() }
            return closed?.port ?? 9
        }()
        guard
            let server = LiveLoopback(reply: { path, _ in
                if path == "/hop" {
                    return Data("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(closedPort)/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                if path == "/nocontent" { return Data("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8) }
                if path.hasPrefix("/away?to=") {
                    let query = path.dropFirst("/away?to=".count).split(separator: "&q=")
                    return Data("HTTP/1.1 302 Found\r\nLocation: http://\(query[0])/?\(query[1])\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                if path == "/file" {
                    return Data(("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
                        + "Content-Disposition: attachment; filename=\"artemis-selftest-disguise.bin\"\r\n"
                        + "Content-Length: 1\r\nConnection: close\r\n\r\nx").utf8)
                }
                let body = path.hasPrefix("/?") || path == "/" ? page : Data()
                let type = body.isEmpty ? "text/plain" : "text/html"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                    + body
            })
        else { return record("chrome disguise headers: a loopback server starts", false) }
        guard let slow = LiveLoopback(reply: { _, _ in
                Thread.sleep(forTimeInterval: 3)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            })
        else { return record("chrome disguise headers: a loopback server starts", false) }
        guard let dropper = LiveLoopback(reply: { _, _ in
                Thread.sleep(forTimeInterval: 1)
                return Data()
            })
        else { return record("chrome disguise headers: a loopback server starts", false) }
        // incognito opt-ins never reach disk or sync
        let incognito = makeIncognito(from: manager)
        defer {
            ChromeDisguise.forgetEphemeral()
            for tab in incognito.currentSpace.tabs { incognito.close(tab) }
            server.close()
            open.close()
            slow.close()
            dropper.close()
        }
        guard let tab = incognito.currentSpace.tabs.first
        else { return record("chrome disguise headers: an incognito tab opens", false) }
        func head(_ path: String, in server: LiveLoopback) -> String {
            server.heads.last { $0.hasPrefix("GET \(path) ") }?.lowercased() ?? ""
        }
        func header(_ head: String, _ name: String) -> String? {
            head.split(separator: "\r\n").first { $0.hasPrefix(name.lowercased() + ":") }
                .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
        }
        let base = "http://127.0.0.1:\(server.port)"
        let hints = ChromeDisguise.clientHintBrands.lowercased()

        // the first disguised load in a new window must not race the rules joining its controller
        ChromeDisguise.set(true, for: "127.0.0.1", ephemeral: true)
        await loadRemote(tab, base + "/")
        record("chrome disguise headers: the header rules compile", await ChromeDisguise.headerRules.value != nil)
        await settle(.seconds(5)) {
            !head("/fetched", in: server).isEmpty && !head("/pixel.png", in: server).isEmpty && !head("/cors", in: open).isEmpty
        }
        let document = head("/", in: server), fetched = head("/fetched", in: server), image = head("/pixel.png", in: server)
        record("chrome disguise headers: the page, its fetch and its image send Chrome's Sec-CH-UA",
            [document, fetched, image].allSatisfy { header($0, "sec-ch-ua") == hints }
                && header(document, "sec-ch-ua-platform") == "\"macos\"" && header(document, "sec-ch-ua-mobile") == "?0",
            document)
        record("chrome disguise headers: navigation and image Accept are Chrome's",
            header(document, "accept")?.hasPrefix("text/html,application/xhtml+xml,application/xml;q=0.9,image/avif") == true
                && header(image, "accept") == "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
            (header(document, "accept") ?? "none") + " | " + (header(image, "accept") ?? "none"))
        let cors = (try? await tab.webView.callAsyncJavaScript("return await window.cors", contentWorld: .page)) as? String
        record("chrome disguise headers: a cross-origin fetch needs no preflight",
            cors == "ok" && !open.heads.contains { $0.hasPrefix("OPTIONS ") }
                && header(head("/cors", in: open), "sec-ch-ua") == hints,
            "\(cors ?? "nil") | " + (open.heads.first?.split(separator: "\r\n").first.map(String.init) ?? "no request"))
        let surfaces = (try? await tab.webView.callAsyncJavaScript("""
            const gl = document.createElement("canvas").getContext("webgl");
            const vendor = Object.getOwnPropertyDescriptor(Navigator.prototype, "vendor").get;
            const fake = window.chrome.app.getIsInstalled;
            const constructs = [fake, navigator.userAgentData.constructor]
              .some((f) => { try { new f(); return true; } catch { return false; } });
            const data = navigator.userAgentData;
            return [data.brands.map((b) => `"${b.brand}";v="${b.version}"`).join(", "),
              typeof fake, navigator.deviceMemory,
              Function.prototype.toString.call(vendor), gl ? gl.getParameter(37446) : "no webgl",
              String("prototype" in fake || constructs),
              String(data.getHighEntropyValues).includes("[native code]") && String(data.constructor).includes("[native code]"),
              Object.prototype.toString.call(data)].join("|");
            """, contentWorld: .page)) as? String ?? ""
        let parts = surfaces.split(separator: "|").map(String.init)
        #if arch(arm64)
            let gpu = "ANGLE (Apple, ANGLE Metal Renderer: Apple"
        #else
            let gpu = "ANGLE (Intel, ANGLE Metal Renderer: Intel"
        #endif
        record("chrome disguise headers: userAgentData brands match the Sec-CH-UA header",
            parts.first?.lowercased() == hints, surfaces)
        record("chrome disguise headers: window.chrome, deviceMemory, native-looking getters and ANGLE WebGL",
            parts.count == 8 && parts[1] == "function" && parts[2] == "8"
                && parts[3] == "function get vendor() {\n    [native code]\n}"
                && (parts[4].hasPrefix(gpu) || parts[4] == "no webgl")
                && parts[5] == "false" && parts[6] == "true" && parts[7] == "[object NavigatorUAData]",
            surfaces)

        ChromeDisguise.forgetEphemeral()
        tab.load(URL(string: base + "/?plain")!)
        await settle(.seconds(10)) { tab.webView.url?.query() == "plain" && !tab.webView.isLoading }
        let plain = head("/?plain", in: server)
        let bare = (try? await tab.webView.callAsyncJavaScript(
            "return [typeof window.chrome, String(navigator.deviceMemory)].join('|')", contentWorld: .page)) as? String ?? ""
        record("chrome disguise headers: turned off, no client hints and no window.chrome",
            !plain.isEmpty && header(plain, "sec-ch-ua") == nil && bare == "undefined|undefined", plain + bare)
        // a disguised load that never commits leaves the plain page's UA alone
        ChromeDisguise.set(true, for: "localhost", ephemeral: true)
        tab.load(URL(string: "http://localhost:\(server.port)/nocontent")!)
        await settle(.seconds(10)) { !head("/nocontent", in: server).isEmpty && !tab.webView.isLoading }
        await settle(.milliseconds(500)) { (tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a disguised load that never commits puts the UA back",
            !head("/nocontent", in: server).isEmpty && (tab.webView.customUserAgent ?? "").isEmpty,
            tab.webView.customUserAgent ?? "nil")

        // a slow load replaced before it commits: its cancel lands after the next decide
        func supersede(_ pending: String, with next: String) async -> String {
            tab.load(URL(string: pending)!)
            try? await Task.sleep(for: .milliseconds(500))
            await loadRemote(tab, next)
            try? await Task.sleep(for: .milliseconds(300))
            return (try? await tab.webView.callAsyncJavaScript(
                "return [typeof window.chrome, navigator.userAgent.includes('Chrome/')].join('|')",
                contentWorld: .page)) as? String ?? ""
        }
        ChromeDisguise.forgetEphemeral()
        ChromeDisguise.set(true, for: "127.0.0.1", ephemeral: true)
        await loadRemote(tab, base + "/?opted")
        let toPlain = await supersede("http://127.0.0.1:\(slow.port)/", with: "http://localhost:\(server.port)/?after")
        record("chrome disguise headers: an opted load replaced by a plain one leaves Safari's UA",
            toPlain == "undefined|false" && (tab.webView.customUserAgent ?? "").isEmpty, toPlain)
        let toOpted = await supersede("http://localhost:\(slow.port)/", with: base + "/?later")
        record("chrome disguise headers: a plain load replaced by an opted one keeps Chrome's UA",
            toOpted == "object|true" && header(head("/?later", in: server), "sec-ch-ua") == hints, toOpted)

        // an opted decide still waiting on its rules when a plain load replaces it
        var entered = 0
        var exited = false
        var release: CheckedContinuation<Void, Never>?
        ChromeDisguise.attachHold = {
            entered += 1
            await withCheckedContinuation { release = $0 }
            exited = true
        }
        tab.load(URL(string: base + "/?held")!)
        await settle { release != nil }
        await loadRemote(tab, "http://localhost:\(server.port)/?overtook")
        ChromeDisguise.attachHold = nil
        release?.resume()
        await settle { exited }
        // a stale write would land within a few main-actor hops; none should
        await settle(.milliseconds(400)) { !(tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a decide that waited never overwrites a newer one's UA",
            entered == 1 && tab.webView.url?.query() == "overtook" && head("/?held", in: server).isEmpty
                && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(entered) \(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")

        // a page that isn't http(s), reached from a disguised one
        await loadRemote(tab, base + "/?beforeblob")
        _ = try? await tab.webView.callAsyncJavaScript(
            "location.href = URL.createObjectURL(new Blob(['<p>blob</p>'], { type: 'text/html' }))", contentWorld: .page)
        var blob = ""
        await settle {
            blob = (try? await tab.webView.callAsyncJavaScript(
                "return location.protocol + '|' + navigator.userAgent.includes('Chrome/')", contentWorld: .page)) as? String ?? ""
            return blob.hasPrefix("blob:")
        }
        record("chrome disguise headers: a blob: page after a disguised one has Safari's UA",
            blob == "blob:|false" && (tab.webView.customUserAgent ?? "").isEmpty, blob)

        // a disguised load WebKit stops with no newer navigation
        await loadRemote(tab, "http://localhost:\(server.port)/?stopper")
        let asked = slow.heads.count
        tab.load(URL(string: "http://127.0.0.1:\(slow.port)/")!)
        await settle { slow.heads.count > asked }
        let started = tab.webView.customUserAgent ?? "nil"
        tab.webView.stopLoading()
        await settle { (tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a disguised load stopped in WebKit with no newer one puts the UA back",
            started == ChromeDisguise.userAgent && tab.webView.url?.query() == "stopper"
                && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")

        // a disguised load that redirects, then fails: the redirect's own decide must not strand the UA
        await loadRemote(tab, "http://localhost:\(server.port)/?beforehop")
        await loadRemote(tab, base + "/hop")
        await settle { (tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a disguised load that redirects and then fails puts the UA back",
            !head("/hop", in: server).isEmpty && tab.webView.url?.query() == "beforehop"
                && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")

        // the plain page cancels its own navigation to another app while a disguised load is out
        await loadRemote(tab, "http://localhost:\(server.port)/?beforessh")
        let dropped = dropper.heads.count
        tab.load(URL(string: "http://127.0.0.1:\(dropper.port)/")!)
        await settle { dropper.heads.count > dropped }
        _ = try? await tab.webView.callAsyncJavaScript("location.href = 'ssh://selftest.invalid'", contentWorld: .page)
        await settle(.seconds(10)) { !tab.webView.isLoading && (tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a cancelled decide leaves a disguised load's failure to put the UA back",
            tab.webView.url?.query() == "beforessh" && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")

        // the same cancel while the disguised load still waits on its rules: WebKit drops that load
        var held: [CheckedContinuation<Void, Never>] = []
        ChromeDisguise.attachHold = { await withCheckedContinuation { held.append($0) } }
        tab.load(URL(string: base + "/?waited")!)
        await settle(.seconds(10)) { !held.isEmpty }
        _ = try? await tab.webView.callAsyncJavaScript("location.href = 'ssh://selftest.invalid'", contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(300))
        ChromeDisguise.attachHold = nil
        held.forEach { $0.resume() }
        await settle(.seconds(10)) { tab.webView.url?.query() == "waited" && !tab.webView.isLoading }
        await settle(.milliseconds(400)) { !(tab.webView.customUserAgent ?? "").isEmpty }
        record("chrome disguise headers: a disguised load dropped while it waits on its rules leaves Safari's UA",
            tab.webView.url?.query() == "beforessh" && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(head("/?waited", in: server).isEmpty ? "dropped" : "loaded") "
                + "\(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")

        // a disguised navigation that becomes a download
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("artemis-disguise-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picked = UserDefaults.standard.string(forKey: DownloadManager.folderKey)
        UserDefaults.standard.set(folder.path, forKey: DownloadManager.folderKey)
        tab.load(URL(string: "http://localhost:\(server.port)/?beforefile")!)
        await settle(.seconds(10)) { tab.webView.url?.query() == "beforefile" && !tab.webView.isLoading }
        let earlier = Set(DownloadManager.shared.items.map(\.id))
        tab.load(URL(string: base + "/file")!)
        await settle(.seconds(10)) {
            DownloadManager.shared.items.contains { !earlier.contains($0.id) && $0.state != .downloading }
        }
        await settle { (tab.webView.customUserAgent ?? "").isEmpty }
        let downloads = DownloadManager.shared.items.filter { !earlier.contains($0.id) }
        record("chrome disguise headers: a disguised load that becomes a download puts the UA back",
            downloads.count == 1 && tab.webView.url?.query() == "beforefile" && (tab.webView.customUserAgent ?? "").isEmpty,
            "\(downloads.map { "\($0.state)" }) \(tab.webView.url?.absoluteString ?? "nil") \(tab.webView.customUserAgent ?? "nil")")
        downloads.forEach(DownloadManager.shared.remove)
        UserDefaults.standard.set(picked, forKey: DownloadManager.folderKey)
        try? FileManager.default.removeItem(at: folder)

        // a redirect between an opted host and a plain one, both ways
        func redirect(from: String, to: String, landing query: String) async -> (head: String, page: String) {
            tab.load(URL(string: from + "/away?to=" + to.replacingOccurrences(of: "http://", with: "") + "&q=" + query)!)
            await settle(.seconds(10)) { tab.webView.url?.query() == query && !tab.webView.isLoading }
            let page = (try? await tab.webView.callAsyncJavaScript(
                "return [typeof window.chrome, navigator.userAgent.includes('Chrome/')].join('|')", contentWorld: .page)) as? String ?? ""
            return (head("/?" + query, in: server), page)
        }
        let plainHost = "http://localhost:\(server.port)"
        let onto = await redirect(from: plainHost, to: base, landing: "landedon")
        record("chrome disguise headers: a redirect onto an opted host sends Sec-CH-UA and lands disguised",
            header(onto.head, "sec-ch-ua") == hints && onto.page == "object|true", onto.page + " " + onto.head)
        let off = await redirect(from: base, to: plainHost, landing: "landedoff")
        record("chrome disguise headers: a redirect off an opted host stays disguised, headers and page",
            header(off.head, "sec-ch-ua") == hints && header(off.head, "user-agent") == ChromeDisguise.userAgent.lowercased()
                && off.page == "object|true",
            off.page + " " + off.head)
        tab.stopLoading()
        record("chrome disguise headers: and a restore there keeps the page's Chrome UA",
            tab.webView.customUserAgent == ChromeDisguise.userAgent, tab.webView.customUserAgent ?? "nil")
    }
}
#endif
