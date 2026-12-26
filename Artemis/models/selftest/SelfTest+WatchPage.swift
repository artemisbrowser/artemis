// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import os
import SwiftUI
import WebKit

extension SelfTest {
    /// a loopback page whose text the test changes between checks, and how often it was fetched
    private final class WatchedSite: Sendable {
        let state = OSAllocatedUnfairLock(initialState: (html: "", hits: 0))
        var hits: Int { state.withLock { $0.hits } }

        func serve(html: String) { state.withLock { $0.html = html } }

        /// the price in static markup; the seats line written by script after load
        func show(price: String, seats: Int, time: String) {
            state.withLock {
                $0.html = """
                    <html><head><title>Concert Tickets</title></head><body style="font:16px -apple-system;margin:0;color:#222;background:#fff">
                    <header style="padding:14px 32px;background:#f3f1ec"><b>City Hall Box Office</b></header>
                    <main style="padding:24px 32px"><h1>Night Show</h1><p id="price" style="font-size:22px">\(price)</p>
                    <p id="seats"></p><p>Doors at 7.</p><small>Updated \(time)</small></main>
                    <p id="ad" hidden></p><script src="https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
                      onload="ad.textContent = 'loaded'" onerror="ad.textContent = 'blocked'"></script>
                    <p id="rtc" hidden></p><script>rtc.textContent = typeof RTCPeerConnection</script>
                    <script>setTimeout(() => document.getElementById('seats').textContent = 'Seats left: \(seats)', 300)</script>
                    </body></html>
                    """
            }
        }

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
            guard bound, listen(fd, 8) == 0 else {
                close(fd)
                return nil
            }
            Thread.detachNewThread { [state] in
                while true {
                    let client = accept(fd, nil, nil)
                    guard client >= 0 else { return }
                    var request = [UInt8](repeating: 0, count: 4096)
                    let n = read(client, &request, request.count)
                    let isPage = n > 0 && String(decoding: request.prefix(n), as: UTF8.self).hasPrefix("GET / ")
                    let body = isPage ? Data(state.withLock { $0.hits += 1; return $0.html }.utf8) : Data()
                    let reply = Data("HTTP/1.1 \(isPage ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
                    _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
                    close(client)
                }
            }
            return (fd, UInt16(bigEndian: address.sin_port))
        }
    }

    /// the Zap picker run for a watch, clicking `selector` as a person would
    private static func pickForWatch(_ selector: String, manager: TabManager) async -> ZapPick? {
        guard let draft = manager.watchDraft else { return nil }
        manager.pickWatchedPart()
        await settle(.seconds(5)) {
            (try? await draft.tab.webView.evaluateJavaScript(
                "typeof window.zapStop", in: nil, contentWorld: PageWatcher.world) as? String) == "function"
        }
        _ = try? await draft.tab.webView.callAsyncJavaScript(
            """
            const box = document.querySelector(s).getBoundingClientRect();
            for (const type of ['mousemove', 'click']) window.dispatchEvent(new MouseEvent(type,
              { clientX: box.left + 4, clientY: box.top + 4, bubbles: true, cancelable: true }))
            """, arguments: ["s": selector], in: nil, contentWorld: PageWatcher.world)
        await settle(.seconds(5)) { !draft.isPicking }
        return draft.pick
    }

