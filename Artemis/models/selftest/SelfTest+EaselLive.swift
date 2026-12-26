// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import Network
import os
import WebKit

extension SelfTest {
    /// a loopback page holding one 200×120 card, its status, how often each path was fetched and what it sent to
    /// "/report?", and the cookies "/" was last asked with; `/embed/v1` is the lab's video player, which writes what it could reach into its title
    private final class EaselSite: Sendable {
        let state = OSAllocatedUnfairLock(initialState: (html: "", status: 200, hits: [String: Int](), report: "", cookies: ""))
        var hits: Int { loads(of: "/") }
        var report: String { state.withLock { $0.report } }
        var cookies: String { state.withLock { $0.cookies } }

        func loads(of path: String) -> Int { state.withLock { $0.hits[path, default: 0] } }

        func show(color: String, x: Int, y: Int) {
            state.withLock {
                $0.html = """
                    <html><head><title>Live Card</title></head><body style="margin:0;background:#fff"><div style="height:2400px"></div>
                    <div id="card" style="position:absolute;left:\(x)px;top:\(y)px;width:200px;height:120px;background:\(color)"></div></body></html>
                    """
            }
        }

        /// an email-first sign-in page: no card, no password field
        func askForEmail() {
            state.withLock { $0.html = "<html><body style='margin:0;background:#fff;height:3000px'><input type=email></body></html>" }
        }

        func fail(_ status: Int) { state.withLock { $0.status = status } }

