// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a deleted profile's site data goes while something still holds its page, and nobody else's does
    static func testJarErase(manager: TabManager) async {
        guard let server = LiveLoopback(reply: { path, _ in JarFixture.reply(path) }) else {
            return record("jar erase: a loopback server starts", false)
        }
        defer { server.close() }
        let anchor = manager.currentSpace
        func make(_ name: String) async -> (profile: Profile, page: WKWebView) {
            let profile = manager.createProfile(name: "SelfTest \(name)", icon: "person.fill")
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = profile.dataStore
            let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: configuration)
            page.load(URLRequest(url: URL(string: "http://localhost:\(server.port)/")!))
            await settle(.seconds(10)) { page.title == "stored" }
            await settle(.seconds(10)) { JarFixture.found(in: profile.id).isSuperset(of: JarFixture.kinds) }
            return (profile, page)
        }
        func cookies(_ page: WKWebView) async -> [String] {
            await page.configuration.websiteDataStore.httpCookieStore.allCookies().map(\.value)
        }
        let kept = await make("Kept")

        var ways: [(String, (Profile) -> Void)] = [("deleting a profile here", { manager.deleteProfile($0) })]
        for (way, delete) in ways {
            let gone = await make("Gone"), id = gone.profile.id
            let before = JarFixture.found(in: id), hadCookies = await cookies(gone.page)
            delete(gone.profile)
            _ = gone.page.perform(Selector(("_close")))
            await settle(.seconds(4)) { JarFixture.found(in: id).isEmpty }
            let after = JarFixture.found(in: id), left = await cookies(gone.page)
            let held = await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id)
            record(
                "jar erase: \(way) empties its jar while a page still holds it",
                manager.core.profile(id) == nil && before.isSuperset(of: JarFixture.kinds) && after.isEmpty
                    && hadCookies == [JarFixture.cookie] && left.isEmpty && held,
                "before \(before.sorted()) \(hadCookies.count) cookies, after \(after.sorted()) \(left.count), held \(held)")
        }

        let jar = await cookies(kept.page)
        let local = try? await kept.page.evaluateJavaScript("localStorage.x") as? String
        let still = JarFixture.found(in: kept.profile.id)
        record(
            "jar erase: another profile keeps its cookies, storage and workers",
            jar == [JarFixture.cookie] && local == JarFixture.marker + "LOCAL" && still.isSuperset(of: JarFixture.kinds),
            "cookies \(jar), local \(local ?? "nil"), on disk \(still.sorted())")

        let space = manager.createSpace(name: "Jar", icon: "star", appearance: SpaceAppearance(), profileID: kept.profile.id)
        manager.selectSpace(anchor)
        // one turn's changes undo together
        try? await Task.sleep(for: .milliseconds(300))
        manager.deleteSpace(space)
        try? await Task.sleep(for: .seconds(2))
        manager.undo.undo()
        let back = manager.spaces.first { $0.id == space.id }
        let undone = JarFixture.found(in: kept.profile.id)
        record(
            "jar erase: a space ⌘Z brings back still has its site data",
            back?.profileID == kept.profile.id && undone.isSuperset(of: JarFixture.kinds),
            "back \(back != nil), on disk \(undone.sorted())")

        ProfileStore.destroy(kept.profile.id)
        try? await Task.sleep(for: .seconds(3))
        let used = JarFixture.found(in: kept.profile.id)
        record("jar erase: a jar a profile still uses is left alone", used.isSuperset(of: JarFixture.kinds), "on disk \(used.sorted())")

        if let back { manager.deleteSpace(back) }
        _ = kept.page.perform(Selector(("_close")))
        manager.deleteProfile(kept.profile)
    }
}

/// a page that stores a marker each way a site can, and a search of a jar's files for them
private nonisolated enum JarFixture {
    static let marker = "madeupmarker7319"
    static let cookie = marker + "COOKIE"
    /// those WebKit writes at once; the cookie file is written when its network process ends
    static let kinds: Set<String> = ["LOCAL", "IDB", "CACHE", "WORKER"]

    static func reply(_ path: String) -> Data {
        let worker = "/*\(marker)WORKER*/self.addEventListener('install', () => self.skipWaiting())"
        let page = """
            <script>(async () => {
              document.cookie = 'c=\(cookie); max-age=99999'; localStorage.x = '\(marker)LOCAL'
              await new Promise(done => { const r = indexedDB.open('d')
                r.onupgradeneeded = () => r.result.createObjectStore('s')
                r.onsuccess = () => { const t = r.result.transaction('s', 'readwrite')
                  t.objectStore('s').put('\(marker)IDB', 'k'); t.oncomplete = done } })
              await (await caches.open('c')).put('/x', new Response('\(marker)CACHE'))
              await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready
              document.title = 'stored' })()</script>
            """
        let isWorker = path.hasPrefix("/sw.js"), body = isWorker ? worker : page
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/\(isWorker ? "javascript" : "html")\r\nCache-Control: no-store"
        return Data("\(head)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
    }

    /// the kinds of marker in any file of this lab bundle's jar
    static func found(in id: UUID) -> Set<String> {
        let folder = "WebKit/\(Bundle.main.bundleIdentifier ?? "?")/WebsiteDataStore/\(id.uuidString.lowercased())"
        var out: Set<String> = []
        for case let file as URL in FileManager.default.enumerator(
            at: .libraryDirectory.appending(path: folder), includingPropertiesForKeys: nil) ?? .init() {
            guard let data = try? Data(contentsOf: file) else { continue }
            for kind in kinds {
                let forms = [String.Encoding.utf8, .utf16LittleEndian].compactMap { (marker + kind).data(using: $0) }
                if forms.contains(where: { data.range(of: $0) != nil }) { out.insert(kind) }
            }
        }
        return out
    }
}
#endif
