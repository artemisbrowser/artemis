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
    static func testReader() async {
        let tab = BrowserTab()
        func extract(_ html: String) async -> ReaderMode.Article? {
            await load(tab, html: html)
            return await ReaderMode.extract(from: tab.webView, url: URL(string: "https://example.com/a")!)
        }
        let copy = String(repeating: "Real sentence of body copy, with a comma. ", count: 30)
        let extracted = await extract(
            """
            <html><head><title>A Longer Headline About Things - Site</title><meta name="author" content="Ann Writer"></head><body>
            <nav><a href="/">Home</a> <a href="/news">News</a></nav>
            <article><h1>A Longer Headline About Things</h1>
            <p>\(copy)</p>
            <p>\(String(repeating: "More body copy that matters. ", count: 20))</p>
            </article><footer>footer junk</footer></body></html>
            """)
        record("reader: finds a title", extracted?.title == "A Longer Headline About Things", extracted?.title ?? "nil")
        record("reader: finds the byline", extracted?.byline == "Ann Writer", extracted?.byline ?? "nil")
        record("reader: keeps the body copy", extracted?.html.contains("Real sentence of body copy") == true)
        record("reader: strips chrome", extracted.map { !$0.html.contains("footer junk") && !$0.html.contains("News") } == true)

        let code = await extract("<html><body><article><p>\(copy)</p><pre>    a\n\n    b</pre></article></body></html>")
        record(
            "reader: a code block keeps its blank lines and indentation",
            code?.html.contains("<pre>    a\n\n    b</pre>") == true, code?.html.suffix(40).description ?? "nil")
        let folded = await extract(
            "<html><body><article><p>\(copy)</p><section hidden=\"until-found\"><p>\(copy) A folded section.</p></section></article></body></html>")
        record("reader: keeps sections folded until found", folded?.html.contains("A folded section.") == true, folded.map { "\($0.wordCount) words" } ?? "nil")
        let short = await extract("<html><body><article><p>Too short to be an article, only a line.</p></article></body></html>")
        record("reader: a page under 120 words is no article", short == nil)

        let base = URL(string: "https://example.com/a")!
        let hostile = ReaderMode.sanitize(
            """
            <p><a href=" javascript:x()">a</a><a href="java&#9;script:x()">b</a><a href="&#106;avascript:x()">c</a>\
            <a href="JaVaScRiPt:x()">d</a><a href="data:text/html,<script>x()</script>">e</a><a href="/next?a=1&amp;b=2">f</a>\
            <a href="mailto:a@example.com">g</a><img src="vbscript:x()" alt="ok"><img src="pic.png"></p><script src=//evil.example/x.js
            """, base: base)
        let urls = (try? NSRegularExpression(pattern: "(?:href|src)=\"([^\"]*)\""))?
            .matches(in: hostile, range: NSRange(hostile.startIndex..., in: hostile))
            .compactMap { Range($0.range(at: 1), in: hostile).map { String(hostile[$0]) } } ?? []
        record(
            "reader: a link or image keeps only an absolute http, https or mailto address",
            urls.count >= 3 && urls.allSatisfy { $0.hasPrefix("https://") || $0.hasPrefix("http://") || $0.hasPrefix("mailto:") }
                && urls.contains("https://example.com/next?a=1&amp;b=2") && urls.contains("https://example.com/pic.png")
                && urls.contains("mailto:a@example.com") && !hostile.contains("<script"),
            hostile)
        let armed = ReaderMode.Article(
            title: "calm",
            html: """
                <script>document.title = 'pwned'</script><a id="go" href="javascript:document.title='pwned'">x</a>\
                <p onclick="document.title='pwned'" id="tap">y</p>
                """, url: base, wordCount: 1)
        await load(tab, html: ReaderMode.page(for: armed))
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('go').click(); document.getElementById('tap').click()")
        try? await Task.sleep(for: .milliseconds(300))
        let title = (try? await tab.webView.evaluateJavaScript("document.title")) as? String
        record("reader: the reading view runs no script, even one its cleaner missed", title == "calm", title ?? "nil")
    }

    /// sRGB colours sampled from a page snapshot
    private enum Swatch {
        typealias RGB = (r: Double, g: Double, b: Double)
        static func channels(_ css: String?) -> RGB? {
            let n = (css ?? "").split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
            return n.count >= 3 ? (n[0] / 255, n[1] / 255, n[2] / 255) : nil
        }
        static func near(_ a: RGB?, _ b: RGB?, _ by: Double) -> Bool {
            guard let a, let b else { return false }
            return abs(a.r - b.r) < by && abs(a.g - b.g) < by && abs(a.b - b.b) < by
        }
        static func text(_ c: RGB?) -> String { c.map { String(format: "%.2f %.2f %.2f", $0.r, $0.g, $0.b) } ?? "nil" }
        /// `points` in the web view's coordinates
        static func sample(_ webView: WKWebView, at points: [String: CGPoint]) async -> [String: RGB] {
            let image = try? await webView.takeSnapshot(configuration: nil)
            guard let bitmap = image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:))
            else { return [:] }
            let scale = Double(bitmap.pixelsWide) / max(webView.bounds.width, 1)
            return points.compactMapValues { p in
                bitmap.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.usingColorSpace(.sRGB).map { ($0.redComponent, $0.greenComponent, $0.blueComponent) }
            }
        }
    }

    /// a lazy image an absolute wrapper sizes, a srcset image and a background tile, sampled from a page
    /// snapshot against the plain page: shown, Dark turns them back, Colour multiplies the page by the colour
    static func testBoostMedia(manager: TabManager, host: String) async {
        let context = CGContext(
            data: nil, width: 60, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 60, height: 30))
        guard let red = context?.makeImage(), let png = NSBitmapImageRep(cgImage: red).representation(using: .png, properties: [:]),
            let server = serveFiles(
                Dictionary(uniqueKeysWithValues: ["/s.png", "/l.png", "/x.png", "/t.png"].map { ($0, png) }).merging([
                    "/f.html": Data(#"<html><body style="margin:0"><img src="/s.png" style="display:block;width:100%;height:100vh"></body></html>"#.utf8)
                ]) { $1 })
        else { return record("boosts: the media fixture's server starts", false) }
        defer { close(server.socket) }
        let o = "http://127.0.0.1:\(server.port)"
        let page = """
            <html><body style="margin:0;background:#fff"><div style="width:240px">
            <span style="display:block;position:relative;height:60px"><picture><source srcset="\(o)/s.png">
            <img id=lazy loading=lazy src="\(o)/l.png" style="position:absolute;inset:0;width:100%;height:100%"></picture></span>
            <img id=srcset loading=lazy srcset="\(o)/x.png 1x" width=240 height=60 style="display:block">
            <div id=tile style="height:60px;background-image:url(\(o)/t.png);background-size:cover"></div>
            <iframe id=frame src="\(o)/f.html" style="display:block;border:0;width:240px;height:60px"></iframe>
            <div id=paper style="height:40px"></div><div id=ref style="height:30px;background:#3399ff"></div>
            <div id=host style="height:30px"></div><p style="margin:0;color:#202124">ink <a id=link href="#" style="color:#d93025">link</a></p></div>
            <style>::backdrop { background: none }</style>
            <dialog id=modal style="position:fixed;inset:auto 0 0 auto;margin:0;padding:0;border:0;width:40px;height:40px;background:#fff"></dialog>
            <script>modal.showModal(); modal.blur()
            host.attachShadow({ mode: "open" }).innerHTML = '<div style="height:30px;background:#fff"></div>'
            setTimeout(() => document.body.firstElementChild.insertAdjacentHTML("beforeend", '<div id=late style="height:30px;background:#fff"></div>'), 50)
            </script></body></html>
            """
        let ids = ["lazy", "srcset", "tile", "frame", "paper", "ref", "modal", "host", "late"]
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        typealias RGB = Swatch.RGB
        let (channels, near, text) = (Swatch.channels, Swatch.near, Swatch.text)
        func shot() async -> (laid: String, at: [String: RGB], ink: [String]) {
            tab.webView.loadHTMLString(page, baseURL: URL(string: "http://\(host)/media"))
            await settle(.seconds(8)) { tab.url?.path() == "/media" && !tab.webView.isLoading }
            let js = """
                (async () => { await Promise.all([...document.images].map(i => i.decode().catch(() => {})));
                return \(ids).map(id => { const e = document.getElementById(id), r = e.getBoundingClientRect();
                  return [id, e.tagName === 'IMG' ? e.naturalWidth : 1, r.x + r.width / 2, r.y + r.height / 2, r.width * r.height].join(',') }) })()
                """
            await settle(.seconds(5)) {
                ((try? await tab.webView.callAsyncJavaScript("return await \(js)", contentWorld: .page)) as? [String])?.count == ids.count
            }
            try? await Task.sleep(for: .milliseconds(600))
            let rows = (try? await tab.webView.callAsyncJavaScript("return await \(js)", contentWorld: .page)) as? [String] ?? []
            var points: [String: CGPoint] = [:]
            var laid: [String] = []
            for row in rows {
                let f = row.split(separator: ",").map(String.init)
                guard f.count == 5, let x = Double(f[2]), let y = Double(f[3]) else { continue }
                if f[1] == "0" || Double(f[4]) == 0 { laid.append(f[0]) }
                points[f[0]] = CGPoint(x: x, y: y)
            }
            let at = await Swatch.sample(tab.webView, at: points)
            let ink = (try? await tab.webView.callAsyncJavaScript(
                "return [link, link.parentElement].map(e => getComputedStyle(e).color)", contentWorld: .page)) as? [String] ?? []
            let first = (try? await tab.webView.callAsyncJavaScript(
                "return window.__artemisRecolour?.firstBg ?? ''", contentWorld: BoostInjection.world)) as? String ?? ""
            return (rows.count == ids.count ? laid.joined(separator: " ") : "unread", at, ink + [first])
        }
        func styled(_ site: String, _ style: BoostStyle) -> Boost {
            var boost = Boost(host: site)
            boost.style = style
            return boost
        }
        let all = Boost.everySite
        let dark = BoostStyle(dark: true)
        let colour = BoostStyle(tintColour: "#3399ff", tintAmount: 1)
        let both = BoostStyle(tintColour: "#3399ff", dark: true)
        let bright = BoostStyle(brightness: 1.2)
        BoostStore.shared.boosts.filter { $0.host == host || $0.host == all }.forEach(BoostStore.shared.remove)
        let plain = await shot()
        var shots: [String: (laid: String, at: [String: RGB], ink: [String])] = ["plain": plain]
        for (mode, boosts) in [
            ("site dark", [styled(host, dark)]), ("every dark", [styled(all, dark)]),
            ("every and site dark", [styled(all, dark), styled(host, dark)]),
            ("site brighter", [styled(host, bright)]), ("every dark, site brighter", [styled(all, dark), styled(host, bright)]),
            ("site colour", [styled(host, colour)]), ("every colour", [styled(all, colour)]),
            ("site both", [styled(host, both)]), ("every both", [styled(all, both)]),
        ] {
            boosts.forEach { BoostStore.shared.put($0, unsaved: false) }
            shots[mode] = await shot()
            boosts.forEach(BoostStore.shared.remove)
        }
        let media = ["lazy", "srcset", "tile", "frame"]
        UserDefaults.standard.set(BoostInjection.Dark.recolour.rawValue, forKey: BoostInjection.darkKey)
        let recoloured = [
            ("recolour site dark", [styled(host, dark)]), ("recolour every dark", [styled(all, dark)]),
            ("recolour every and site dark", [styled(all, dark), styled(host, dark)]),
        ]
        for (mode, boosts) in recoloured {
            boosts.forEach { BoostStore.shared.put($0, unsaved: false) }
            shots[mode] = await shot()
            boosts.forEach(BoostStore.shared.remove)
        }
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        let surfaces = ["paper", "modal", "host", "late"]
        let rewritten = recoloured.map(\.0).map { mode in
            let got = shots[mode] ?? ("", [:], [])
            let exact = media.allSatisfy { near(got.at[$0], plain.at[$0], 0.01) }
            let dim = surfaces.allSatisfy { id in got.at[id].map { max($0.r, $0.g, $0.b) < 0.25 } == true }
            let link = got.ink.first.flatMap(channels)
            let red = link.map { $0.r > 0.6 && $0.r - max($0.g, $0.b) > 0.3 } == true
            let light = got.ink.dropFirst().first.flatMap(channels).map { min($0.r, $0.g, $0.b) > 0.6 } == true
            let first = got.ink.last.map { $0 == "canvas dark" || channels($0).map { max($0.r, $0.g, $0.b) < 0.25 } == true } == true
            return (
                exact && dim && red && light && first,
                "\(mode): " + (media + surfaces).map { "\($0) \(text(got.at[$0]))" }.joined(separator: " ")
                    + " link \(got.ink.first ?? "nil") ink \(got.ink.dropFirst().first ?? "nil") first frame \(got.ink.last ?? "nil")"
            )
        }
        record(
            "boosts: Dark by recolouring shows every image exactly as with Dark off, darkens the page, a modal, a shadow tree and late content from its first frame, lightens dark text and keeps a red link red",
            rewritten.allSatisfy(\.0), "plain: " + media.map { "\($0) \(text(plain.at[$0]))" }.joined(separator: " ") + " | "
                + rewritten.map(\.1).joined(separator: " | "))
        let unsized = shots.filter { !$0.value.laid.isEmpty }.mapValues(\.laid)
        record(
            "boosts: a lazy image its wrapper sizes, a srcset image, a background tile and a frame load and keep their size in every mode",
            unsized.isEmpty, "\(unsized)")
        func darkened(_ mode: String, like base: String = "plain", within: Double = 0.1) -> (Bool, String) {
            let got = shots[mode]?.at ?? [:]
            let same = media.allSatisfy { near(got[$0], shots[base]?.at[$0], within) }
            let black = ["paper", "modal"].allSatisfy { near(got[$0], (0, 0, 0), 0.1) }
            return (same && black, "\(mode): " + (media + ["paper", "modal"]).map { "\($0) \(text(got[$0]))" }.joined(separator: " ")
                + " vs \(base) \(text(shots[base]?.at["lazy"]))")
        }
        let darks = [darkened("site dark"), darkened("every dark"), darkened("every and site dark")]
        record(
            "boosts: Dark from a site's Boost, the every-site Boost or both turns the page and a modal dark and shows every image as with Dark off",
            darks.allSatisfy(\.0), "plain: " + media.map { "\($0) \(text(plain.at[$0]))" }.joined(separator: " ") + " | "
                + darks.map(\.1).joined(separator: " | "))
        // brightening after Dark's filter scales its round-trip error on a saturated image
        let mixed = darkened("every dark, site brighter", like: "site brighter", within: 0.15)
        record("boosts: every-site Dark under a site's Boost that only brightens still darkens the page and shows its images", mixed.0, mixed.1)
        for scope in ["site", "every"] {
            let got = shots["\(scope) colour"]?.at ?? [:]
            let tinted = media.allSatisfy { id in
                guard let p = plain.at[id], let c = got["paper"] else { return false }
                return near(got[id], (p.r * c.r, p.g * c.g, p.b * c.b), 0.12)
            }
            record(
                "boosts: Colour at full strength (\(scope)) turns white into exactly the picked colour, and lays it over images alike",
                near(got["paper"], plain.at["ref"], 0.04) && tinted,
                "paper \(text(got["paper"])) vs \(text(plain.at["ref"])); " + media.map { "\($0) \(text(got[$0]))" }.joined(separator: "; "))
            let dim = shots["\(scope) both"]?.at ?? [:]
            record(
                "boosts: Dark with Colour (\(scope)) gives a dark page tinted the picked colour, its images showing",
                dim["paper"].map { $0.b > $0.r + 0.05 && $0.b < 0.5 } == true && media.allSatisfy { dim[$0].map { $0.r > $0.b } == true },
                "paper \(text(dim["paper"])); " + media.map { "\($0) \(text(dim[$0]))" }.joined(separator: "; "))
        }
        manager.close(tab)
    }

    /// Dark by recolouring toggles on an open page, lightens glyphs, keeps state colours and a page's own dark scheme,
    /// and keeps up with a large page and a feed
    static func testBoostRecolour(manager: TabManager, host: String) async {
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        UserDefaults.standard.set(BoostInjection.Dark.recolour.rawValue, forKey: BoostInjection.darkKey)
        var boost = Boost(host: host)
        boost.style = BoostStyle(dark: true)
        func open(_ html: String, _ path: String, until done: String? = nil) async -> Any? {
            tab.webView.loadHTMLString(html, baseURL: URL(string: "http://\(host)/\(path)"))
            await settle(.seconds(20)) {
                tab.url?.path() == "/\(path)" && !tab.webView.isLoading && (done == nil || tab.webView.title == done)
            }
            try? await Task.sleep(for: .milliseconds(300))
            return try? await tab.webView.callAsyncJavaScript("return window.__artemisRecolour", contentWorld: BoostInjection.world)
        }
        func page(_ js: String) async -> [String] {
            (try? await tab.webView.callAsyncJavaScript(js, contentWorld: .page)) as? [String] ?? []
        }
        let (channels, near, text) = (Swatch.channels, Swatch.near, Swatch.text)

        _ = await open("<html><body style=\"background:#fff;color:#202124\"><p id=mark>mark</p><script>window.loaded = 1</script></body></html>", "live")
        let colours = "return [getComputedStyle(document.body).backgroundColor, getComputedStyle(mark).color, String(window.loaded)]"
        let before = await page(colours)
        BoostStore.shared.put(boost, unsaved: false)
        try? await Task.sleep(for: .milliseconds(400))
        let on = await page(colours)
        BoostStore.shared.remove(boost)
        try? await Task.sleep(for: .milliseconds(400))
        let off = await page(colours + ".concat(String(document.querySelectorAll('[artemis-dk]').length))")
        record(
            "boosts: turning Dark by recolouring on and off changes an open page at once, without reloading it",
            channels(on.first).map { max($0.r, $0.g, $0.b) < 0.25 } == true && channels(on.dropFirst().first).map { $0.r > 0.6 } == true
                && on.dropFirst(2).first == "1" && off == before + ["0"],
            "before \(before) on \(on) off \(off)")

        func pixels(_ ids: [String]) async -> [String: Swatch.RGB] {
            let rows = await page(
                "return \(ids).map(id => { const r = document.getElementById(id).getBoundingClientRect(); return [id, r.x + r.width / 2, r.y + r.height / 2].join(',') })")
            var points: [String: CGPoint] = [:]
            for row in rows {
                let f = row.split(separator: ",").map(String.init)
                if f.count == 3, let x = Double(f[1]), let y = Double(f[2]) { points[f[0]] = CGPoint(x: x, y: y) }
            }
            return await Swatch.sample(tab.webView, at: points)
        }
        let photo = CGContext(
            data: nil, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        photo?.setFillColor(CGColor(srgbRed: 0.19, green: 0.19, blue: 0.19, alpha: 1))
        photo?.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        let png = photo?.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } ?? Data()
        func glyph(_ fill: String) -> String {
            "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='24' height='24'%3E%3Crect x='4' y='4' width='16' height='16' fill='%23\(fill)'/%3E%3C/svg%3E"
        }
        let logo = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='48' height='24'%3E%3Crect x='2' y='4' width='20' height='16' fill='%23202124'/%3E%3Crect x='28' y='4' width='16' height='16' fill='%23d93025'/%3E%3C/svg%3E"
        let icons = """
            <html><body style="margin:0;background:#fff"><img id=dark src="\(glyph("202124"))" width=24 height=24 style="display:block">
            <img id=red src="\(glyph("d93025"))" width=24 height=24 style="display:block">
            <img id=photo src="data:image/png;base64,\(png.base64EncodedString())" width=48 height=48 style="display:block">
            <span id=mask style="display:block;width:24px;height:24px;background-color:#202124;-webkit-mask-image:url(&quot;\(glyph("000"))&quot;);mask-image:url(&quot;\(glyph("000"))&quot;)"></span>
            <span id=tile style="display:block;width:24px;height:24px;background-image:url(&quot;\(glyph("202124"))&quot;)"></span>
            <img id=logo src="\(logo)" style="position:absolute;left:100px;top:0"><i id=logoInk style="position:absolute;left:112px;top:12px"></i>
            <i id=logoMark style="position:absolute;left:136px;top:12px"></i>
            <div id=pattern style="position:absolute;left:300px;top:0;width:492px;height:300px;background-color:#202124;-webkit-mask-image:url(&quot;\(glyph("000"))&quot;);mask-image:url(&quot;\(glyph("000"))&quot;)"></div></body></html>
            """
        let glyphIDs = ["dark", "red", "photo", "mask", "tile", "logoInk", "logoMark", "pattern"]
        _ = await open(icons, "icons")
        let plainIcons = await pixels(glyphIDs)
        BoostStore.shared.put(boost, unsaved: false)
        _ = await open(icons, "icons")
        try? await Task.sleep(for: .milliseconds(700))
        let darkIcons = await pixels(glyphIDs)
        let same = { (id: String) in near(darkIcons[id], plainIcons[id], 0.01) }
        let lit = ["dark", "mask", "tile", "logoInk"].allSatisfy { id in darkIcons[id].map { min($0.r, $0.g, $0.b) > 0.6 } == true }
        let logoSize = await page("return [String(logo.getBoundingClientRect().width)]")
        record(
            "boosts: Dark by recolouring lightens a small dark grey glyph, as an image, a mask, a background or a logo's lettering, keeps a large masked pattern dark, and leaves coloured icons, a logo's colour and a photo exactly as they are",
            lit && same("red") && same("photo") && same("logoMark") && logoSize == ["48"] && darkIcons["pattern"].map { max($0.r, $0.g, $0.b) < 0.4 } == true,
            glyphIDs.map { "\($0) \(text(plainIcons[$0])) → \(text(darkIcons[$0]))" }.joined(separator: "; ") + "; logo width \(logoSize)")

        _ = await open(
            "<html><head><style>#state { background: #e8eaed; color: #202124; border: 0; outline: none; transition: background-color .2s }"
                + " #state:focus { background: #fbbc04 } .tag { display: inline-block; width: 20px; height: 20px; background: #ddd }"
                + " .card:focus-within .tag { background: #34a853 }</style></head><body style=\"background:#fff\">"
                + "<div class=card><button id=state>state</button><span class=tag id=tag></span></div></body></html>", "state")
        let state = "return [state, tag].map(e => getComputedStyle(e).backgroundColor)"
        let rest = await page(state)
        _ = await page("state.focus(); return []")
        try? await Task.sleep(for: .milliseconds(500))
        let focused = await page(state)
        _ = await page("state.blur(); return []")
        try? await Task.sleep(for: .milliseconds(500))
        let left = await page(state)
        let amber = channels(focused.first).map { $0.r > $0.b + 0.1 && max($0.r, $0.g, $0.b) < 0.5 } == true
        let green = channels(focused.dropFirst().first).map { $0.g > $0.r + 0.05 && $0.g > $0.b && max($0.r, $0.g, $0.b) < 0.5 } == true
        record(
            "boosts: Dark by recolouring keeps a site's focus colours, on the focused element and on what its focus-within rule selects, and returns them on blur",
            rest.count == 2 && rest.allSatisfy { channels($0).map { max($0.r, $0.g, $0.b) < 0.3 } == true } && amber && green && left == rest,
            "rest \(rest) focused \(focused) blurred \(left)")

        let cards = (0..<2000).map {
            "<article style=\"border:1px solid #ddd;background:#fafafa;margin:8px;padding:8px\"><header style=\"color:#333\"><b>Name \($0)</b> "
                + "<span style=\"color:#666\">2h</span></header><p style=\"color:#111\">Post <a href=\"#\" style=\"color:#1a0dab\">link</a></p>"
                + "<div style=\"background:#eee;height:20px\"></div><footer><button style=\"background:#fff\">Like</button><button>Share</button></footer></article>"
        }.joined()
        let large = await open("<html><body style=\"margin:0;background:#fff;font:14px sans-serif\">\(cards)</body></html>", "large") as? [String: Any] ?? [:]
        try? await Task.sleep(for: .milliseconds(1500))
        let settled = (try? await tab.webView.callAsyncJavaScript("return window.__artemisRecolour", contentWorld: BoostInjection.world))
            as? [String: Any] ?? large
        let lightCards = (try? await tab.webView.callAsyncJavaScript(
            "return [...document.querySelectorAll('article')].filter(e => !/^rgb\\(([0-9]|[1-9][0-9]),/.test(getComputedStyle(e).backgroundColor)).length",
            contentWorld: .page)) as? Int
        func m(_ key: String) -> Double { (settled[key] as? NSNumber)?.doubleValue ?? 0 }
        let firstBg = settled["firstBg"] as? String ?? ""
        record(
            "boosts: Dark by recolouring paints a 20,000-element page dark from its first frame in batches under 50 ms",
            lightCards == 0 && m("maxBatchMs") < 50 && channels(firstBg).map { max($0.r, $0.g, $0.b) < 0.25 } == true && m("elements") >= 20_000,
            String(
                format: "%@ left light; first frame %@ at %.0f ms; %.0f elements in %.0f batches, %.1f ms total, longest %.1f ms",
                lightCards.map(String.init) ?? "nil", firstBg, m("firstFrame"), m("elements"), m("batches"), m("batchMs"), m("maxBatchMs")))
        _ = await open(
            "<html><head><style>body { background: #fff; color: #111 } @media (prefers-color-scheme: dark) "
                + "{ body { background: rgb(20, 30, 40); color: rgb(230, 230, 230) } }</style></head><body><p id=own>own</p></body></html>",
            "scheme")
        let own = (try? await tab.webView.callAsyncJavaScript(
            "return [document.body, own].map(e => getComputedStyle(e)).flatMap(s => [s.backgroundColor, s.color])", contentWorld: .page))
            as? [String] ?? []
        record(
            "boosts: Dark by recolouring shows a page's own dark scheme as the page draws it",
            own == ["rgb(20, 30, 40)", "rgb(230, 230, 230)", "rgba(0, 0, 0, 0)", "rgb(230, 230, 230)"], "\(own)")
        let feed = """
            <html><body style="margin:0;background:#fff;font:14px sans-serif"><main id=feed></main><script>
            let n = 0
            const card = i => `<article style="border:1px solid #ddd;background:#fafafa;margin:8px;padding:8px"><header style="color:#333">
              <b>Name ${i}</b> <span style="color:#666">2h</span></header><p style="color:#111">Post ${i} <a href="#" style="color:#1a0dab">link</a></p>
              <div style="background:#eee;height:20px"></div><footer><button style="background:#fff;border:1px solid #ccc">Like</button>
              <button>Share</button></footer></article>`
            const t = setInterval(() => {
              feed.insertAdjacentHTML("beforeend", Array.from({ length: 50 }, () => card(n++)).join(""))
              if (n >= 1000) { clearInterval(t); setTimeout(() => document.title = "fed", 200) }
            }, 30)
            </script></body></html>
            """
        let stats = await open(feed, "feed", until: "fed") as? [String: Any] ?? [:]
        let light = (try? await tab.webView.callAsyncJavaScript(
            "return [...document.querySelectorAll('article, p')].filter(e => { const s = getComputedStyle(e)"
                + "; return e.tagName === 'P' ? !/^rgb\\((2[0-9]{2}|1[6-9][0-9])/.test(s.color) : !/^rgb\\(([0-9]|[1-9][0-9]),/.test(s.backgroundColor) }).length",
            contentWorld: .page)) as? Int
        func n(_ key: String) -> Double { (stats[key] as? NSNumber)?.doubleValue ?? 0 }
        record(
            "boosts: Dark by recolouring darkens every card of a feed that grows 50 cards at a time",
            light == 0 && n("elements") >= 10_000,
            String(
                format: "%@ left light; %.0f elements in %.0f batches, %.1f ms total, %.2f µs per element, longest %.1f ms, %.0f rules",
                light.map(String.init) ?? "nil", n("elements"), n("batches"), n("batchMs"), n("batchMs") * 1000 / max(n("elements"), 1),
                n("maxBatchMs"), n("rules")))

        let picture = "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='300' height='150'><rect width='300' height='150' fill='%23f4f4f4'/></svg>"
        _ = await open(
            """
            <html><head><style>
            :root { --ground: #fff } :root.alt { --ground: #ffd } #ground { background: var(--ground); height: 20px }
            ::selection { background: #b4d5fe; color: #111 } input::placeholder { color: #333 } li::marker { color: #222 }
            dialog::backdrop { background: rgba(255, 255, 255, 0.8) } a.seen:visited { color: #2a2a2a }
            #scroller::-webkit-scrollbar { width: 12px } #scroller::-webkit-scrollbar-thumb { background: #c1c1c1 }
            #scroller::-webkit-scrollbar-track { background: #f1f1f1 } .light { color-scheme: light } #caret { caret-color: #111 }
            </style></head><body style="background:#fff;color:#111;margin:0">
            <p id=picked>picked text picked text</p><input id=field placeholder=type> <textarea id=caret></textarea>
            <ul><li id=item>item</li></ul><div class=light id=lightbox><input type=checkbox></div>
            <div id=scroller style="height:40px;overflow:scroll"><div style="height:200px"></div></div>
            <svg width=200 height=60><symbol id=sym viewBox="0 0 10 10"><path id=symbolPath fill="#222" d="M0 0h10v10H0z"/></symbol>
            <rect id=filled width=60 height=60 fill="#111"/><use id=used href="#sym" x=100 width=60 height=60/></svg>
            <div id=ground></div>
            <div style="position:relative;width:400px;height:200px"><canvas id=paint width=400 height=200 style="position:absolute;left:0;top:0"></canvas>
            <p id=onCanvas style="position:absolute;left:20px;top:20px;margin:0;color:#222">on canvas</p></div>
            <div style="position:relative;width:300px;height:150px"><img id=shot src="\(picture)" width=300 height=150>
            <p id=onPhoto style="position:absolute;left:20px;top:20px;margin:0;color:#222">on photo</p></div>
            <p id=below style="color:#222">below</p><a id=plainLink href="#">link</a> <a class=seen href="#">seen</a>
            <script>const pen = paint.getContext("2d"); pen.fillStyle = "#fff"; pen.fillRect(0, 0, 400, 200)</script>
            </body></html>
            """, "extras")
        // the rules Dark adds for what computed colours can't show: the site's selector, raised, with !important
        let added = (try? await tab.webView.callAsyncJavaScript(
            """
            const flat = (list) => [...list].flatMap(r => r.style ? [r] : r.cssRules ? flat(r.cssRules) : [])
            const all = [...document.styleSheets, ...document.adoptedStyleSheets].flatMap(s => { try { return flat(s.cssRules) } catch { return [] } })
            const ours = all.filter(r => r.style && ['color', 'background-color'].some(p => r.style.getPropertyPriority(p) === 'important'))
            return ['::selection', '::placeholder', '::marker', '::backdrop', 'scrollbar-thumb', 'scrollbar-track', 'seen:visited', 'artemis-dk'].map(key => {
              const r = ours.find(r => r.selectorText.includes(key) && (key !== 'artemis-dk' || r.selectorText.includes(':visited')))
              const ground = ['::selection', '::backdrop', 'scrollbar-thumb', 'scrollbar-track'].includes(key)
              return key + ' ' + (r ? (ground ? r.style.backgroundColor : r.style.color) : 'none')
            })
            """, contentWorld: .page)) as? [String] ?? []
        func tone(_ line: String) -> Double? { channels(line).map { max($0.r, $0.g, $0.b) } }
        let darkKeys = ["::selection", "::backdrop", "scrollbar-track", "scrollbar-thumb"]
        let rewritten = added.count == 8 && added.allSatisfy { line in
            guard let level = tone(line) else { return false }
            return darkKeys.contains { line.hasPrefix($0) } ? level < 0.45 : level > 0.6
        }
        record(
            "boosts: Dark by recolouring recolours a site's selection, placeholder, marker, backdrop, scrollbar and visited colours, and a link's browser visited colour",
            rewritten, "\(added)")
        let computed = "return [getComputedStyle(lightbox).colorScheme, getComputedStyle(caret).caretColor, getComputedStyle(filled).fill, getComputedStyle(symbolPath).fill, getComputedStyle(ground).backgroundColor]"
        let drawn = await page(computed)
        let usedAt = await pixels(["used", "filled"])
        record(
            "boosts: Dark by recolouring turns a light scheme of an element's own dark, lightens its caret, and an SVG's presentation colours, through <use> too",
            drawn.first == "dark" && drawn.dropFirst().prefix(3).allSatisfy { channels($0).map { min($0.r, $0.g, $0.b) > 0.6 } == true }
                && usedAt.values.count == 2 && usedAt.values.allSatisfy { min($0.r, $0.g, $0.b) > 0.6 },
            "\(drawn) used \(text(usedAt["used"])) filled \(text(usedAt["filled"]))")
        _ = await page("document.documentElement.style.setProperty('--ground', '#ffe'); return []")
        try? await Task.sleep(for: .milliseconds(400))
        let inline = await page("return [getComputedStyle(ground).backgroundColor]")
        _ = await page("document.documentElement.style.removeProperty('--ground'); document.documentElement.classList.add('alt'); return []")
        try? await Task.sleep(for: .milliseconds(400))
        let classed = await page("return [getComputedStyle(ground).backgroundColor]")
        let darkGround = { (v: [String]) in channels(v.first).map { max($0.r, $0.g, $0.b) < 0.3 } == true }
        record(
            "boosts: Dark by recolouring follows a custom property the page changes, inline on the root or by a class",
            darkGround([drawn.last ?? ""]) && darkGround(inline) && darkGround(classed) && inline != [drawn.last ?? ""] && classed != inline,
            "before \(drawn.last ?? "nil") inline \(inline) class \(classed)")
        let grounds = await page("return [onCanvas, onPhoto, below].map(e => getComputedStyle(e).color)")
        record(
            "boosts: Dark by recolouring leaves text on a canvas or a picture as the site colours it, and lightens it off the picture",
            grounds.prefix(2) == ["rgb(34, 34, 34)", "rgb(34, 34, 34)"] && channels(grounds.last).map { min($0.r, $0.g, $0.b) > 0.6 } == true,
            "\(grounds)")
        _ = await page("getSelection().selectAllChildren(picked); return []")
        try? await Task.sleep(for: .milliseconds(300))
        let picked = await page("const r = document.createRange(); r.selectNodeContents(picked); const b = r.getBoundingClientRect(); return [String(b.left), String(b.top), String(b.width)]").compactMap(Double.init)
        let highlight = picked.count == 3
            ? await Swatch.sample(tab.webView, at: Dictionary(uniqueKeysWithValues: (1...5).map { ("\($0)", CGPoint(x: picked[0] + picked[2] * Double($0) / 6, y: picked[1] + 1)) }))
            : [:]
        let darkest = highlight.values.map { max($0.r, $0.g, $0.b) }.sorted()
        _ = await page("getSelection().removeAllRanges(); return []")
        record(
            "boosts: Dark by recolouring draws a site's light selection dark",
            darkest.count == 5 && darkest[2] < 0.5, highlight.values.map { text($0) }.joined(separator: "; "))
        tab.webView.mediaType = "print"
        try? await Task.sleep(for: .milliseconds(300))
        let printed = await page("return [getComputedStyle(document.body).backgroundColor, getComputedStyle(picked).color, getComputedStyle(document.documentElement).colorScheme]")
        tab.webView.mediaType = nil
        try? await Task.sleep(for: .milliseconds(300))
        let back = await page("return [getComputedStyle(document.body).backgroundColor]")
        record(
            "boosts: Dark by recolouring leaves a printout as the site styles it, and is back on screen after",
            printed.prefix(2) == ["rgb(255, 255, 255)", "rgb(17, 17, 17)"] && darkGround(back), "print \(printed) screen \(back)")
        if let served = serveLoopback(
            "<html><head><style nonce=n>body { background: #fff; color: #222 }</style></head><body><p id=mark>strict</p></body></html>",
            status: "200 OK\r\nContent-Security-Policy: style-src 'nonce-n'")
        {
            var every = Boost(host: Boost.everySite)
            every.style = BoostStyle(dark: true)
            BoostStore.shared.put(every, unsaved: false)
            tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(served.port)/strict")!))
            await settle(.seconds(20)) { tab.url?.path() == "/strict" && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(500))
            let strict = await page("return [getComputedStyle(document.body).backgroundColor, getComputedStyle(mark).color]")
            BoostStore.shared.remove(every)
            close(served.socket)
            record(
                "boosts: Dark by recolouring darkens a page whose CSP refuses inline styles",
                darkGround(strict) && channels(strict.last).map { min($0.r, $0.g, $0.b) > 0.6 } == true, "\(strict)")
        }
        if let served = serveLoopback(
            "<html><head><style>body { background: #fff; color: #222; height: 2000px } #dim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.5) } #veil { position: fixed; inset: 0; background: #000; opacity: 0.4 }"
                + " #bar { background: #111; color: #eee; height: 60px }</style></head><body><div id=bar>bar</div><div id=dim></div><div id=veil></div></body></html>")
        {
            var every = Boost(host: Boost.everySite)
            every.style = BoostStyle(dark: true)
            BoostStore.shared.put(every, unsaved: false)
            tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(served.port)/dim")!))
            await settle(.seconds(20)) { tab.url?.path() == "/dim" && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(500))
            let layers = await page("return [getComputedStyle(dim).backgroundColor, getComputedStyle(veil).backgroundColor, getComputedStyle(bar).backgroundColor, getComputedStyle(document.body).backgroundColor]")
            BoostStore.shared.remove(every)
            close(served.socket)
            let lit = layers.map { channels($0).map { max($0.r, $0.g, $0.b) } ?? 1 }
            record(
                "boosts: Dark by recolouring leaves a page's translucent or faded dimming layers dark, while a solid dark bar stays above the darkened ground",
                lit.count == 4 && lit[0] < 0.05 && lit[1] < 0.05 && lit[2] > lit[3], "\(layers)")
        }
        if let served = serveLoopback(
            "<html><head><style>body { background: #fff; color: #222 } .card { background: #fff; height: 120px; margin: 8px }</style></head><body>"
                + "<div class=card data-id=1>one</div><div class=card data-id=2>two</div><script>for (const card of document.querySelectorAll('.card')) {"
                + " const own = new Set([...card.attributes].map(a => a.name)), strip = () => { for (const a of [...card.attributes]) if (!own.has(a.name)) card.removeAttribute(a.name) };"
                + " new MutationObserver(strip).observe(card, { attributes: true }); strip() }</script></body></html>")
        {
            var every = Boost(host: Boost.everySite)
            every.style = BoostStyle(dark: true)
            BoostStore.shared.put(every, unsaved: false)
            tab.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(served.port)/strip")!))
            await settle(.seconds(20)) { tab.url?.path() == "/strip" && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(800))
            let cards = await page("return [...document.querySelectorAll('.card')].map(c => getComputedStyle(c).backgroundColor + ' ' + getComputedStyle(c).color)")
            BoostStore.shared.remove(every)
            close(served.socket)
            record(
                "boosts: Dark by recolouring darkens elements whose page strips every attribute it didn't set",
                cards.count == 2 && cards.allSatisfy { darkGround([$0]) }, "\(cards)")
        }

        // a late sheet that restyles the root and body is reread in slices too; hover costs the pointer's two branches
        _ = await open("<html><body style=\"margin:0;background:#fff;font:14px sans-serif\">\(cards)</body></html>", "late")
        try? await Task.sleep(for: .milliseconds(1500))
        _ = try? await tab.webView.callAsyncJavaScript("window.__artemisRecolour.maxBatchMs = 0", contentWorld: BoostInjection.world)
        _ = await page(
            "const s = document.createElement('style'); s.textContent = 'html { color: #222 } body { background: #fdfdfd } article:hover { background: #f0f0f0 }'"
                + "; document.head.append(s); return []")
        try? await Task.sleep(for: .milliseconds(2500))
        _ = try? await tab.webView.callAsyncJavaScript(
            "for (const a of [...document.querySelectorAll('article')].slice(0, 40)) { a.dispatchEvent(new PointerEvent('pointerover', { bubbles: true })); await new Promise(r => requestAnimationFrame(r)) }",
            contentWorld: .page)
        let late = (try? await tab.webView.callAsyncJavaScript("return window.__artemisRecolour", contentWorld: BoostInjection.world)) as? [String: Any] ?? [:]
        func l(_ key: String) -> Double { (late[key] as? NSNumber)?.doubleValue ?? 0 }
        let bodyDark = await page("return [getComputedStyle(document.body).backgroundColor]")
        record(
            "boosts: Dark by recolouring rereads a 20,000-element page after a late sheet restyles its root and body in batches under 50 ms",
            l("maxBatchMs") < 50 && darkGround(bodyDark),
            String(format: "longest batch %.1f ms; body %@; %.0f hovers, longest hover frame %.1f ms; state index built %.0f times, longest %.1f ms",
                l("maxBatchMs"), bodyDark.first ?? "nil", l("hovers"), l("maxHoverMs"), l("states"), l("maxStateMs")))

        // hidden behind another tab, a changing page costs only the observer's queue
        _ = await open(
            "<html><body style=\"background:#fff;color:#111\"><main id=list></main><script>let n = 0; setInterval(() => "
                + "list.insertAdjacentHTML('beforeend', `<p style=\"background:#fafafa;color:#222\">item ${n++}</p>`), 100)</script></body></html>", "hidden")
        let other = manager.newTab(url: nil, select: true)
        try? await Task.sleep(for: .milliseconds(800))
        func ours() async -> [String: Any] {
            (try? await tab.webView.callAsyncJavaScript("return { ...window.__artemisRecolour, hidden: document.hidden }", contentWorld: BoostInjection.world))
                as? [String: Any] ?? [:]
        }
        let start = await ours()
        try? await Task.sleep(for: .seconds(3))
        let after = await ours()
        manager.selectedTabID = tab.id
        manager.close(other)
        try? await Task.sleep(for: .milliseconds(800))
        let caught = await page("return [...list.children].filter(p => !/^rgb\\(([0-9]|[1-9][0-9]),/.test(getComputedStyle(p).backgroundColor)).map(p => p.textContent)")
        func h(_ v: [String: Any], _ key: String) -> Double { (v[key] as? NSNumber)?.doubleValue ?? 0 }
        record(
            "boosts: Dark by recolouring does no work on a hidden page beyond queueing its changes, and catches up when shown",
            after["hidden"] as? Bool == true && h(after, "batches") == h(start, "batches") && h(after, "records") > h(start, "records") && caught.isEmpty,
            String(format: "hidden %@; batches %.0f → %.0f; records %.0f → %.0f, observer %.2f ms; %d left light after",
                "\(after["hidden"] ?? "nil")", h(start, "batches"), h(after, "batches"), h(start, "records"), h(after, "records"),
                h(after, "observerMs") - h(start, "observerMs"), caught.count))
        BoostStore.shared.remove(boost)
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        manager.close(tab)
    }

    static func testBoostDarkJudge(manager: TabManager, host: String) async {
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        var boost = Boost(host: host)
        boost.style = BoostStyle(dark: true)
        BoostStore.shared.put(boost, unsaved: false)
        func open(_ html: String, _ path: String) async {
            tab.webView.loadHTMLString(html, baseURL: URL(string: "http://\(host)/\(path)"))
            await settle(.seconds(20)) { tab.url?.path() == "/\(path)" && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(400))
        }
        // [the judge's state, kept regions, html's filter], then the lightness drawn at each element's centre
        func seen(_ ids: [String] = []) async -> (state: String, keeps: Int, filter: String, drawn: [String: Double]) {
            let got = (try? await tab.webView.callAsyncJavaScript(
                "return [document.documentElement.getAttribute('artemis-dark') ?? 'none', String(document.querySelectorAll('[artemis-dark-flip]').length), getComputedStyle(document.documentElement).filter]"
                    + ".concat(ids.map(id => { const r = document.getElementById(id).getBoundingClientRect(); return [id, r.x + r.width / 2, r.y + r.height / 2].join(',') }))",
                arguments: ["ids": ids], contentWorld: .page)) as? [String] ?? []
            var points: [String: CGPoint] = [:]
            for row in got.dropFirst(3) {
                let f = row.split(separator: ",").map(String.init)
                if f.count == 3, let x = Double(f[1]), let y = Double(f[2]) { points[f[0]] = CGPoint(x: x, y: y) }
            }
            let drawn = await Swatch.sample(tab.webView, at: points).mapValues { 0.2126 * $0.r + 0.7152 * $0.g + 0.0722 * $0.b }
            return (got.first ?? "nil", Int(got.dropFirst().first ?? "") ?? -1, got.dropFirst(2).first ?? "nil", drawn)
        }
        func text(_ v: (state: String, keeps: Int, filter: String, drawn: [String: Double])) -> String {
            "\(v.state), \(v.keeps) kept, filter \(v.filter); " + v.drawn.sorted { $0.key < $1.key }.map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: " ")
        }
        let dark = { (v: Double?) in (v ?? 1) < 0.3 }

        await open("<html><body style=\"margin:0;background:#121212;color:#ddd\"><main id=page style=\"height:100vh\">dark already</main></body></html>", "already")
        let already = await seen(["page"])
        await open(
            "<html><head><style>body { background: #fff; color: #111 } @media (prefers-color-scheme: dark) { body { background: #1b1b1f; color: #eee } }</style></head>"
                + "<body style=\"margin:0\"><main id=page style=\"height:100vh\">own dark</main></body></html>", "own")
        let own = await seen(["page"])
        await open("<html><body style=\"margin:0;background:#fff;color:#111\"><main id=page style=\"height:100vh\">light</main></body></html>", "light")
        let light = await seen(["page"])
        record(
            "boosts: Dark by filtering leaves a page that is already dark, or has its own dark scheme, as the page draws it, and darkens a light one",
            already.state == "off" && already.filter == "none" && dark(already.drawn["page"]) && own.state == "off" && own.filter == "none"
                && dark(own.drawn["page"]) && light.state == "on" && light.filter.contains("invert") && dark(light.drawn["page"]),
            "already \(text(already)) | own \(text(own)) | light \(text(light))")

        let photo = "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><rect width='10' height='10' fill='%23102030'/></svg>"
        await open(
            "<html><head><style>.hero { background: url(\"\(photo)\") center / cover; height: 220px; color: #fff }</style></head>"
                + "<body style=\"margin:0;background:#fff;color:#111\"><header id=bar style=\"background:#202020;color:#eee;height:90px\">header</header>"
                + "<section class=hero id=hero>hero</section><main id=page style=\"height:600px\">body</main></body></html>", "mixed")
        let mixed = await seen(["bar", "hero", "page"])
        await open(
            "<html><body style=\"margin:0;background:#16181c;color:#ddd\"><nav style=\"height:120px\">dark nav</nav>"
                + "<article id=panel style=\"background:#fff;color:#111;width:55vw;height:60vh;margin-left:40vw\">light panel</article></body></html>", "panel")
        let panel = await seen(["panel"])
        await open(
            "<html><body style=\"margin:0;background:#5865f2;color:#fff\"><header style=\"background:#111;height:60px\"></header>"
                + "<main id=page style=\"height:90vh\">mid tone</main></body></html>", "mid")
        let mid = await seen(["page"])
        record(
            "boosts: Dark by filtering keeps a light page's dark header and pictured hero as they are, darkens a dark page's light panel, and leaves a mid tone",
            mixed.state == "on" && mixed.keeps == 2 && dark(mixed.drawn["bar"]) && dark(mixed.drawn["hero"]) && dark(mixed.drawn["page"])
                && panel.state == "off" && panel.keeps == 1 && dark(panel.drawn["panel"]) && mid.state == "off" && mid.filter == "none",
            "mixed \(text(mixed)) | panel \(text(panel)) | mid \(text(mid))")

        await open(
            "<html><head><style>html.night body { background: #111; color: #eee }</style></head>"
                + "<body style=\"margin:0;background:#fff;color:#111\"><div id=app style=\"min-height:100vh\"><p id=page>light app</p></div></body></html>", "switch")
        _ = try? await tab.webView.callAsyncJavaScript("document.body.style.background = ''; document.documentElement.classList.add('night')", contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(150))
        let night = await seen(["app"])
        _ = try? await tab.webView.callAsyncJavaScript("document.documentElement.classList.remove('night'); document.body.style.background = '#fff'", contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(150))
        let day = await seen(["app"])
        _ = try? await tab.webView.callAsyncJavaScript(
            "app.innerHTML = '<section id=view style=\"background:#0d1117;color:#c9d1d9;min-height:100vh\">dark view</section>'", contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(800))
        let swapped = await seen(["view"])
        record(
            "boosts: Dark by filtering follows a theme the page switches at runtime, and a dark view it swaps in",
            night.state == "off" && dark(night.drawn["app"]) && day.state == "on" && dark(day.drawn["app"]) && swapped.state == "off" && dark(swapped.drawn["view"]),
            "night \(text(night)) | day \(text(day)) | swapped \(text(swapped))")

        await open(
            "<html><body style=\"margin:0\"><canvas id=map width=800 height=600 style=\"width:100vw;height:100vh;display:block\"></canvas>"
                + "<script>const p = map.getContext('2d'); p.fillStyle = '#1a1d21'; p.fillRect(0, 0, 800, 600)</script></body></html>", "canvas")
        let drawnGround = await seen(["map"])
        BoostStore.shared.remove(boost)
        await open("<html><body style=\"margin:0;background:#101418;color:#ddd\"><main id=page style=\"height:100vh\">open before</main></body></html>", "live")
        BoostStore.shared.put(boost, unsaved: false)
        try? await Task.sleep(for: .milliseconds(500))
        let live = await seen(["page"])
        let judged = (try? await tab.webView.callAsyncJavaScript("return window.__artemisJudge", contentWorld: BoostInjection.world)) as? [String: Any] ?? [:]
        record(
            "boosts: Dark by filtering judges a canvas ground by its pixels, and a page already open when Dark comes on",
            drawnGround.state == "off" && dark(drawnGround.drawn["map"]) && live.state == "off" && dark(live.drawn["page"]),
            "canvas \(text(drawnGround)) | live \(text(live)) | judge \(judged)")
        BoostStore.shared.remove(boost)
        manager.close(tab)
    }

    /// Dark by filtering on live sites: dark ones left as they are, light ones with a dark header or hero darkened
    /// around it. what each site serves is not the suite's to hold still, so this runs only when named
    static func testBoostDarkJudgeLive(manager: TabManager) async {
        let sites: [(String, String, String)] = [
            ("GitHub", "https://github.com/swiftlang/swift", "off"), ("YouTube", "https://www.youtube.com/", "off"),
            ("Discord", "https://discord.com/", "off"), ("React docs", "https://react.dev/learn", "off"),
            ("BBC News", "https://www.bbc.co.uk/news", ""), ("Apple", "https://www.apple.com/uk/", "on"),
        ]
        var boost = Boost(host: Boost.everySite)
        boost.style = BoostStyle(dark: true)
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        BoostStore.shared.put(boost, unsaved: false)
        for (name, link, expected) in sites {
            let tab = manager.newTab(url: nil, select: true)
            manager.isCommandBarVisible = false
            tab.webView.load(URLRequest(url: URL(string: link)!))
            await settle(.seconds(25)) { !tab.webView.isLoading && tab.url != nil }
            try? await Task.sleep(for: .seconds(4))
            var bright = -1.0
            if let image = try? await tab.webView.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                var (hits, all) = (0, 0)
                for x in stride(from: 0, to: rep.pixelsWide, by: 8) {
                    for y in stride(from: 0, to: rep.pixelsHigh, by: 8) {
                        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        all += 1
                        if 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.7 { hits += 1 }
                    }
                }
                bright = all > 0 ? Double(hits) / Double(all) * 100 : -1
            }
            let judged = (try? await tab.webView.callAsyncJavaScript("return window.__artemisJudge", contentWorld: BoostInjection.world)) as? [String: Any] ?? [:]
            let state = judged["state"] as? String ?? "none"
            record(
                "boosts dark live: \(name) is " + (expected == "on" ? "judged on" : (expected == "off" ? "judged off and " : "") + "drawn mostly dark"),
                (expected.isEmpty || state == expected) && (expected == "on" || bright < 25),
                String(format: "%@; %.1f%% of the view light; ", state, bright) + "\(judged)")
            manager.close(tab)
        }
        BoostStore.shared.remove(boost)
    }

    /// Dark reaches the same pages under either engine: a site Boost, an every-site one and both, with brightness
    /// alongside, in a tab, an incognito window, split panes, a Scout window and Peek
    static func testBoostDarkScopes(manager: TabManager, host: String) async {
        func styled(_ on: String, _ style: BoostStyle) -> Boost {
            var boost = Boost(host: on)
            boost.style = style
            return boost
        }
        // "recolour", "filter" or "none", and "+bright" for a brightness filter on the page
        var loads = 0
        func dark(_ tab: BrowserTab) async -> String {
            loads += 1
            let path = "scope\(loads)"
            tab.webView.loadHTMLString(
                "<html><body style=\"background:#fff;color:#111\"><p>scope</p></body></html>", baseURL: URL(string: "http://\(host)/\(path)"))
            await settle(.seconds(20)) { tab.url?.path() == "/\(path)" && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(300))
            let got = (try? await tab.webView.callAsyncJavaScript(
                "return [document.documentElement, document.body].map(e => getComputedStyle(e).filter).join(' ') + '|' + getComputedStyle(document.body).backgroundColor",
                contentWorld: .page)) as? String ?? ""
            let marked = (try? await tab.webView.callAsyncJavaScript("return !!window.__artemisRecolour", contentWorld: BoostInjection.world)) as? Bool == true
            let (filters, ground) = (got.components(separatedBy: "|").first ?? "", got.components(separatedBy: "|").last)
            let engine = filters.contains("invert") ? "filter" : marked && Swatch.channels(ground).map { max($0.r, $0.g, $0.b) < 0.25 } == true ? "recolour" : "none"
            return engine + (filters.contains("brightness") ? "+bright" : "")
        }
        let defaults = UserDefaults.standard
        let wasLocking = defaults.bool(forKey: SpaceLock.incognitoRequiresUnlockKey)
        defaults.set(false, forKey: SpaceLock.incognitoRequiresUnlockKey)
        let tab = manager.newTab(url: nil, select: true)
        manager.isCommandBarVisible = false
        let incognito = makeIncognito(from: manager)
        let panes = [manager.newTab(url: nil, select: false), manager.newTab(url: nil, select: false)]
        let group = manager.createSplit(panes)
        let scout = TabManager(kind: .scout)
        let scoutTab = scout.openScoutSpace()
        manager.peek(URL(string: "http://\(host)/peek")!)
        let places: [(String, BrowserTab?)] = [
            ("a tab", tab), ("an incognito window", incognito.currentSpace.tabs.first), ("a split pane", panes.last),
            ("a Scout window", scoutTab), ("Peek", manager.peekTab),
        ]
        let all = Boost.everySite
        let night = BoostStyle(dark: true), bright = BoostStyle(brightness: 1.2), both = BoostStyle(dark: true, brightness: 1.2)
        let scopes: [(String, [Boost], String)] = [
            ("site", [styled(host, night)], ""), ("every site", [styled(all, night)], ""), ("both", [styled(all, night), styled(host, night)], ""),
            ("site with brightness", [styled(host, both)], "+bright"), ("every site, site brighter", [styled(all, night), styled(host, bright)], "+bright"),
        ]
        BoostStore.shared.boosts.filter { $0.host == host || $0.host == all }.forEach(BoostStore.shared.remove)
        for engine in [BoostInjection.Dark.filter, .recolour] {
            defaults.set(engine.rawValue, forKey: BoostInjection.darkKey)
            for (place, page) in places {
                guard let page else {
                    record("boosts: \(place) opens for the Dark scope check", false)
                    continue
                }
                // a hidden page is recoloured when it is next shown, so each is measured on screen
                var holder: NSWindow?
                if page.webView.window == nil {
                    holder = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
                    holder?.isReleasedWhenClosed = false
                    holder?.contentView = page.webView
                    holder?.orderFront(nil)
                } else if page !== manager.peekTab {
                    manager.selectedTabID = page.id
                }
                var seen: [String] = []
                for (scope, boosts, extra) in scopes {
                    boosts.forEach { BoostStore.shared.put($0, unsaved: false) }
                    let got = await dark(page)
                    boosts.forEach(BoostStore.shared.remove)
                    if got != engine.rawValue + extra { seen.append("\(scope): \(got)") }
                }
                let off = await dark(page)
                holder?.contentView = nil
                holder?.orderOut(nil)
                record(
                    "boosts: Dark by \(engine == .filter ? "filtering" : "recolouring") covers \(place) under a site Boost, an every-site Boost, both, and with brightness",
                    seen.isEmpty && off == "none", seen.isEmpty ? "off: \(off)" : seen.joined(separator: "; ") + "; off: \(off)")
            }
        }
        defaults.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
        defaults.set(wasLocking, forKey: SpaceLock.incognitoRequiresUnlockKey)
        manager.closePeek()
        scout.windowWillClose()
        incognito.windowWillClose()
        if let group { manager.dissolveSplit(group) }
        for page in panes + [tab] { manager.close(page) }
    }

    /// a page left open with an animating element and a ticking feed: CPU and memory of its web process with Dark
    /// off and by recolouring, and what Dark's engine did, over `ARTEMIS_SOAK_SECONDS` (300) each, then hidden
    static func testBoostRecolourRest(manager: TabManager, host: String) async {
        let seconds = Double(ProcessInfo.processInfo.environment["ARTEMIS_SOAK_SECONDS"] ?? "") ?? 300
        let page = """
            <html><body style="margin:0;background:#fff;color:#111;font:14px sans-serif">
            <div id=spin style="width:40px;height:40px;background:#eee"></div><div id=pulse style="width:80px;height:40px">pulse</div><main id=feed></main>
            <script>
            (function tick(now) { spin.style.transform = `rotate(${now / 10}deg)`; pulse.style.backgroundColor = `hsl(${Math.round(now / 20) % 360} 80% 85%)`; requestAnimationFrame(tick) })(0)
            let n = 0
            setInterval(() => {
              feed.insertAdjacentHTML('afterbegin', `<article style="border:1px solid #ddd;background:#fafafa;padding:8px;margin:4px"><b>Item ${n++}</b> <span style="color:#666">now</span> <a href="#">open</a></article>`)
              while (feed.children.length > 50) feed.lastElementChild.remove()
            }, 1000)
            </script></body></html>
            """
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func usage(_ tab: BrowserTab) -> (cpu: Double, mb: Double) {
            guard let pid = tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32, pid > 0 else { return (0, 0) }
            var info = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
            guard ok == 0 else { return (0, 0) }
            let ticks = Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom)
            return (ticks / 1e9, Double(info.ri_phys_footprint) / 1_048_576)
        }
        func ours(_ tab: BrowserTab) async -> [String: Double] {
            let got = (try? await tab.webView.callAsyncJavaScript("return window.__artemisRecolour ?? {}", contentWorld: BoostInjection.world)) as? [String: Any] ?? [:]
            return got.compactMapValues { ($0 as? NSNumber)?.doubleValue }
        }
        var boost = Boost(host: host)
        boost.style = BoostStyle(dark: true)
        UserDefaults.standard.set(BoostInjection.Dark.recolour.rawValue, forKey: BoostInjection.darkKey)
        for engine in ["off", "recolour"] {
            if engine == "off" { BoostStore.shared.remove(boost) } else { BoostStore.shared.put(boost, unsaved: false) }
            let tab = manager.newTab(url: nil, select: true)
            manager.isCommandBarVisible = false
            tab.webView.loadHTMLString(page, baseURL: URL(string: "http://\(host)/rest-\(engine)"))
            try? await Task.sleep(for: .seconds(10))
            let (start, startStats) = (usage(tab), await ours(tab))
            try? await Task.sleep(for: .seconds(seconds))
            let (end, endStats) = (usage(tab), await ours(tab))
            let other = manager.newTab(url: nil, select: true)
            try? await Task.sleep(for: .seconds(60))
            let (hidden, hiddenStats) = (usage(tab), await ours(tab))
            manager.close(other)
            func d(_ key: String) -> Double { (endStats[key] ?? 0) - (startStats[key] ?? 0) }
            record(
                "boosts rest: \(engine)", true,
                String(
                    format: "%.0f s shown: CPU %.2f s (%.2f%%), footprint %.0f → %.0f MB; hidden 60 s: CPU %.2f s, %.0f MB, batches +%.0f, records +%.0f"
                        + "; shown engine: %.0f batches %.1f ms, longest %.1f ms, %.0f records %.1f ms (%.2f µs each), rules %.0f, slots %.0f",
                    seconds, end.cpu - start.cpu, (end.cpu - start.cpu) / seconds * 100, start.mb, end.mb, hidden.cpu - end.cpu, hidden.mb,
                    (hiddenStats["batches"] ?? 0) - (endStats["batches"] ?? 0), (hiddenStats["records"] ?? 0) - (endStats["records"] ?? 0),
                    d("batches"), d("batchMs"), endStats["maxBatchMs"] ?? 0, d("records"), d("observerMs"), d("observerMs") * 1000 / max(d("records"), 1),
                    endStats["rules"] ?? 0, endStats["slots"] ?? 0))
            manager.close(tab)
        }
        BoostStore.shared.remove(boost)
        UserDefaults.standard.set(BoostInjection.Dark.filter.rawValue, forKey: BoostInjection.darkKey)
    }
}
#endif