        nonisolated func serve() -> (socket: Int32, port: UInt16)? {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
            }
            // set on the listener so every accepted socket has it from birth: a page torn down mid-load resets its
            // connection, and setsockopt on a reset socket fails, so the reply would raise a process-wide SIGPIPE
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            guard bound, listen(fd, 8) == 0 else {
                close(fd)
                return nil
            }
            let player = """
                <html><head><title>Player</title></head><body style="margin:0;background:#000"><script>
                (async () => {
                  const seen = ['cookie=' + document.cookie];
                  document.cookie = 'p=1';
                  try { await navigator.mediaDevices.getUserMedia({ video: true }); seen.push('camera=granted') }
                  catch (e) { seen.push('camera=' + (navigator.mediaDevices ? e.name : 'absent')) }
                  try { await navigator.mediaDevices.getUserMedia({ audio: true }); seen.push('mic=granted') }
                  catch (e) { seen.push('mic=' + (navigator.mediaDevices ? e.name : 'absent')) }
                  seen.push('location=' + await new Promise(done => {
                    setTimeout(() => done('unanswered'), 3000);
                    navigator.geolocation ? navigator.geolocation.getCurrentPosition(() => done('granted'), e => done('denied' + e.code)) : done('absent');
                  }));
                  try { await fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js', { mode: 'no-cors' }); seen.push('ad=loaded') }
                  catch { seen.push('ad=blocked') }
                  try { await fetch('https://example.com/?selftest=easel', { mode: 'no-cors' }); seen.push('net=ok') } catch { seen.push('net=failed') }
                  seen.push('rtc=' + typeof RTCPeerConnection);
                  try { await fetch('artemis-easel://x'); seen.push('fetch=ok') } catch { seen.push('fetch=failed') }
                  document.title = seen.join(' ');
                })()
                </script></body></html>
                """
            Thread.detachNewThread { [state] in
                while true {
                    let client = accept(fd, nil, nil)
                    guard client >= 0 else { return }
                    // a client per thread: WebKit's preconnected sockets may never send, and would hold up the rest
                    Thread.detachNewThread {
                        var request = [UInt8](repeating: 0, count: 4096)
                        let n = read(client, &request, request.count)
                        let text = n > 0 ? String(decoding: request.prefix(n), as: UTF8.self) : ""
                        let target = text.hasPrefix("GET ") ? text.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? "" : ""
                        let path = String(target.prefix { $0 != "?" })
                        let html = "Content-Type: text/html; charset=utf-8\r\n"
                        let (page, status, headers) = state.withLock { (site: inout (html: String, status: Int, hits: [String: Int], report: String, cookies: String)) -> (String, Int, String) in
                            site.hits[path, default: 0] += 1
                            if path == "/" { site.cookies = text.split(separator: "\r\n").first { $0.lowercased().hasPrefix("cookie:") }.map(String.init) ?? "" }
                            if path == "/report" { site.report += (String(target.dropFirst("/report?".count)).removingPercentEncoding ?? "") + ";" }
                            switch path {
                            case "/": return (site.html, site.status, html)
                            case "/embed/v1": return target.hasSuffix("?dl=1") ? ("download", 200, "Content-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=v1.bin\r\n") : (player, 200, html)
                            case "/elsewhere": return ("<title>Elsewhere</title>", 200, html)
                            default: return ("", 404, html)
                            }
                        }
                        let body = Data(page.utf8)
                        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\n\(headers)"
                            + "Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                        let reply = Data(head.utf8) + body
                        _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
                        close(client)
                    }
                }
            }
            return (fd, UInt16(bigEndian: address.sin_port))
        }
    }

    /// times, never fails: 12 live pictures, the most a refresh takes, one after another, and the web processes they start
    static func probeEaselLive(manager: TabManager) async {
        let site = EaselSite()
        site.show(color: "#d00000", x: 40, y: 40)
        guard let server = site.serve() else { return record("easelprobe: the loopback page serves", false) }
        defer { close(server.socket) }
        let store = BrowserCore.shared.profile(of: manager.currentSpace).dataStore
        let sites = ["127.0.0.1", "localhost"].map { URL(string: "http://\($0):\(server.port)/")! }
        let source = EaselLiveSource(
            selector: "#card", crop: CGRect(x: 0, y: 0, width: 200, height: 120), width: 1000, fallback: CGRect(x: 40, y: 40, width: 200, height: 120))
        for (shared, count) in [(false, 1), (true, 1), (false, 2), (true, 2)] {
            let before = Set(Bench.family().map(\.pid))
            let watch = Task.detached {
                var seen = Set<pid_t>(), most = 0, mb = 0.0
                while !Task.isCancelled {
                    let new = Bench.family().filter { !before.contains($0.pid) }
                    seen.formUnion(new.map(\.pid))
                    most = max(most, new.count)
                    mb = max(mb, new.reduce(0) { $0 + $1.mb })
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return (seen.count, most, mb)
            }
            var each: [Double] = [], pictured = 0
            let one = shared ? PageSnapshot(store: store) : nil
            for n in 0..<12 {
                let page = one ?? PageSnapshot(store: store), started = Date()
                if case .picture = await page.picture(source, at: sites[n % count]) { pictured += 1 }
                each.append(Date().timeIntervalSince(started) * 1000)
                if one == nil { page.close() }
            }
            // as the app does: a shared page closes 2 s after the run's last picture
            if let one {
                try? await Task.sleep(for: .seconds(2))
                one.close()
            }
            try? await Task.sleep(for: .seconds(3))
            watch.cancel()
            let (started, most, mb) = await watch.value, left = Set(Bench.family().map(\.pid)).subtracting(before).count
            each.sort()
            record(
                "easelprobe: 12 live pictures in a row, \(shared ? "one page for all" : "a page each"), \(count == 1 ? "one site" : "two sites in turn")", true,
                "\(pictured) pictured, \(started) processes started, at most \(most) at once (\(Int(mb)) MB), \(left) still up 3 s after the page closed; "
                    + String(format: "each p50 %.0f, max %.0f ms", each[each.count / 2], each.last ?? 0))
        }
    }

    static func testEaselLive(manager: TabManager) async {
        await Addons.shared.install(.easels)
        guard let service = Addons.easels else { return record("easel live: the Easels add-on is loaded", false) }
        await testEaselLiveRefusals()
        let site = EaselSite()
        site.show(color: "#d00000", x: 40, y: 40)
        guard let server = site.serve() else { return record("easel live: the loopback page serves", false) }
        let url = URL(string: "http://127.0.0.1:\(server.port)/")!
        let folder = EaselPages.folder(of: manager.currentProfile), home = manager.currentSpace
        let space = Space(name: "SelfTest Easel Live", icon: "rectangle.3.group", profileID: manager.currentProfile.id)
        manager.spaces.append(space)
        manager.selectSpace(space)
        let before = Set(service.easels(in: folder).map(\.id))
        var id = ""
        defer {
            close(server.socket)
            manager.endEaselCapture()
            space.requiresUnlock = false
            for tab in space.tabs { manager.close(tab) }
            manager.selectSpace(home)
            manager.deleteSpace(space)
            for entry in manager.archive.entries where entry.url == url || EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
            for easel in service.easels(in: folder) where !before.contains(easel.id) {
                dropEasel(easel.id, in: folder)
            }
        }

        let page = manager.newTab(url: url, in: space)
        await settle(.seconds(10)) { page.url == url && !page.isLoading }
        let offered = manager.canCaptureToEasel(page) && CommandBarEngine(manager: manager).action("capture-to-easel") != nil
        record("easel live: Capture to Easel is offered for a web page", offered, "page \(page.url?.absoluteString ?? "none")")

        manager.captureToEasel()
        guard let draft = manager.easelCaptureDraft else { return record("easel live: Capture to Easel opens the picker", false) }
        func captureHint() -> String? {
            func texts(_ e: NSObject, _ depth: Int = 0) -> [String] {
                guard depth < 60 else { return [] }
                let own = ["accessibilityLabel", "accessibilityValue"].compactMap { e.responds(to: Selector($0)) ? e.value(forKey: $0) as? String : nil }
                let children = (e.responds(to: Selector(("accessibilityChildren"))) ? e.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
                return own + children.compactMap { $0 as? NSObject }.flatMap { texts($0, depth + 1) }
            }
            return BrowserWindows.shared.window(of: manager)?.contentView.flatMap { texts($0).first { $0.hasPrefix("Click the part to capture") } }
        }
        await settle(.seconds(3)) { captureHint() != nil }
        record("easel live: the picker's hint says ↑ widens the pick", captureHint()?.contains("↑ widens") == true, captureHint() ?? "no hint")
        await settle(.seconds(5)) {
            (try? await page.webView.evaluateJavaScript("typeof window.zapStop", in: nil, contentWorld: PageWatcher.world) as? String) == "function"
        }
        _ = try? await page.webView.callAsyncJavaScript(
            """
            const box = document.querySelector('#card').getBoundingClientRect();
            for (const type of ['mousemove', 'click']) window.dispatchEvent(new MouseEvent(type,
              { clientX: box.left + 4, clientY: box.top + 4, bubbles: true, cancelable: true }))
            """, arguments: [:], in: nil, contentWorld: PageWatcher.world)
        await settle(.seconds(5)) { !draft.isPicking }
        draft.live = true
        draft.easel = nil
        await manager.addToEasel()
        id = service.easels(in: folder).first { !before.contains($0.id) }?.id ?? ""
        let json = folder.appendingPathComponent(id).appendingPathComponent("easel.json")
        let assets = folder.appendingPathComponent(id).appendingPathComponent("assets")

        /// the last live picture's asset, refresh time and failure, as saved
        func item() -> (asset: String?, refreshed: Double?, failure: String?) {
            service.flushAll()
            let items = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["items"]
                as? [[String: Any]] ?? []
            guard let last = items.last(where: { $0["kind"] as? String == "image" && $0["live"] != nil }) else { return (nil, nil, nil) }
            let live = last["live"] as? [String: Any]
            return (last["asset"] as? String, live?["refreshed"] as? Double, live?["failure"] as? String)
        }
        /// whether the centre and four points 8 px in from the corners are `hex`, and the picture's pixel size
        func colours(_ asset: String?, _ hex: Int) -> (ok: Bool, size: CGSize, seen: String) {
            guard let asset, let bitmap = (try? Data(contentsOf: assets.appendingPathComponent(asset))).flatMap(NSBitmapImageRep.init(data:)),
                bitmap.pixelsWide > 16, bitmap.pixelsHigh > 16
            else { return (false, .zero, "no picture") }
            let (w, h) = (bitmap.pixelsWide, bitmap.pixelsHigh)
            let want = [CGFloat(hex >> 16 & 0xff), CGFloat(hex >> 8 & 0xff), CGFloat(hex & 0xff)].map { $0 / 255 }
            var ok = true, seen: [String] = []
            for (x, y) in [(w / 2, h / 2), (8, 8), (w - 9, 8), (8, h - 9), (w - 9, h - 9)] {
                var raw = [Int](repeating: 0, count: max(4, bitmap.samplesPerPixel))
                bitmap.getPixel(&raw, atX: x, y: y)
                let got = raw.prefix(3).map { CGFloat($0) / CGFloat((1 << bitmap.bitsPerSample) - 1) }
                if zip(got, want).contains(where: { abs($0 - $1) > 0.1 }) { ok = false }
                seen.append(got.map { String(format: "%.2f", $0) }.joined(separator: ","))
            }
            return (ok, CGSize(width: w, height: h), "\(w)×\(h) " + seen.joined(separator: " "))
        }
        func easelTab() -> BrowserTab? { space.tabs.first { $0.easelID == id } }
        func openCanvas() async -> NSView? {
            manager.openEasel(id)
            await settle(.seconds(10)) { easelTab().flatMap { EaselPages.canvas(over: $0) } != nil && easelTab().map(manager.isShowing) == true }
            return easelTab().flatMap { EaselPages.canvas(over: $0) }
        }

        let first = item()
        guard !id.isEmpty, first.asset != nil, var canvas = await openCanvas() else {
            return record(
                "easel live: Capture to Easel makes a live picture on a new easel", false,
                "pick \(draft.pick?.selector ?? "none"), easel \(id.isEmpty ? "none" : id), asset \(first.asset ?? "none")")
        }
        let red = colours(first.asset, 0xd00000)
        record("easel live: Capture to Easel makes a live picture on a new easel", red.ok, red.seen)

        site.show(color: "#0030d0", x: 40, y: 40)
        var hits = site.hits
        await service.refresh(canvas)
        let blue = item(), blueSeen = colours(blue.asset, 0x0030d0)
        record(
            "easel live: live-refresh-changes-picture",
            blue.asset != first.asset && blueSeen.ok && blue.failure == nil && site.hits == hits + 1,
            "\(blueSeen.seen), failure \(blue.failure ?? "nil"), \(site.hits - hits) loads, low power \(ProcessInfo.processInfo.isLowPowerModeEnabled)")

        site.show(color: "#00a000", x: 520, y: 1500)
        await service.refresh(canvas)
        let green = item(), greenSeen = colours(green.asset, 0x00a000)
        let ratio = greenSeen.size.width / max(greenSeen.size.height, 1)
        record(
            "easel live: moved-element-still-framed", greenSeen.ok && abs(ratio / (200.0 / 120.0) - 1) < 0.02,
            "\(greenSeen.seen), ratio \(String(format: "%.3f", ratio))")

        site.fail(500)
        await service.refresh(canvas)
        let failed = item()
        let kept = green.asset.map { FileManager.default.fileExists(atPath: assets.appendingPathComponent($0).path) } ?? false
        record(
            "easel live: failed-refresh-keeps-last",
            green.asset != nil && failed.asset == green.asset && failed.refreshed == green.refreshed && failed.failure == "failed" && kept,
            "asset kept \(failed.asset == green.asset), file \(kept), failure \(failed.failure ?? "nil")")
        site.fail(200)
        await service.refresh(canvas)
        let recovered = item()
        record(
            "easel live: a good refresh after a failure clears it", recovered.failure == nil && recovered.asset != nil,
            "failure \(recovered.failure ?? "nil")")
        let good = item()
        site.askForEmail()
        await service.refresh(canvas)
        let missing = item()
        let still = good.asset.map { FileManager.default.fileExists(atPath: assets.appendingPathComponent($0).path) } ?? false
        record(
            "easel live: a page without the captured part keeps the last picture",
            good.asset != nil && missing.asset == good.asset && missing.refreshed == good.refreshed && missing.failure == "failed" && still,
            "asset kept \(missing.asset == good.asset), file \(still), failure \(missing.failure ?? "nil")")
        site.show(color: "#00a000", x: 520, y: 1500)
        await service.refresh(canvas)
        let shared = EaselPages.shared.hiddenPage
        // starts before the last refresh's page is due to close at 2 s and runs past it
        try? await Task.sleep(for: .milliseconds(1600))
        await service.refresh(canvas)
        let again = EaselPages.shared.hiddenPage
        try? await Task.sleep(for: .milliseconds(2500))
        record(
            "easel live: refreshes in a row share one hidden page, let go 2 s after the last",
            shared != nil && again == shared && EaselPages.shared.hiddenPage == nil && item().failure == nil,
            "shared \(shared != nil && again == shared), let go \(EaselPages.shared.hiddenPage == nil), failure \(item().failure ?? "nil")")

        manager.selectedTabID = page.id
        await settle { manager.isShowing(page) }
        hits = site.hits
        let shown = item()
        await service.refresh(canvas)
        let hidden = site.hits == hits
        if let tab = easelTab() { manager.close(tab) }
        await settle { canvas.window == nil }
        await service.refresh(canvas)
        let closed = item()
        record(
            "easel live: no-refresh-while-closed", hidden && site.hits == hits && closed.refreshed == shown.refreshed,
            "\(site.hits - hits) loads, behind the page \(hidden), canvas in a window \(canvas.window != nil)")

        guard let reopened = await openCanvas() else { return record("easel live: locked-space-waits", false, "the easel didn't reopen") }
        canvas = reopened
        space.requiresUnlock = true
        hits = site.hits
        await service.refresh(canvas)
        let locked = item(), lockedHits = site.hits - hits
        space.requiresUnlock = false
        if let tab = easelTab() { manager.selectedTabID = tab.id }
        await settle {
            easelTab().map(manager.isShowing) == true && easelTab().flatMap { EaselPages.canvas(over: $0) }?.window?.occlusionState.contains(.visible) == true
        }
        canvas = easelTab().flatMap { EaselPages.canvas(over: $0) } ?? canvas
        let mounted = "showing \(easelTab().map(manager.isShowing) == true), visible \(canvas.window?.occlusionState.contains(.visible) == true)"
        hits = site.hits
        await service.refresh(canvas)
        record(
            "easel live: locked-space-waits", lockedHits == 0 && locked.failure == nil && site.hits == hits + 1,
            "\(lockedHits) loads while locked, failure \(locked.failure ?? "nil"), \(site.hits - hits) after, \(mounted)")

        let owner = manager.currentProfile, mover = manager.createProfile(name: "SelfTest Easel Cookies", icon: "person")
        for (profile, value) in [(owner, "owner"), (mover, "mover")] {
            let cookie = HTTPCookie(properties: [.name: "easelwho", .value: value, .domain: "127.0.0.1", .path: "/", .expires: Date(timeIntervalSinceNow: 600)])
            if let cookie { await profile.dataStore.httpCookieStore.setCookie(cookie) }
        }
        manager.setProfile(mover.id, for: space)
        if let tab = easelTab() { manager.selectedTabID = tab.id }
        await settle(.seconds(10)) {
            easelTab().map(manager.isShowing) == true && easelTab().flatMap { EaselPages.canvas(over: $0) }?.window?.occlusionState.contains(.visible) == true
        }
        hits = site.hits
        let moved = easelTab().flatMap { EaselPages.canvas(over: $0) }
        if let moved { await service.refresh(moved) }
        record(
            "easel live: a moved easel's capture refreshes as the profile the easel belongs to",
            moved != nil && site.hits == hits + 1 && site.cookies.contains("easelwho=owner") && !site.cookies.contains("easelwho=mover"),
            "canvas \(moved != nil), \(site.hits - hits) loads, sent \(site.cookies)")
        manager.setProfile(owner.id, for: space)
        manager.deleteProfile(mover)
        for cookie in await owner.dataStore.httpCookieStore.allCookies() where cookie.name == "easelwho" {
            await owner.dataStore.httpCookieStore.deleteCookie(cookie)
        }

        let watch = URL(string: "http://127.0.0.1:\(server.port)/watch/v1")!, embed = URL(string: "http://127.0.0.1:\(server.port)/embed/v1")!
        EaselPlayer.trusted.append { $0 == watch ? embed : nil }
        defer { EaselPlayer.trusted.removeLast() }

        if let window = await Scripting.openWindow(incognito: true) {
            let tab = window.newTab(url: nil, opensBar: false)
            tab.webView.loadHTMLString("<p>private</p>", baseURL: EaselPages.url(id))
            await settle(.seconds(5)) { tab.url != nil }
            let view = NSView(frame: tab.webView.bounds)
            tab.webView.addSubview(view)
            await settle(.seconds(5)) { view.window?.occlusionState.contains(.visible) == true }
            let shown = window.isShowing(tab) && EaselPages.id(of: tab.url) != nil && view.window?.occlusionState.contains(.visible) == true
            let embedHits = site.loads(of: "/embed/v1"), played = EaselPages.shared.play(watch, in: view, frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            try? await Task.sleep(for: .seconds(1))
            view.removeFromSuperview()
            record(
                "easel live: a private window never loads it",
                tab.isPrivate && shown && EaselPages.admitted(tab, in: window) == nil && !played && site.loads(of: "/embed/v1") == embedHits,
                "private \(tab.isPrivate), shown \(shown), played \(played), \(site.loads(of: "/embed/v1") - embedHits) loads")
            tab.webView.loadHTMLString("<p>private</p>", baseURL: URL(string: "https://easels.selftest.example/"))
            await settle(.seconds(5)) { tab.url?.scheme == "https" }
            window.selectedTabID = tab.id
            window.captureToEasel()
            let offered = window.canCaptureToEasel(tab), drafted = window.easelCaptureDraft != nil
            window.easelCaptureDraft = nil
            BrowserWindows.shared.window(of: window)?.close()
            record(
                "easel live: Capture to Easel isn't offered for an incognito page", tab.isPrivate && tab.url != nil && !offered && !drafted,
                "private \(tab.isPrivate), page \(tab.url != nil), offered \(offered), drafted \(drafted)")
        } else {
            record("easel live: an incognito window opens", false)
        }

        let png = (try? Data(contentsOf: assets.appendingPathComponent(item().asset ?? ""))) ?? Data()
        let source = EaselLiveSource(
            selector: "#card", crop: CGRect(x: 0, y: 0, width: 200, height: 120), width: 1000, fallback: CGRect(x: 40, y: 40, width: 200, height: 120))
        let added = (0..<12).map { _ in service.addCapture(png, from: url, title: "Live Card", live: source, every: 0, to: id, in: folder) }
        record(
            "easel live: a 13th live capture is refused", added == Array(repeating: true, count: 11) + [false],
            "\(added.filter { $0 }.count) of 12 more taken, last \(added.last ?? true)")

        await testEaselPlayer(manager: manager, space: space, page: page, site: site, watch: watch, folder: folder)
    }

    /// a trusted player's video on an easel, played from a loopback "player" at `watch`
    private static func testEaselPlayer(manager: TabManager, space: Space, page: BrowserTab, site: EaselSite, watch: URL, folder: URL) async {
        guard let service = Addons.easels, let tests: EaselSelfTests = AddonPlugins.shared.service(.easels), let clip = service.create(in: folder)?.id,
            service.addLink(watch, to: clip, in: folder)
        else { return record("easel live: a video card is made", false) }
        func clipTab() -> BrowserTab? { space.tabs.first { $0.easelID == clip } }
        func clipCanvas() -> NSView? { clipTab().flatMap { EaselPages.canvas(over: $0) } }
        func livePlayer() -> EaselPlayer? { clipCanvas().flatMap(EaselPages.shared.player(in:)) }
        func show() async {
            if let tab = clipTab() { manager.selectedTabID = tab.id } else { manager.openEasel(clip) }
            await settle(.seconds(10)) {
                clipTab().map(manager.isShowing) == true && clipCanvas()?.window?.occlusionState.contains(.visible) == true
            }
        }
        func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = []) {
            guard let canvas = clipCanvas(), canvas.window?.makeFirstResponder(canvas) == true,
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            if characters == "z" {
                typeUndoKey()
            } else if flags.contains(.command), !characters.isEmpty {
                _ = canvas.performKeyEquivalent(with: event)
            } else {
                canvas.keyDown(with: event)
            }
        }
        /// a click on item `index`'s picture, on its play glyph unless `spot` picks another point of it, after ⌘↑ brings the top
        /// of the easel into view; whether a player came
        func play(_ index: Int, at spot: (CGRect) -> CGPoint = { CGPoint(x: $0.midX, y: $0.midY) }) async -> Bool {
            key(126, "", .command)
            guard let canvas = clipCanvas(), let frame = tests.playerFrame(ofItem: index, on: canvas) else { return false }
            let at = canvas.convert(spot(frame), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1)
                else { continue }
                type == .leftMouseDown ? canvas.mouseDown(with: event) : canvas.mouseUp(with: event)
            }
            await settle(.seconds(5)) { livePlayer().map { $0.url?.path == "/embed/v1" } ?? true }
            return livePlayer() != nil
        }
        func gone() async -> Bool {
            await settle(.seconds(3)) { livePlayer() == nil }
            return livePlayer() == nil
        }
        let embedHits = { site.loads(of: "/embed/v1") }
        func near(_ a: CGRect, _ b: CGRect?) -> Bool {
            guard let b else { return false }
            return [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)].allSatisfy { abs($0 - $1) <= 0.5 }
        }

        await show()
        try? await Task.sleep(for: .seconds(2))
        record(
            "easel live: a video card loads nothing before play", clipCanvas() != nil && embedHits() == 0 && livePlayer() == nil,
            "canvas \(clipCanvas() != nil), \(embedHits()) loads")

        let store = BrowserCore.shared.profile(of: space).dataStore
        let planted = HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "c", .value: "profile"])
        if let planted { await store.httpCookieStore.setCookie(planted) }
        let blocker = ContentBlocker.shared, blocking = blocker.isEnabled
        blocker.isEnabled = true
        try? await Task.sleep(for: .milliseconds(100))
        await blocker.waitForIdle()
        await blocker.updateLists(force: false)
        // a rule change reloads every open tab, the easel's too, and its reload drops a player
        try? await Task.sleep(for: .milliseconds(500))
        await settle(.seconds(10)) { clipTab()?.isLoading == false && clipCanvas()?.window?.occlusionState.contains(.visible) == true }
        try? await Task.sleep(for: .milliseconds(300))
        let played = await play(0)
        if let player = livePlayer(), let canvas = clipCanvas() {
            let want = tests.playerFrame(ofItem: 0, on: canvas)
            let config = player.configuration
            record(
                "easel live: play shows the embed page over the card, in the app's own web view",
                played && player.url?.path == "/embed/v1" && near(player.frame, want) && player.superview === canvas && canvas.subviews.last !== player
                    && !config.websiteDataStore.isPersistent && config.urlSchemeHandler(forURLScheme: EaselPages.scheme) == nil
                    && config.userContentController.userScripts.isEmpty && config.webExtensionController == nil,
                "\(player.url?.path ?? "nil") at \(player.frame) for \(want ?? .null)")
            await settle(.seconds(15)) { player.title?.contains("fetch=") == true }
            let title = player.title ?? ""
            let kept = await store.httpCookieStore.allCookies().contains { $0.name == "p" && $0.domain == "127.0.0.1" }
            record(
                "easel live: the player sees no profile cookie, can't reach artemis-easel://, gets no camera, mic, location or WebRTC, and its ads are blocked",
                title.contains("fetch=failed") && title.contains("rtc=undefined") && !title.contains("c=profile") && !title.contains("=granted")
                    && ["camera", "mic"].allSatisfy { title.contains("\($0)=NotAllowedError") || title.contains("\($0)=absent") }
                    && (title.contains("location=denied1") || title.contains("location=absent"))
                    && title.contains("ad=blocked") && title.contains("net=ok") && blocker.ruleCount > 0 && !kept && manager.permissionQueue.isEmpty && clipTab()?.pendingDialog == nil,
                "\(title), its cookie kept \(kept), questions \(manager.permissionQueue.count)")
        } else {
            record("easel live: play shows the embed page over the card, in the app's own web view", false, "no player, \(embedHits()) loads")
            record("easel live: the player sees no profile cookie, can't reach artemis-easel://, gets no camera, mic, location or WebRTC, and its ads are blocked", false, "no player")
        }
        if let planted { await store.httpCookieStore.deleteCookie(planted) }

        if let player = livePlayer(), let canvas = clipCanvas() {
            let start = player.frame
            for _ in 0..<4 { key(24, "=", .command) }
            let zoomed = player.frame, zoomedWant = tests.playerFrame(ofItem: 0, on: canvas)
            func pan(_ by: Int32) {
                if let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: by, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                    canvas.scrollWheel(with: scroll)
                }
            }
            pan(120)
            let panned = player.frame, pannedWant = tests.playerFrame(ofItem: 0, on: canvas)
            record(
                "easel live: pan and zoom keep it on the card",
                near(zoomed, zoomedWant) && zoomed.width > start.width && near(panned, pannedWant) && panned.minY > zoomed.minY && player.superview === canvas,
                "\(start) → \(zoomed) → \(panned)")
            pan(-200)
            let roamed = player.frame
            record(
                "easel live: a pan back up moves the card the whole way, and the player stays on it",
                abs(roamed.minY - panned.minY + 200) < 1 && near(roamed, tests.playerFrame(ofItem: 0, on: canvas)), "\(panned) → \(roamed)")
            key(29, "0", .command)
        } else {
            record("easel live: pan and zoom keep it on the card", false, "no player")
            record("easel live: a pan back up moves the card the whole way, and the player stays on it", false, "no player")
        }

        if let player = livePlayer() {
            let tabs = space.tabs.count, downloads = DownloadManager.shared.items.count, embeds = embedHits()
            let scripts = [
                "location = '\(URL(string: "/elsewhere", relativeTo: watch)!.absoluteString)'", "window.open('/elsewhere')",
                "Object.assign(document.body.appendChild(document.createElement('a')), { href: '/elsewhere', download: 'x' }).click()",
                "location = 'http://localhost:\(watch.port ?? 0)/embed/v1'", "location = '?dl=1'",
            ]
            for script in scripts {
                _ = try? await player.evaluateJavaScript(script)
                try? await Task.sleep(for: .milliseconds(300))
            }
            try? await Task.sleep(for: .seconds(2))
            let menu = NSMenu()
            for id in ["Copy", "TogglePictureInPicture", "ToggleFullScreen", "DownloadMediaToDisk", "OpenMediaInNewWindow", "OpenLinkInNewWindow"] {
                menu.addItem(withTitle: id, action: nil, keyEquivalent: "").identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + id)
            }
            if let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: player.window?.windowNumber ?? 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            {
                player.willOpenMenu(menu, with: event)
            }
            let prefs = player.configuration.preferences, pipGetter = Selector(("_allowsPictureInPictureMediaPlayback"))
            let pip = !prefs.responds(to: pipGetter) || prefs.value(forKey: "_allowsPictureInPictureMediaPlayback") as? Bool != false
            record(
                "easel live: the player stays on its page",
                site.loads(of: "/elsewhere") == 0 && space.tabs.count == tabs && DownloadManager.shared.items.count == downloads && player.url?.path == "/embed/v1"
                    && player.url?.host() == "127.0.0.1" && embedHits() - embeds <= 1 && menu.items.map(\.title) == ["Copy"] && !pip,
                "\(site.loads(of: "/elsewhere")) loads elsewhere, \(embedHits() - embeds) embeds, \(space.tabs.count - tabs) tabs, \(DownloadManager.shared.items.count - downloads) downloads, at \(player.url?.absoluteString ?? "nil"), menu \(menu.items.map(\.title)), picture in picture \(pip)")
        } else {
            record("easel live: the player stays on its page", false, "no player")
        }
        blocker.isEnabled = blocking
        try? await Task.sleep(for: .milliseconds(100))
        await blocker.waitForIdle()

        _ = service.addLink(watch, to: clip, in: folder)
        let second = await play(1)
        do {
            let players = clipCanvas()?.subviews.filter { $0 is EaselPlayer } ?? []
            let over = clipCanvas().flatMap { tests.playerFrame(ofItem: 1, on: $0) }
            record(
                "easel live: one player per canvas", second && players.count == 1 && players.first.map { near($0.frame, over) } == true,
                "\(players.count) players, at \(players.first?.frame ?? .null) for \(over ?? .null)")
        }

        weak var escaped = livePlayer()
        key(53, "\u{1b}")
        let stopped = livePlayer() == nil
        await settle(.seconds(5)) { escaped == nil }
        record("easel live: Esc stops it", second && stopped && escaped == nil, "stopped \(stopped), let go \(escaped == nil)")

        let offGlyph = await play(1) { CGPoint(x: $0.minX + 30, y: $0.maxY - 20) }
        key(53, "\u{1b}")
        let offStopped = await gone()
        record("easel live: a click anywhere on a video card's picture plays it, not only on its play button", offGlyph && offStopped, "played \(offGlyph)")

        // card 1 sits under card 0 with the same edges; a ⌘-drag, which never snaps, puts card 0's 5 points to the right.
        // the canvas may recentre after a move, so the cards are measured from each other
        let slip = "easel live: a press on a video's picture that slips a point toward a snap line plays it, and neither moves the card nor adds an undo step"
        if let canvas = clipCanvas(), let window = canvas.window, tests.playerFrame(ofItem: 1, on: canvas) != nil {
            // ⌘Z goes to the key window
            NSApp.activate(ignoringOtherApps: true)
            becomeKey(window)
            await settle { NSApp.isActive && window.isKeyWindow }
            func press(_ index: Int, through travel: [CGSize], flags: NSEvent.ModifierFlags = []) {
                guard let frame = tests.playerFrame(ofItem: index, on: canvas) else { return }
                let steps = [(NSEvent.EventType.leftMouseDown, CGSize.zero)] + travel.map { (NSEvent.EventType.leftMouseDragged, $0) }
                    + [(NSEvent.EventType.leftMouseUp, travel.last ?? .zero)]
                for (type, by) in steps {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: canvas.convert(CGPoint(x: frame.midX + by.width, y: frame.midY + by.height), to: nil),
                        modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else { continue }
                    switch type {
                    case .leftMouseDown: canvas.mouseDown(with: event)
                    case .leftMouseDragged: canvas.mouseDragged(with: event)
                    default: canvas.mouseUp(with: event)
                    }
                }
            }
            /// card 1's picture from card 0's, in view points
            func offset() -> CGSize? {
                guard let a = tests.playerFrame(ofItem: 0, on: canvas), let b = tests.playerFrame(ofItem: 1, on: canvas) else { return nil }
                return CGSize(width: b.minX - a.minX, height: b.minY - a.minY)
            }
            func shifted(_ from: CGSize?, _ to: CGSize?, by dx: CGFloat, _ dy: CGFloat) -> Bool {
                guard let from, let to else { return false }
                return abs(to.width - from.width - dx) < 0.5 && abs(to.height - from.height - dy) < 0.5
            }
            let start = offset()
            press(0, through: [CGSize(width: 5, height: 0)], flags: .command)
            let set = offset()
            press(1, through: [CGSize(width: 1, height: 0)])
            let played = livePlayer() != nil, after = offset()
            key(53, "\u{1b}")
            _ = await gone()
            // with no step from the press, ⌘Z takes back the ⌘-drag
            key(6, "z", .command)
            let undone = offset()
            record(
                slip, shifted(start, set, by: -5, 0) && played && shifted(set, after, by: 0, 0) && shifted(start, undone, by: 0, 0),
                "key \(window.isKeyWindow), played \(played), card 1 from card 0 \(start ?? .zero), ⌘-drag \(set ?? .zero), press \(after ?? .zero), ⌘Z \(undone ?? .zero)")

            // down, where no line is near, so the drag lands where it ends
            press(1, through: [CGSize(width: 0, height: 10), CGSize(width: 0, height: 1)])
            try? await Task.sleep(for: .milliseconds(500))
            let still = livePlayer() == nil, dragged = offset()
            key(6, "z", .command)
            record(
                "easel live: a press on a video's picture that goes past the play distance and back is a drag, and doesn't play",
                still && shifted(undone, dragged, by: 0, 1), "played \(!still), card 1 from card 0 \(undone ?? .zero) → \(dragged ?? .zero)")
        } else {
            record(slip, false, "no cards")
        }

        let deleting = await play(1)
        if let canvas = clipCanvas(), let frame = tests.playerFrame(ofItem: 1, on: canvas),
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: canvas.convert(CGPoint(x: frame.midX, y: frame.minY - 4), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            let menu = canvas.menu(for: event), let delete = menu.items.firstIndex(where: { $0.title == "Delete" })
        {
            menu.performActionForItem(at: delete)
        }
        record("easel live: deleting the card removes it", deleting && livePlayer() == nil, "played \(deleting)")

        let switching = await play(0)
        manager.selectedTabID = page.id
        try? await Task.sleep(for: .seconds(1))
        let switched = await gone()
        await show()
        record("easel live: a tab switch tears it down", switching && switched, "played \(switching)")

        let hiding = await play(0), window = clipCanvas()?.window
        window?.orderOut(nil)
        let hidden = await gone()
        window?.makeKeyAndOrderFront(nil)
        await show()
        record("easel live: a hidden window tears it down", hiding && window != nil && hidden, "played \(hiding)")

        let leaving = await play(0)
        let next = Space(name: "SelfTest Next Door", icon: "circle", profileID: space.profileID)
        manager.spaces.insert(next, at: (manager.spaces.firstIndex { $0 === space } ?? 0) + 1)
        manager.selectSpace(next, animatePosition: false)
        try? await Task.sleep(for: .seconds(1))
        let warm = clipCanvas()?.window != nil, left = await gone()
        manager.selectSpace(space, animatePosition: false)
        manager.spaces.removeAll { $0 === next }
        await show()
        record("easel live: moving to the space next door tears it down", leaving && warm && left, "played \(leaving), still mounted \(warm)")

        let fillers = (0..<12).map { _ in service.addLink(URL(string: "https://artemisbrowser.app/")!, to: clip, in: folder) }.allSatisfy { $0 }
        let scrolling = await play(0)
        for _ in 0..<20 {
            if let canvas = clipCanvas(), let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -4000, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                canvas.scrollWheel(with: scroll)
            }
        }
        let offscreen = await gone()
        record("easel live: off-screen tears it down", fillers && scrolling && offscreen, "played \(scrolling)")

        let locking = await play(0)
        space.requiresUnlock = true
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        let instant = livePlayer() == nil, mounted = clipCanvas()?.window != nil
        let early = clipCanvas().map { EaselPages.shared.play(watch, in: $0, frame: CGRect(x: 0, y: 0, width: 320, height: 180)) } ?? true
        let relocked = await gone(), lockedHits = embedHits()
        _ = await play(0)
        try? await Task.sleep(for: .seconds(1))
        let refused = livePlayer() == nil && embedHits() == lockedHits
        space.requiresUnlock = false
        await show()
        record(
            "easel live: a locked space never loads it, and a relock tears it down", locking && instant && mounted && !early && relocked && refused,
            "played \(locking), at once \(instant), mounted \(mounted), early \(early), torn down \(relocked), refused \(refused)")

        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))
        proxy.excludedDomains = ["127.0.0.1", "localhost"]
        ProfileStore.setProxyConfigurations([proxy], incognito: false, for: space.profileID)
        let proxied = await play(0), held = livePlayer()?.configuration.websiteDataStore
        let atPlay = held?.proxyConfigurations.count ?? -1
        ProfileStore.setProxyConfigurations([], incognito: false, for: space.profileID)
        let off = held?.proxyConfigurations.count ?? -1
        ProfileStore.setProxyConfigurations([proxy, proxy], incognito: false, for: space.profileID)
        let on = held?.proxyConfigurations.count ?? -1, incognito = ProfileStore.makePrivate(parent: space.profileID).proxyConfigurations.count
        ProfileStore.setProxyConfigurations([], incognito: false, for: space.profileID)
        record(
            "easel live: the player goes through its profile's proxy as it changes, where an incognito store still doesn't",
            proxied && atPlay == 1 && off == 0 && on == 2 && incognito == 0, "played \(proxied), at play \(atPlay), off \(off), changed \(on), incognito \(incognito)")
        await show()

        let probe = clipTab().map { EaselPlayer(embed: URL(string: "about:blank")!, tab: $0, space: space) }
        let closing = await play(0)
        weak var closed = livePlayer()
        let shut = clipCanvas()
        if let tab = clipTab() { manager.close(tab) }
        await settle { shut?.window == nil }
        await settle(.seconds(5)) { closed == nil }
        record(
            "easel live: closing the easel tab removes it",
            closing && shut != nil && shut.flatMap(EaselPages.shared.player(in:)) == nil && closed == nil, "played \(closing), let go \(closed == nil)")

        var answered: String?
        if let probe { answered = await vpnAnswer(probe, in: probe, profile: space.profileID) }
        record(
            "easel live: the player answers its profile's VPN proxy with the VPN's own credentials",
            answered == "probeuser", "probe \(probe != nil), answered \(answered ?? "nothing")")
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == clip { manager.archive.remove(entry) }
    }

    /// the user `delegate` answers a VPN proxy's 407 with, while a VPN with credentials is on in `profile`
    private static func vpnAnswer(_ delegate: WKNavigationDelegate, in view: WKWebView, profile: UUID) async -> String? {
        let bridge = ExtensionProxyBridge.shared
        _ = await bridge.handle([
            "artemisCompat": "setting.set", "name": "proxy",
            "value": ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "https", "host": "vpn.selftest.example", "port": 443]]],
        ], from: "selftest", in: profile)
        _ = await bridge.handle(
            ["artemisCompat": "proxy.credentials", "username": "probeuser", "password": "probepass"], from: "selftest", in: profile)
        defer { bridge.release(owner: "selftest", in: profile) }
        let challenge = URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(
                proxyHost: "vpn.selftest.example", port: 443, type: NSURLProtectionSpaceHTTPSProxy, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodHTTPBasic),
            proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: SilentChallengeSender())
        var answered: String?
        delegate.webView?(view, didReceive: challenge) { _, credential in answered = credential?.user }
        return answered
    }

    /// a page that asks for the camera while a live capture pictures it, which no person sees
    private static func testEaselLiveRefusals() async {
        let title = "easel live: a live capture's page that asks for the camera gets none, with nothing asked, and has no WebRTC"
        let site = EaselSite()
        site.state.withLock {
            $0.html = """
                <html><body style="margin:0"><div id="card" style="width:200px;height:120px;background:#d00000"></div><script>
                const report = text => fetch('/report?' + encodeURIComponent(text));
                report('has=' + typeof navigator.mediaDevices + ' rtc=' + typeof RTCPeerConnection);
                try { navigator.mediaDevices.getUserMedia({ video: true }).then(() => report('result=granted'), e => report('result=' + e.name)) }
                catch (e) { report('result=' + e.name) }
                </script></body></html>
                """
        }
        guard let server = site.serve() else { return record(title, false, "the loopback page doesn't serve") }
        defer { close(server.socket) }
        let source = EaselLiveSource(
            selector: "#card", crop: CGRect(x: 0, y: 0, width: 200, height: 120), width: 1000, fallback: CGRect(x: 0, y: 0, width: 200, height: 120))
        let picturing = Task { await PageSnapshot(store: .nonPersistent()).picture(source, at: URL(string: "http://127.0.0.1:\(server.port)/")!) }
        var asked = false
        let started = Date()
        while !site.report.contains("result="), Date().timeIntervalSince(started) < 8 {
            for window in NSApp.windows {
                guard let sheet = window.attachedSheet else { continue }
                asked = true
                window.endSheet(sheet)
            }
            if NSApp.modalWindow != nil {
                asked = true
                NSApp.abortModal()
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        picturing.cancel()
        _ = await picturing.value
        // WebKit holds a hidden page's request until it is shown, so no answer in 8 s passes too
        let report = site.report, answered = report.contains("result=")
        record(
            title, report.contains("rtc=undefined") && !asked && (!answered || report.contains("result=NotAllowedError") || report.contains("result=TypeError")),
            "page reported \(report.isEmpty ? "nothing" : report), asked \(asked)")

        let snapshot = PageSnapshot(store: ProfileStore.dataStore(for: Profile.defaultID))
        let user = await vpnAnswer(snapshot, in: WKWebView(), profile: Profile.defaultID)
        record(
            "easel live: a live capture's hidden page answers its profile's VPN proxy with the VPN's own credentials",
            user == "probeuser", "answered \(user ?? "nothing")")
    }
}
#endif
