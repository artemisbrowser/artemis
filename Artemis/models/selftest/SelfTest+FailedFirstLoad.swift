// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// an imported or restored tab whose first load is refused keeps the address it came with: its row, its address,
    /// the saved session and a reload all still have it
    static func testFailedFirstLoad(manager: TabManager) async {
        guard let served = serveLoopback("<html><title>Fresh</title><body>fresh</body></html>") else {
            return record("failed first load: the page is served", false)
        }
        let start = manager.currentSpace
        defer { manager.selectSpace(start, animatePosition: false) }
        // a page that loaded once, for the state a restored tab carries
        let earlier = URL(string: "http://127.0.0.1:\(served.port)/read")!
        let visited = manager.newTab(url: earlier, select: false)
        await settle { visited.url == earlier && !visited.isLoading }
        let state = visited.webView.interactionState
        manager.close(visited)
        shutdown(served.socket, SHUT_RDWR)
        close(served.socket)
        // a port freed with nothing listening refuses at once; a bound unlistened one drops the SYN
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        close(fd)
        let refused = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/imported")!
        for (kind, title, restoring) in [("imported", "Imported Page", false), ("untitled", "", false), ("restored", "Read Page", true)] {
            let space = manager.createSpace(
                name: "Failed load \(kind)", icon: "circle.fill", appearance: start.appearance, profileID: start.profileID)
            defer { manager.deleteSpace(space) }
            let page = restoring ? earlier : refused
            let tab = BrowserTab(restoring: page, pinned: false)
            tab.adopt(restoredTitle: title)
            if restoring { tab.adopt(interactionState: state) }
            space.tabs.append(tab)
            manager.selectSpace(space, animatePosition: false)
            manager.selectedTabID = tab.id
            await settle(.seconds(10)) { tab.pendingURL == nil && !tab.isLoading && tab.loadError != nil }
            try? await Task.sleep(for: .milliseconds(600))
            let shown = tab.url ?? tab.lastAttemptedURL
            let saved = manager.sessionSnapshot().spaces.first { $0.id == space.id }?.tabs.first { $0.id == tab.id }?.url
            let row = tab.displayTitle
            let field = UrlField.displayText(for: tab)
            let (error, pending, loading) = (tab.loadError != nil, tab.pendingURL != nil, tab.isLoading)
            tab.reload()
            let retried = tab.requestedURL
            let failed = error || restoring
            let ok = failed && shown == page && saved == page.absoluteString && !row.isEmpty
                && (tab.url != nil || retried == page) && field.contains("127.0.0.1")
            record(
                "failed first load: a refused first load leaves an \(kind) tab its address in its row, field, session and reload",
                ok,
                "error \(error), pending \(pending), loading \(loading), "
                    + "url \(tab.url?.absoluteString ?? "nil"), tried \(tab.lastAttemptedURL?.absoluteString ?? "nil"), "
                    + "row '\(row)', field '\(field)', "
                    + "saved \(saved ?? "nil"), reload asks \(retried?.absoluteString ?? "nil")")
            await settle(.seconds(5)) { !tab.isLoading }
            manager.close(tab)
        }
    }
}
#endif
