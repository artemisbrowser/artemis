// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// what reaches the disk when two downloads share a name, a move fails or a write stops halfway
    static func testDownloadSafety(manager: TabManager) async {
        // never answers in time, so WebKit's own callbacks can't race the ones driven here
        guard let stall = LiveLoopback(reply: { _, _ in
            Thread.sleep(forTimeInterval: 60)
            return Data()
        }) else { return record("download safety: a stalled local server", false) }
        defer { stall.close() }
        let disk = FileManager.default, folder = DownloadManager.defaultFolder, shared = DownloadManager.shared
        let tag = UUID().uuidString.prefix(8), earlier = Set(shared.items.map(\.id))
        let tab = manager.newTab(select: false)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(stall.port)/file")!)
        let reply = URLResponse(url: request.url!, mimeType: "text/plain", expectedContentLength: 5, textEncodingName: nil)
        let web = await tab.webView.startDownload(using: request)
        defer {
            web.cancel(nil)
            for item in shared.items where !earlier.contains(item.id) { shared.remove(item) }
            for name in (try? disk.contentsOfDirectory(atPath: folder.path)) ?? [] where name.contains(tag) {
                try? disk.removeItem(at: folder.appendingPathComponent(name))
            }
            manager.close(tab)
        }
        /// a download WebKit has just been told where to write
        func started(_ name: String) -> (item: DownloadItem, partial: URL) {
            tab.webView(tab.webView, contextMenuDidCreateDownload: web)
            let item = shared.items[0]
            var partial = folder
            item.download(web, decideDestinationUsing: reply, suggestedFilename: name) { partial = $0 ?? folder }
            return (item, partial)
        }
        func isMarked(_ file: URL) -> Bool { getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 }

        // both are told where to write before WebKit has made either file
        let winner = started("same-\(tag).txt"), loser = started("same-\(tag).txt")
        try? Data("winner".utf8).write(to: winner.partial)
        loser.item.download(
            web, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotCreateFile), resumeData: nil)
        record("download safety: a failed download lets go of WebKit's", loser.item.state == .failed && !loser.item.holdsDownload)
        winner.item.downloadDidFinish(web)
        let won = winner.item.destination.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        record(
            "download safety: of two downloads of one name, the one that fails leaves the other's file alone",
            winner.partial != loser.partial && winner.item.state == .finished && won == "winner",
            "\(winner.partial.lastPathComponent) \(loser.partial.lastPathComponent) \(winner.item.state) \(won ?? "no file")")

        var bare = 0
        for turn in 0..<10 {
            let (item, partial) = started("marked-\(turn)-\(tag).txt")
            try? Data("hello".utf8).write(to: partial)
            let final = folder.appendingPathComponent("marked-\(turn)-\(tag).txt").path
            let watch = Task.detached(priority: .high) { () -> Bool in
                var wasBare = false
                let end = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < end {
                    if getxattr(final, "com.apple.quarantine", nil, 0, 0, 0) >= 0 { return wasBare }
                    if errno == ENOATTR { wasBare = true }
                }
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
            item.downloadDidFinish(web)
            if await watch.value { bare += 1 }
        }
        record("download safety: a download never has its real name before its quarantine mark", bare == 0, "\(bare) of 10 unmarked")

        let unmoved = started("unmoved-\(tag).txt")
        try? Data("hello".utf8).write(to: unmoved.partial)
        try? disk.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        unmoved.item.downloadDidFinish(web)
        try? disk.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        record(
            "download safety: a download that can't be moved into place shows as failed, its file kept and quarantined",
            unmoved.item.state == .failed && unmoved.item.errorText != nil && unmoved.item.destination == nil
                && unmoved.item.filename == "unmoved-\(tag).txt" && isMarked(unmoved.partial),
            "\(unmoved.item.state) \(unmoved.item.filename) kept \(disk.fileExists(atPath: unmoved.partial.path)) marked \(isMarked(unmoved.partial))")
        let gone = started("gone-\(tag).txt")
        gone.item.downloadDidFinish(web)
        record(
            "download safety: a download whose file is gone when it ends shows as failed",
            gone.item.state == .failed && gone.item.destination == nil, "\(gone.item.state) \(gone.item.filename)")

        let incognito = BrowserTab(configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()))
        var page: WKWebView? = WKWebView(frame: .zero)
        let orphan = await page!.startDownload(using: request)
        page = nil
        await settle { orphan.webView == nil }
        if orphan.webView == nil {
            incognito.webView(incognito.webView, contextMenuDidCreateDownload: orphan)
            record("download safety: a private tab's download is private with its page already gone", shared.items[0].isPrivate)
        } else {
            note("download safety: skipped the private download check (WebKit kept the page alive)")
        }
        orphan.cancel(nil)

        // the first is still being written when the second picks its name
        async let first = shared.save(Data(count: 40 << 20), as: "saved-\(tag).pdf", from: nil, isPrivate: false, in: nil)
        async let second = shared.save(Data(count: 1 << 20), as: "saved-\(tag).pdf", from: nil, isPrivate: false, in: nil)
        let saves = await [first, second]
        let sizes = ((try? disk.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("saved-\(tag)") }
            .map { (try? disk.attributesOfItem(atPath: folder.appendingPathComponent($0).path))?[.size] as? Int ?? -1 }
        record(
            "download safety: two PDFs of one name saved at once are both kept",
            saves == [true, true] && sizes.sorted() == [1 << 20, 40 << 20], "\(saves) \(sizes)")

        guard let site = serveLoopback("<title>paper-\(tag)/a:b</title>Paper") else { return record("download safety: a page to export", false) }
        defer {
            shutdown(site.socket, SHUT_RDWR)
            close(site.socket)
        }
        tab.load(URL(string: "http://127.0.0.1:\(site.port)/")!)
        await settle(.seconds(8)) { tab.displayTitle.hasPrefix("paper-") }
        for kind in [BrowserTab.PageExport.pdf, .webArchive] { await tab.export(kind) }
        let papers = shared.items.filter { $0.filename.hasPrefix("paper-\(tag)") && $0.state == .finished }
        record(
            "download safety: an exported page is saved as a download is, and listed with them",
            Set(papers.map(\.filename)) == ["paper-\(tag)-a-b.pdf", "paper-\(tag)-a-b.webarchive"]
                && papers.allSatisfy { $0.destination.map(isMarked) == true }, "\(papers.map(\.filename))")

        if let bitwarden = await throwawayContext(["permissions": ["clipboardRead", "clipboardWrite"]]) {
            let export = folder.appendingPathComponent("export-\(tag).json"), panel = PasswordManagerBridge.destination
            var isAsked = false
            PasswordManagerBridge.destination = { _ in
                isAsked = true
                return export
            }
            bitwarden.setPermissionStatus(.grantedExplicitly, for: .clipboardWrite)
            let vault = String(repeating: "Fake-Vault ", count: 800_000)
            // a file size limit stands in for a full disk
            signal(SIGXFSZ, SIG_IGN)
            var usual = rlimit()
            getrlimit(RLIMIT_FSIZE, &usual)
            var full = usual
            full.rlim_cur = 4 << 20
            // the alert blocks the main queue, so only a timer in its own mode can end it
            let dismissal = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { if NSApp.modalWindow != nil { NSApp.abortModal() } }
            }
            RunLoop.main.add(dismissal, forMode: .modalPanel)
            setrlimit(RLIMIT_FSIZE, &full)
            _ = await PasswordManagerBridge.handle(
                ["command": "downloadFile", "data": #"{"fileName":"export.json","blobData":"\#(vault)","blobOptions":{"type":"text/plain"}}"#],
                from: bitwarden)
            setrlimit(RLIMIT_FSIZE, &usual)
            dismissal.invalidate()
            PasswordManagerBridge.destination = panel
            let left = (try? disk.attributesOfItem(atPath: export.path))?[.size] as? Int
            record("download safety: a vault export that can't be written whole leaves nothing behind", isAsked && left == nil,
                "asked \(isAsked), left \(left ?? 0) bytes")
        } else {
            record("download safety: an extension for the vault export", false)
        }
    }
}
#endif
