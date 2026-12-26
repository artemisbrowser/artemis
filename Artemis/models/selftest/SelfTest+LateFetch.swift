// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// a request still open as its profile is deleted ends then, and its late reply brings nothing of the jar back
    static func testLateFetch(manager: TabManager) async {
        // a request to `/<n>` is answered once gate n opens
        let gates = (0..<4).map { _ in DispatchSemaphore(value: 0) }
        guard let server = LiveLoopback(reply: { path, _ in
            guard let n = Int(path.dropFirst()), gates.indices.contains(n) else { return Data() }
            gates[n].wait()
            gates[n].signal()
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nSet-Cookie: late=1; Path=/; Max-Age=600"
            return Data("\(head)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nlate".utf8)
        }), let context = await throwawayContext(["host_permissions": ["http://127.0.0.1/*"]])
        else { return record("late fetch: a loopback server and an extension start", false) }
        defer { server.close() }

        let ways: [(String, (Profile, URL) async -> Void)] = [
            ("a cookie-carrying fetch", { profile, url in
                _ = try? await ProfileFetch.send(url, accept: "*/*", withCookies: true, in: profile.id)
            }),
            ("an extension's bridged fetch", { profile, url in
                _ = await ExtensionProxyBridge.performBridgedFetch(["url": url.absoluteString], for: context, in: profile.id)
            }),
            ("a watched page's read", { profile, url in
                let watch = PageWatch(url: url, title: "Late", space: UUID())
                profile.pageWatches.add(watch)
                await PageWatcher.shared.check(watch.id, in: profile)
            }),
            ("an easel's live picture", { profile, url in
                let page = PageSnapshot(store: profile.dataStore)
                EaselPages.shared.adopt(page)
                _ = await page.picture(EaselLiveSource(selector: "body", crop: .zero, width: 800, fallback: .zero), at: url)
            }),
        ]
        for (n, (way, run)) in ways.enumerated() {
            let profile = manager.createProfile(name: "SelfTest Late", icon: "person.fill"), id = profile.id
            let space = Space(name: "SelfTest Late", icon: "star", profileID: id)
            manager.spaces.append(space)
            await profile.dataStore.httpCookieStore.setCookie(HTTPCookie(properties: [
                .domain: "127.0.0.1", .path: "/", .name: "early", .value: "1", .expires: Date(timeIntervalSinceNow: 600),
            ])!)
            func onDisk() async -> Bool { await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id) }
            let before = await onDisk()
            let fetch = Task { await run(profile, URL(string: "http://127.0.0.1:\(server.port)/\(n)")!); return ContinuousClock.now }
            await settle(.seconds(5)) { server.heads.contains { $0.hasPrefix("GET /\(n) ") } }
            let asked = server.heads.contains { $0.hasPrefix("GET /\(n) ") }

            let deleted = ContinuousClock.now
            manager.deleteProfile(profile)
            // past the app's own last try
            await settle(.seconds(14)) { await !onDisk() }
            let gone = await !onDisk(), opened = ContinuousClock.now
            gates[n].signal()
            let ended = await fetch.value
            try? await Task.sleep(for: .seconds(1.5))
            let back = await onDisk()
            let late = back ? await profile.dataStore.httpCookieStore.allCookies().filter { $0.name == "late" }.count : 0
            record(
                "late fetch: \(way) ends as its profile is deleted, and its late reply brings no jar back",
                before && asked && gone && ended < opened && !back,
                "jar before \(before), asked \(asked), gone \(gone) at \(deleted.duration(to: opened)), "
                    + "fetch ended at \(deleted.duration(to: ended)), jar after the reply \(back) with \(late) of its cookies")
            manager.deleteSpace(space)
            if back { ProfileStore.destroy(id) }
        }
    }
}
#endif
