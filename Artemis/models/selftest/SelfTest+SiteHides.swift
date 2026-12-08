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
    /// a site's own hides follow the frame's host, not the top page's. 127.0.0.1 and localhost stand in for two sites
    static func testSiteHides() async {
        let fixture = """
            127.0.0.1##.ip-ad
            localhost##.name-ad
            127.0.0.1,localhost##.both-ad
            a.test,b.test,c.test##.far-ad
            ##.any-ad
            @@||localhost^$generichide
            """
        let converted = FilterConverter.convert([fixture])
        let rules = (try? JSONSerialization.jsonObject(with: Data(converted.json.utf8)) as? [[String: Any]]) ?? []
        let siteHides = rules.filter {
            let selector = ($0["action"] as? [String: Any])?["selector"] as? String ?? ""
            return [".ip-ad", ".name-ad", ".both-ad"].contains { selector.contains($0) }
        }
        record(
            "sitehides: one-site and several-site hides merge into each site's rule on its own URL, with no top-page condition",
            siteHides.count == 2 && siteHides.allSatisfy {
                let trigger = $0["trigger"] as? [String: Any] ?? [:]
                return trigger["if-domain"] == nil && trigger["resource-type"] as? [String] == ["document"]
            },
            "\(siteHides.map { $0["trigger"] ?? "" })")
        let tight = FilterConverter.convert([fixture], ceiling: rules.count - 1)
        record(
            "sitehides: when splitting would pass the rule ceiling, several-site hides stay whole and no rule drops",
            tight.overCeilingCount == 0 && tight.json.contains(".far-ad") && tight.json.contains("if-domain"),
            "\(tight.ruleCount) rules, \(tight.overCeilingCount) over")

        let page = """
            <div class=ip-ad>x</div><div class=name-ad>x</div><div class=any-ad>x</div><div class=both-ad>x</div><script>
            const state = () => ["ip-ad", "name-ad", "any-ad", "both-ad"].map(c =>
              getComputedStyle(document.querySelector("." + c)).display === "none" ? "hidden" : "shown").join(",");
            if (top !== window) addEventListener("load", () => parent.postMessage(state(), "*"));
            else addEventListener("message", e => { window.framed = e.data; });
            </script>
            """
        guard
            let server = LiveLoopback(reply: { path, port in
                let frame = path.hasPrefix("/ip-frame") ? "127.0.0.1" : path.hasPrefix("/name-frame") ? "localhost" : nil
                let body = Data((page + (frame.map { "<iframe src=http://\($0):\(port)/page></iframe>" } ?? "")).utf8)
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            }),
            let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(
                forIdentifier: "artemis-selftest-sitehides", encodedContentRuleList: converted.json)
        else { return record("sitehides: the fixture list compiles and a loopback server starts", false) }
        defer { server.close() }
        let tab = BrowserTab()
        let controller = SharedWebContent.userContentController(for: Profile.defaultID)
        controller.add(list)
        func states(_ url: String) async -> (top: String, frame: String) {
            _ = await loadRemote(tab, url)
            var framed = ""
            for _ in 0..<30 where url.hasSuffix("-frame") && framed.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                framed = (try? await tab.webView.evaluateJavaScript("window.framed ?? ''")) as? String ?? ""
            }
            return ((try? await tab.webView.evaluateJavaScript("state()")) as? String ?? "?", framed)
        }
        let port = server.port
        let ip = await states("http://127.0.0.1:\(port)/page")
        let name = await states("http://localhost:\(port)/page")
        let sub = await states("http://www.localhost:\(port)/page")
        record(
            "sitehides: each site's hide lands on its own top page and subdomains, and $generichide spares its generic hides",
            ip.top == "hidden,shown,hidden,hidden" && name.top == "shown,hidden,shown,hidden"
                && sub.top == "shown,hidden,shown,hidden",
            "127.0.0.1 \(ip.top), localhost \(name.top), www.localhost \(sub.top)")
        let nameInIP = await states("http://127.0.0.1:\(port)/name-frame")
        let ipInName = await states("http://localhost:\(port)/ip-frame")
        record(
            "sitehides: a framed site gets its own hides and not the top page's, both ways",
            nameInIP.frame.hasPrefix("shown,hidden") && ipInName.frame.hasPrefix("hidden,shown")
                && nameInIP.frame.hasSuffix(",hidden") && ipInName.frame.hasSuffix(",hidden"),
            "localhost in 127.0.0.1 \(nameInIP.frame), 127.0.0.1 in localhost \(ipInName.frame)")
        controller.remove(list)
        try? await WKContentRuleListStore.default()?.removeContentRuleList(forIdentifier: "artemis-selftest-sitehides")
    }
}
#endif
