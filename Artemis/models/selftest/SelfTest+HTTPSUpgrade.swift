// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an http address on the open web loads over https when the site has it, and falls back when it
    /// doesn't; a local one is left as asked
    static func testHTTPSUpgrade(manager: TabManager) async {
        func committed(_ address: String) async -> String {
            let tab = manager.newTab(url: URL(string: address)!, select: false)
            defer { manager.close(tab) }
            await settle(.seconds(20)) { tab.url != nil && !tab.isLoading }
            return tab.url?.absoluteString ?? "nothing (\(tab.loadError ?? "no error"))"
        }
        let upgraded = await committed("http://example.com/")
        record("https: an http link to a site with https loads over https", upgraded.hasPrefix("https://example.com"), upgraded)
        let fallback = await committed("http://neverssl.com/")
        // neverssl answers on a random subdomain of itself
        let fell = URL(string: fallback).map { $0.scheme == "http" && ($0.host ?? "").hasSuffix("neverssl.com") } ?? false
        record("https: a site without https still loads over http", fell, fallback)

        if let server = LiveLoopback(reply: { _, _ in
            let text = "<title>local</title>"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)".utf8)
        }) {
            defer { server.close() }
            let local = await committed("http://127.0.0.1:\(server.port)/")
            record(
                "https: a local address loads over http, never tried over https first",
                local.hasPrefix("http://127.0.0.1") && server.heads.count == 1, "\(local) after \(server.heads.count) requests")
        } else {
            record("https: a loopback server starts", false)
        }
    }
}
#endif