    static func testWatchPage(manager: TabManager) async {
        record(
            "watch: clock times and “n minutes ago” are churn, numbers count",
            PageWatchText.key("Updated 12:01 pm, 3 minutes ago: $10") == PageWatchText.key("Updated 12:07 pm, 9 minutes ago: $10")
                && PageWatchText.key("$10") != PageWatchText.key("$8"))
        let change = PageWatchText.change(from: "Tickets: Sold out. Back soon", to: "Tickets: On sale now. Back soon")
        record("watch: a change reads old → new in a few words", change == "Sold out. → On sale now.", change)

        let site = WatchedSite()
        site.show(price: "$40", seats: 12, time: "10:01")
        guard let server = site.serve() else { return record("watch: the loopback page serves", false) }
        let url = URL(string: "http://127.0.0.1:\(server.port)/")!
        let profile = manager.currentProfile, store = profile.pageWatches, home = manager.currentSpace
        let space = Space(name: "SelfTest Watch", icon: "eye", profileID: profile.id)
        manager.spaces.append(space)
        let seats = PageWatch(url: url, title: "Concert Tickets", space: space.id, selector: "#seats", part: "Seats")
        let whole = PageWatch(url: url, title: "Concert Tickets", space: space.id)
        store.add(seats)
        store.add(whole)
        let watcher = PageWatcher.shared
        defer {
            close(server.socket)
            store.remove(seats.id)
            store.remove(whole.id)
            manager.endWatchDraft()
            manager.selectSpace(home)
            manager.deleteSpace(space)
        }
        func text(_ id: PageWatch.ID) -> String? { store.watches.first { $0.id == id }?.text }

        let posted = watcher.recorded.count
        await watcher.check(seats.id, in: profile)
        await watcher.check(whole.id, in: profile)
        record(
            "watch: the first read sets the baseline, a scripted part included, and posts nothing",
            text(seats.id) == "Seats left: 12" && text(whole.id)?.contains("$40") == true && watcher.recorded.count == posted,
            "\(text(seats.id) ?? "nil") | \(text(whole.id) ?? "nil") | \(site.hits) hits")

        let ad = PageWatch(url: url, title: "Concert Tickets", space: space.id, selector: "#ad")
        store.add(ad)
        let blocker = ContentBlocker.shared, wasEnabled = blocker.isEnabled
        func settleBlocker() async {
            try? await Task.sleep(for: .milliseconds(100))
            await blocker.waitForIdle()
        }
        blocker.isEnabled = true
        await settleBlocker()
        await blocker.updateLists(force: false)
        await watcher.check(ad.id, in: profile)
        record(
            "watch: a read blocks what a tab would, here a listed ad script",
            blocker.ruleCount > 0 && text(ad.id) == "blocked", "\(text(ad.id) ?? "nil"), \(blocker.ruleCount) rules")
        store.remove(ad.id)
        // a socket that accepts and never answers, so the first redirect is still waiting when the second comes
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(silent) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(silent, $0, length) == 0 && listen(silent, 8) == 0 && getsockname(silent, $0, &length) == 0 }
        }
        site.serve(html: """
            <main>Settled</main><script>
            const slow = 'http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/';
            if (!sessionStorage.sent) {
              sessionStorage.sent = 1; new Image().src = slow; location.href = slow; setTimeout(() => location.reload(), 300);
            }
            </script>
            """)
        let moving = PageWatch(url: url, title: "Concert Tickets", space: space.id)
        store.add(moving)
        await watcher.check(moving.id, in: profile)
        record("watch: a page that sends the reader on twice before it finishes is still read",
            text(moving.id) == "Settled", text(moving.id) ?? "nil")
        store.remove(moving.id)
        site.show(price: "$40", seats: 12, time: "10:01")
        let rtc = PageWatch(url: url, title: "Concert Tickets", space: space.id, selector: "#rtc")
        store.add(rtc)
        await watcher.check(rtc.id, in: profile)
        record("watch: a read has no WebRTC, whose sockets would skip a VPN extension's proxy",
            text(rtc.id) == "undefined", text(rtc.id) ?? "nil")
        store.remove(rtc.id)
        blocker.isEnabled = wasEnabled
        await settleBlocker()

        site.show(price: "$40", seats: 12, time: "10:07")
        await watcher.check(seats.id, in: profile)
        await watcher.check(whole.id, in: profile)
        record(
            "watch: unchanged text, or a new clock time only, posts nothing", watcher.recorded.count == posted,
            "\(watcher.recorded.dropFirst(posted).map(\.body))")

        site.show(price: "$32", seats: 4, time: "10:07")
        await watcher.check(seats.id, in: profile)
        let part = watcher.recorded.dropFirst(posted).map { "\($0.title): \($0.body)" }
        await watcher.check(whole.id, in: profile)
        let all = watcher.recorded.dropFirst(posted).map { "\($0.title): \($0.body)" }
        record(
            "watch: a changed part posts once, with the old and new text",
            part == ["Concert Tickets: 12 → 4"] && all.count == 2 && all.last?.contains("$40") == true
                && all.last?.contains("$32") == true,
            "\(all)")

        _ = watcher.respond(to: "watch/\(seats.id.uuidString)/x", clicked: true)
        await settle(.seconds(10)) { space.tabs.contains { $0.url == url && !$0.webView.isLoading } }
        let opened = space.tabs.first { $0.url == url }
        record(
            "watch: clicking the notification opens the page in the watch's space",
            opened != nil && manager.selectedTabID == opened?.id, "\(space.tabs.map { $0.url ?? $0.pendingURL })")
        if let opened {
            record("watch: a watched page's tab is marked", PageWatcher.isWatched(opened))
            await testWatchedRows(store, opened, seats: seats.id, whole: whole.id, in: profile)
            record(
                "watch: Watch for Changes is offered for the page", manager.watchableSpace(for: opened) === space)
            manager.watchForChanges()
            let pick = await pickForWatch("#price", manager: manager)
            record(
                "watch: the Zap picker picks the part to watch", pick?.selector == "#price" && pick?.name.contains("$32") == true,
                "\(pick.map { "\($0.selector) = \($0.name)" } ?? "none")")
            manager.endWatchDraft()

            space.requiresUnlock = true
            let hits = site.hits
            await watcher.check(seats.id, in: profile)
            record(
                "watch: a locked space's watch neither reads nor offers",
                site.hits == hits && manager.watchableSpace(for: opened) == nil, "\(site.hits - hits) reads")
            await testWatchBehindLock(store, url: url, locked: space, watch: seats.id, reads: { site.hits }, manager: manager)
            SpaceLock.shared.requireUnlock(for: space)
        }

        let incognito = BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()))
        incognito.webView.loadHTMLString("<p>private</p>", baseURL: URL(string: "https://watch.selftest.example/"))
        await settle(.seconds(5)) { incognito.url != nil }
        record(
            "watch: an incognito page can't be watched",
            incognito.url != nil && manager.watchableSpace(for: incognito) == nil, "\(incognito.url?.absoluteString ?? "no page")")

        store.remove(seats.id)
        let hits = site.hits
        await watcher.check(seats.id, in: profile)
        record("watch: a removed watch stops checking", site.hits == hits && text(seats.id) == nil)
        store.remove(whole.id)
        record("watch: with no watch left the tab is unmarked", opened.map(PageWatcher.isWatched) == false)
    }

    /// the watch longest due is in a locked space, and a later one in an open space
    private static func testWatchBehindLock(
        _ store: PageWatchStore, url: URL, locked: Space, watch held: PageWatch.ID, reads: () -> Int, manager: TabManager
    ) async {
        let open = Space(name: "SelfTest Watch Open", icon: "eye", profileID: locked.profileID)
        manager.spaces.append(open)
        var free = PageWatch(url: url, title: "Concert Tickets", space: open.id)
        free.checked = Date(timeIntervalSinceNow: -86_400)
        store.add(free)
        store.update(held) { $0.checked = nil }
        defer {
            store.remove(free.id)
            manager.deleteSpace(open)
        }
        func checked(_ id: PageWatch.ID) -> Date? { store.watches.first { $0.id == id }?.checked }
        let stale = free.checked, before = reads()
        PageWatcher.shared.tick()
        await settle(.seconds(10)) { checked(free.id) != stale }
        PageWatcher.shared.tick()
        try? await Task.sleep(for: .milliseconds(500))
        let whileLocked = reads() - before, heldBack = checked(held) == nil
        record(
            "watch: one in a locked space doesn't hold up the others, and is itself left unread",
            checked(free.id) != stale && whileLocked == 1 && heldBack, "\(whileLocked) reads, the locked one read \(!heldBack)")
        locked.requiresUnlock = false
        PageWatcher.shared.tick()
        await settle(.seconds(10)) { checked(held) != nil }
        record("watch: and it is read again once its space is open", checked(held) != nil && reads() == before + whileLocked + 1)
        locked.requiresUnlock = true
    }

    /// a finished check reruns no sidebar row; a watch that comes or goes reruns them
    private static func testWatchedRows(
        _ store: PageWatchStore, _ tab: BrowserTab, seats: PageWatch.ID, whole: PageWatch.ID, in profile: Profile
    ) async {
        func rows(_ work: () async -> Void) async -> Int {
            await Bench.bodies {
                await work()
                try? await Task.sleep(for: .milliseconds(400))
            }["TabRow"] ?? 0
        }
        try? await Task.sleep(for: .seconds(1))
        let before = store.watches.first { $0.id == seats }?.checked
        let checked = await rows { await PageWatcher.shared.check(seats, in: profile) }
        let after = store.watches.first { $0.id == seats }?.checked
        record("watch: a finished check reruns no sidebar row", checked == 0 && before != after, "\(checked) rows")

        let kept = store.watches.filter { [seats, whole].contains($0.id) }
        guard kept.count == 2 else { return record("watch: both watches are kept", false, "\(kept.count)") }
        let one = await rows { store.remove(kept[0].id) }
        record("watch: a page still watched keeps its mark", one == 0 && PageWatcher.isWatched(tab), "\(one) rows")
        let gone = await rows { store.remove(kept[1].id) }
        record("watch: the last watch's end unmarks the row", gone > 0 && !PageWatcher.isWatched(tab), "\(gone) rows")
        let back = await rows { kept.forEach(store.add) }
        record("watch: a new watch marks the row", back > 0 && PageWatcher.isWatched(tab), "\(back) rows")
    }

    /// `watchpageshots`: the sheet with a part picked, the Settings list and the notification, Light then Dark
    static func stageWatchPageShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
            .appending(path: "watchpageshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("watch shots: a window", false) }
        var missed: [String] = []
        func shoot(_ target: NSWindow, _ name: String) {
            let image = createImage?(.null, 1 << 3, CGWindowID(target.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil { missed.append(name) }
        }

        let site = WatchedSite()
        site.show(price: "$40", seats: 12, time: "10:01")
        guard let server = site.serve() else { return record("watch shots: the loopback page serves", false) }
        let url = URL(string: "http://127.0.0.1:\(server.port)/")!
        let profile = manager.currentProfile, store = profile.pageWatches
        let (home, frame, collapsed) = (manager.currentSpace, window.frame, manager.isSidebarCollapsed)
        let space = manager.createSpace(
            name: "Tickets", icon: "ticket.fill", appearance: SpacePreset.all[2].appearance, profileID: profile.id)
        manager.selectSpace(space, animatePosition: false)
        let tab = manager.newTab(url: url, select: true, in: space, opensBar: false)
        let before = Set(store.watches.map(\.id))
        defer {
            close(server.socket)
            for watch in store.watches where !before.contains(watch.id) { store.remove(watch.id) }
            manager.endWatchDraft()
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
        await settle(.seconds(10)) { tab.url == url && !tab.webView.isLoading }
        let watches = [
            PageWatch(url: url, title: "Concert Tickets", space: space.id, selector: "#price", part: "Paragraph “$40”", every: .fiveMinutes),
            PageWatch(url: URL(string: "https://shop.example/kettle")!, title: "Copper Kettle", space: space.id, selector: "#stock", part: "Stock “Sold out”"),
            PageWatch(url: URL(string: "https://news.example/")!, title: "Morning News", space: space.id, every: .day, paused: true),
        ]
        for watch in watches { store.add(watch) }
        await PageWatcher.shared.check(watches[0].id, in: profile)
        site.show(price: "$32", seats: 4, time: "10:07")
        let posted = PageWatcher.shared.recorded.count
        await PageWatcher.shared.check(watches[0].id, in: profile)
        let note = PageWatcher.shared.recorded.dropFirst(posted).first
        record("watch shots: a change was recorded to show", note != nil, note.map { "\($0.title): \($0.body)" } ?? "")

        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
            manager.watchForChanges()
            let pick = await pickForWatch("#price", manager: manager)
            if pick == nil { missed.append("pick-\(look)") }
            try? await Task.sleep(for: .seconds(1.5))
            shoot(window, "watch-sheet-\(look)")
            manager.endWatchDraft()

            SettingsSpotlight.shared.reveal(.pageWatches)
            let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
            await settle(.seconds(10)) { settings() != nil }
            try? await Task.sleep(for: .seconds(2.5))
            if let settings = settings() { shoot(settings, "watch-list-\(look)") } else { missed.append("settings-\(look)") }
            settings()?.performClose(nil)

            let banner = NSHostingView(
                rootView: HStack(alignment: .top, spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(note?.title ?? "").font(.system(size: 13, weight: .semibold))
                        Text("127.0.0.1").font(.system(size: 13))
                        Text(note?.body ?? "").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(width: 344)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                .padding(24))
            let stand = NSWindow(
                contentRect: NSRect(origin: .zero, size: banner.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            stand.appearance = NSApp.appearance
            stand.contentView = banner
            stand.setFrameOrigin(window.frame.origin)
            stand.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            shoot(stand, "watch-notification-\(look)")
            stand.orderOut(nil)
        }
        record("watch shots: the sheet, the list and the notification in Light and Dark", missed.isEmpty, "missed \(missed)")
    }
}
#endif
