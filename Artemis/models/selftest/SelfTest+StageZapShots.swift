// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import CryptoKit
import WebKit

extension SelfTest {
    /// the Zap pane over a page with three saved zaps and one until reload, the first row hovered, light and
    /// dark. PNGs land in ARTEMIS_BENCH_DIR (or the temporary directory)'s `zapshots`
    static func stageZapShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "zapshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("zap shots: a window", false) }
        // Boosts apply only with their add-on installed, served here from loopback
        let (manifest, base) = (Addons.manifest, Addons.base)
        let payload = Data("window.BoostEditor = {}".utf8)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        guard let served = serveFiles(["/boosts/editor-\(sha.prefix(8)).js": payload]) else { return record("zap shots: a loopback server", false) }
        Addons.manifest[.boosts] = ["editor.js": AddonDownload.Entry(sha256: sha, size: payload.count)]
        Addons.base = URL(string: "http://127.0.0.1:\(served.port)/")!
        await Addons.shared.install(.boosts)
        defer {
            close(served.socket)
            Addons.shared.uninstall(.boosts)
            (Addons.manifest, Addons.base) = (manifest, base)
        }
        let (home, frame, collapsed) = (manager.currentSpace, window.frame, manager.isSidebarCollapsed)
        let host = "news.example"
        let space = manager.createSpace(
            name: "Reading", icon: "newspaper.fill", appearance: SpacePreset.all[2].appearance, profileID: manager.currentProfile.id)
        manager.selectSpace(space, animatePosition: false)
        let tab = manager.newTab(url: nil, select: true)
        defer {
            BoostStore.shared.covering(host).map(BoostStore.shared.remove)
            manager.isBoostPanelVisible = false
            manager.deleteSpace(space)
            manager.undo.removeAllActions()
            manager.selectSpace(home)
            manager.isSidebarCollapsed = collapsed
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
        }
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 600).rounded(), y: (area.midY - 360).rounded(), width: 1200, height: 720), display: true)
        tab.webView.loadHTMLString(
            """
            <html><body style="font:15px -apple-system;margin:0;color:#222;background:#fff">
            <header style="padding:14px 32px;background:#f3f1ec"><b>The Morning Post</b></header>
            <div class="cookie-banner" style="padding:12px 32px;background:#222;color:#fff">We use cookies to improve your experience. Accept all?</div>
            <main style="display:flex;gap:24px;padding:24px 32px"><article style="flex:1"><h1>Winter storms reach the coast</h1>
            <p>Forecasters expect strong winds through the weekend, with rail services running a reduced timetable.</p>
            <div id="newsletter" style="padding:16px;background:#eef4ff;border-radius:8px">Get the morning briefing in your inbox. Subscribe</div>
            <p>Councils have opened warm spaces in libraries and community centres.</p></article>
            <aside class="promo" style="width:220px;height:260px;background:#f6e7c1;border-radius:8px"></aside></main></body></html>
            """, baseURL: URL(string: "https://\(host)/"))
        await settle(.seconds(10)) { tab.url?.host() == host && !tab.webView.isLoading }
        BoostStore.shared.put(Boost(host: host, isEnabled: true), unsaved: false)
        /// picks the element `selector` finds, as a click there would
        final class Picks { var all: [ZapPick] = [] }
        let picks = Picks()
        func pick(_ selector: String, keep: Bool) async -> String {
            let picking = Task { await BoostZap.pick(in: tab, keep: keep) { picks.all.append($0) } }
            var armed: String?
            await settle {
                armed = try? await tab.webView.evaluateJavaScript("typeof window.zapStop", in: nil, contentWorld: BoostInjection.world) as? String
                return armed == "function"
            }
            let before = picks.all.count
            _ = try? await tab.webView.callAsyncJavaScript(
                """
                const box = document.querySelector(s).getBoundingClientRect();
                for (const type of ['mousemove', 'click']) window.dispatchEvent(new MouseEvent(type,
                  { clientX: box.left + 4, clientY: box.top + 4, bubbles: true, cancelable: true }))
                """, arguments: ["s": selector], in: nil, contentWorld: BoostInjection.world)
            await settle { picks.all.count > before }
            BoostZap.stop()
            await picking.value
            guard let got = picks.all.last, picks.all.count > before else { return "\(selector): armed \(armed ?? "nil"), no pick" }
            if keep {
                BoostStore.shared.edit(BoostStore.shared.covering(host) ?? Boost(host: host), unsaved: false) {
                    $0.zaps = ($0.zaps ?? []) + [got.selector]
                    $0.zapNames = ($0.zapNames ?? [:]).merging([got.selector: got.name]) { $1 }
                }
            } else {
                tab.onceZaps.append(got)
            }
            return "\(got.selector) = \(got.name)"
        }
        var picked: [String] = []
        for selector in ["div.cookie-banner", "#newsletter", "aside.promo"] { picked.append(await pick(selector, keep: true)) }
        picked.append(await pick("header", keep: false))
        manager.boostPane = .zap
        manager.isBoostPanelVisible = true
        manager.isCommandBarVisible = false
        var shown: String?
        await settle(.seconds(5)) {
            shown = (try? await tab.webView.evaluateJavaScript(
                "['.cookie-banner', '#newsletter', '.promo', 'header'].map(s => getComputedStyle(document.querySelector(s)).display).join()")) as? String
            return shown == "none,none,none,none"
        }
        picked.append("shown \(shown ?? "nil"), boost \(BoostStore.shared.covering(host).map { "\($0.isEnabled) \($0.zaps ?? [])" } ?? "none")")
        record(
            "zap shots: three zaps saved with names, one until reload",
            BoostStore.shared.covering(host)?.zapNames?.count == 3 && tab.onceZaps.count == 1 && shown == "none,none,none,none",
            picked.joined(separator: " | "))

        /// a labelled row's centre, in screen points (y up)
        func rowCentre(_ label: String) -> CGPoint? {
            func visit(_ e: NSObject, _ depth: Int) -> CGRect? {
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                guard depth < 60, !(e is WKWebView) else { return nil }
                if ax("accessibilityLabel") as? String == label, let f = (ax("accessibilityFrame") as? NSValue)?.rectValue { return f }
                return (ax("accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { visit($0, depth + 1) } }.first
            }
            return window.contentView.flatMap { visit($0, 0) }.map { CGPoint(x: $0.midX - 40, y: $0.midY) }
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            space.appearance = dark ? SpacePreset.all[2].appearance : .solid(RGBA(0.93, 0.92, 0.89))
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            let first = BoostStore.shared.covering(host)?.zapTitle("div.cookie-banner") ?? ""
            for at in [rowCentre(first).map { CGPoint(x: $0.x, y: $0.y + 200) }, rowCentre(first)].compactMap({ $0 }) {
                try? await Task.sleep(for: .milliseconds(300))
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: window.convertPoint(fromScreen: at), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0
                ).map(NSApp.sendEvent)
            }
            try? await Task.sleep(for: .seconds(1.5))
            let rings = try? await tab.webView.evaluateJavaScript(
                "window.zapRings?.length ?? 0", in: nil, contentWorld: BoostInjection.world) as? Int
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let name = "zap-pane-\(dark ? "dark" : "light")"
            record("zap shots: \(name)", (try? png?.write(to: out.appending(path: "\(name).png"))) != nil, "rings \(rings ?? -1)")
        }
    }
}
#endif
