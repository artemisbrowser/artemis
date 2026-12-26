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
    /// a clicked download link through the shelf: it shows while running, settles
    /// finished under its real name with no .download left, and the Dock badge clears
    static func testDownloadShelf(manager: TabManager) async {
        var reversed = ""
        DownloadItem.chooseDestination(for: "photo\u{202E}gpj.command", in: nil) { url, _ in
            reversed = url?.lastPathComponent ?? ""
        }
        DownloadItem.chooseDestination(for: ".\u{202E}gpj.command", in: nil) { url, _ in
            reversed += url?.lastPathComponent ?? ""
        }
        record("downloads: a name loses the bidi controls that could reverse its extension, and the dot that hides it",
            reversed == "photogpj.commandgpj.command", reversed)
        let broken = ["\u{2028}", "\u{2029}", "\u{85}", "\u{0C}"].map { DownloadItem.plainName("invoice.pdf\($0).command") }
        record("downloads: a name loses the line breaks that could push its extension off the label",
            broken.allSatisfy { $0 == "invoice.pdf.command" }, broken.map { $0.unicodeScalars.count.description }.joined(separator: ","))
        var climbed: URL?
        DownloadItem.chooseDestination(for: "../../Library/LaunchAgents/agent:x.plist", in: nil) { url, _ in climbed = url }
        record("downloads: a name with slashes or colons still lands in the downloads folder itself",
            climbed?.standardizedFileURL.deletingLastPathComponent().path == DownloadManager.defaultFolder.standardizedFileURL.path
                && climbed?.lastPathComponent.contains(":") == false,
            climbed?.path ?? "nil")
        let previous = manager.selectedTabID
        let tab = manager.newTab(select: false)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        let name = "artemis-selftest-\(UUID().uuidString.prefix(8)).txt"
        tab.webView.loadHTMLString(
            "<a id=file download=\"\(name)\" href=\"data:text/plain;charset=utf-8,hello\">file</a>",
            baseURL: URL(string: "https://downloads.selftest.example/"))
        try? await Task.sleep(for: .milliseconds(100))
        await settle(.seconds(6)) { !tab.webView.isLoading }
        manager.selectedTabID = tab.id
        let earlier = Set(DownloadManager.shared.items.map(\.id))
        // a page's download needs the user's press in it
        await pressNatively(on: tab.webView)
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('file').click()")
        await settle { DownloadManager.shared.shelf.contains { !earlier.contains($0.id) } }
        guard let item = DownloadManager.shared.shelf.first(where: { !earlier.contains($0.id) }) else {
            // a click on a window that isn't key only activates it, so the download waits on a prompt
            guard tab.webView.window?.isKeyWindow == true else {
                if !manager.permissionQueue.isEmpty { manager.answerPermission(.deny, remember: false) }
                return note("downloads: skipped the shelf checks (the window isn't key)")
            }
            return record("downloads: a new download goes on the shelf", false)
        }
        record("downloads: a new download goes on the shelf", item.filename == "Download" || item.filename == name, item.filename)
        await settle(.seconds(15)) { item.state != .downloading }
        let file = item.destination
        func unfinished() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: DownloadManager.defaultFolder.path)) ?? [])
                .filter { $0.hasPrefix(name) && $0.hasSuffix(".download") }
        }
        record(
            "downloads: it finishes under its real name, nothing left as .download",
            item.state == .finished && file?.lastPathComponent == name
                && unfinished().isEmpty,
            "\(item.state) \(file?.lastPathComponent ?? "nil") \(unfinished())")
        await settle { item.fractionCompleted == 1 }
        record(
            "downloads: a finished download lets go of WebKit's, reads 100 percent and still knows its page",
            !item.holdsDownload && item.fractionCompleted == 1 && item.isFrom(tab.webView),
            "holds \(item.holdsDownload), \(item.fractionCompleted), from its page \(item.isFrom(tab.webView))")
        record("downloads: the Dock badge clears once nothing is running", NSApp.dockTile.badgeLabel == nil,
            NSApp.dockTile.badgeLabel ?? "")
        record("downloads: a finished download stays on the shelf a moment", DownloadManager.shared.shelf.contains { $0.id == item.id })
        DownloadManager.shared.remove(item)
        if let file { try? FileManager.default.removeItem(at: file) }

        // a save that can't write still lands on the shelf, as failed
        let unwritable = Set(DownloadManager.shared.items.map(\.id))
        await DownloadManager.shared.save(
            Data("hello".utf8), as: String(repeating: "n", count: 300) + name, from: nil, isPrivate: false, in: tab.webView)
        await settle { DownloadManager.shared.items.contains { !unwritable.contains($0.id) } }
        let failed = DownloadManager.shared.items.first { !unwritable.contains($0.id) }
        record("downloads: a save that can't write shows as failed", failed?.state == .failed && failed?.errorText != nil,
            failed.map { "\($0.state)" } ?? "nothing")
        if let failed { DownloadManager.shared.remove(failed) }

        // a click that opens the file in a new tab is the user's, so nothing is asked; on a site
        // set to Block, a clicked file shows as blocked on the shelf
        if let server = LiveLoopback(reply: { path, _ in
            let file = path == "/file"
            let head = file
                ? "Content-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"\(name)\""
                : "Content-Type: text/html"
            let body = Data((file ? "hello" : "<a id=new target=_blank href=/file>new</a><a id=dl download href=/file>dl</a>").utf8)
            return Data("HTTP/1.1 200 OK\r\n\(head)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }) {
            defer { server.close() }
            let site = "http://127.0.0.1:\(server.port)"
            let store = manager.currentProfile.sitePermissions
            store.forget(site)
            defer { store.forget(site) }
            let tabs = Set(manager.currentSpace.tabs.map(\.id))
            func click(_ id: String) async -> DownloadItem? {
                tab.load(URL(string: site + "/")!)
                await settle(.seconds(6)) { tab.webView.url?.port == Int(server.port) && !tab.webView.isLoading }
                manager.selectedTabID = tab.id
                let before = Set(DownloadManager.shared.items.map(\.id))
                await pressNatively(on: tab.webView)
                _ = try? await tab.webView.evaluateJavaScript("document.getElementById('\(id)').click()")
                await settle(.seconds(6)) { DownloadManager.shared.items.contains { !before.contains($0.id) } }
                let item = DownloadManager.shared.items.first { !before.contains($0.id) }
                if let item {
                    await settle(.seconds(10)) { item.state != .downloading }
                    DownloadManager.shared.remove(item)
                    if let file = item.destination { try? FileManager.default.removeItem(at: file) }
                }
                return item
            }
            let opened = await click("new")
            record(
                "downloads: a link to a file in a new tab saves it unasked",
                opened?.state == .finished && manager.permissionQueue.isEmpty,
                "\(opened.map { "\($0.state)" } ?? "nothing") asked=\(manager.permissionQueue.count)")
            let left = manager.currentSpace.tabs.filter { !tabs.contains($0.id) }
            record(
                "downloads: the tab a link opened only for a file closes, its opener shown again",
                left.isEmpty && manager.selectedTabID == tab.id, "left \(left.count) opener shown \(manager.selectedTabID == tab.id)")
            for extra in left { manager.close(extra) }

            let menuSPI = NSSelectorFromString("_webView:contextMenuDidCreateDownload:")
            let beforeMenu = Set(DownloadManager.shared.items.map(\.id))
            // handed over in the completion, as the menu does, before WebKit asks the download where to save
            await withCheckedContinuation { (made: CheckedContinuation<Void, Never>) in
                tab.webView.startDownload(using: URLRequest(url: URL(string: site + "/file")!)) { download in
                    tab.webView(tab.webView, contextMenuDidCreateDownload: download)
                    made.resume()
                }
            }
            let menuItem = DownloadManager.shared.items.first { !beforeMenu.contains($0.id) }
            if let menuItem { await settle(.seconds(10)) { menuItem.state != .downloading } }
            let menuFile = menuItem?.destination
            record(
                "downloads: Download Image and Download Linked File from the page's menu save the file",
                tab.responds(to: menuSPI) && menuItem?.state == .finished
                    && menuFile.map { FileManager.default.fileExists(atPath: $0.path) } == true,
                "spi=\(tab.responds(to: menuSPI)) \(menuItem.map { "\($0.state) \($0.filename)" } ?? "nothing")")
            if let menuItem { DownloadManager.shared.remove(menuItem) }
            if let menuFile { try? FileManager.default.removeItem(at: menuFile) }

            store.set(.deny, for: site, .downloads, ephemeral: false)
            let refused = await click("dl")
            record(
                "downloads: a clicked file on a site set to Block shows as blocked",
                refused?.isBlocked == true && manager.permissionQueue.isEmpty,
                refused.map { "\($0.state)" } ?? "nothing")
            while manager.currentPermissionRequest != nil { manager.answerPermission(.deny, remember: false) }
        } else {
            record("downloads: a local server for the click checks", false)
        }

        // WebKit's callbacks driven by hand against a server that never answers, so none race them
        if let stall = LiveLoopback(reply: { _, _ in
            Thread.sleep(forTimeInterval: 20)
            return Data()
        }) {
            defer { stall.close() }
            let request = URLRequest(url: URL(string: "http://127.0.0.1:\(stall.port)/file")!)
            let reply = URLResponse(url: request.url!, mimeType: "text/plain", expectedContentLength: 5, textEncodingName: nil)

            let lateFail = await tab.webView.startDownload(using: request)
            let cancelled = DownloadItem(download: lateFail, filename: "cancel.txt", isPrivate: false)
            cancelled.cancel()
            record(
                "downloads: a cancelled download lets go of WebKit's and still knows its page",
                !cancelled.holdsDownload && cancelled.isFrom(tab.webView))
            cancelled.download(
                lateFail, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost),
                resumeData: nil)
            record(
                "downloads: a failure delivered after cancel keeps the download cancelled",
                cancelled.state == .cancelled && cancelled.errorText == nil,
                "\(cancelled.state) \(cancelled.errorText ?? "nil")")
            var handed: URL? = URL(fileURLWithPath: "/")
            cancelled.download(lateFail, decideDestinationUsing: reply, suggestedFilename: "cancel.txt") { handed = $0 }
            record("downloads: a destination chosen after cancel is refused", handed == nil, handed?.path ?? "nil")

            let lateFinish = await tab.webView.startDownload(using: request)
            let raced = DownloadItem(download: lateFinish, filename: "raced-\(UUID().uuidString.prefix(8)).txt", isPrivate: false)
            var racedPartial: URL?
            raced.download(lateFinish, decideDestinationUsing: reply, suggestedFilename: "raced.txt") { racedPartial = $0 }
            raced.cancel()
            if let racedPartial { try? Data("hello".utf8).write(to: racedPartial) }
            raced.downloadDidFinish(lateFinish)
            record(
                "downloads: a finish landing after cancel stays cancelled and leaves no file",
                racedPartial != nil && raced.state == .cancelled
                    && !FileManager.default.fileExists(atPath: racedPartial?.path ?? "/"),
                "\(raced.state) \(racedPartial?.lastPathComponent ?? "nil")")

            // a private page closed before its download fails still logs the failure as private
            let privateConfig = WKWebViewConfiguration()
            privateConfig.websiteDataStore = .nonPersistent()
            var privatePage: WKWebView? = WKWebView(frame: .zero, configuration: privateConfig)
            let privateDownload = await privatePage!.startDownload(using: request)
            let privateItem = DownloadItem(download: privateDownload, filename: "private.txt", isPrivate: true)
            privatePage = nil
            await settle { privateDownload.webView == nil }
            if privateDownload.webView == nil {
                privateItem.download(
                    privateDownload, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost),
                    resumeData: nil)
                let logged = Diagnostics.recent.last { $0.area == "downloads" }
                record(
                    "downloads: a private download failing after its page closed is logged as private",
                    privateItem.isPrivate && logged?.message == "in a private window", logged?.message ?? "nothing logged")
            } else {
                note("downloads: skipped the private failure log check (WebKit kept the page alive)")
            }
            // two running: each has its own Cancel in Library › Downloads
            var running: [DownloadItem] = []
            for _ in 0..<2 {
                DownloadManager.shared.register(await tab.webView.startDownload(using: request), isPrivate: false)
                running.append(DownloadManager.shared.items[0])
            }
            let shown = (manager.isLibraryOpen, UserDefaults.standard.object(forKey: LibraryMode.storageKey))
            manager.openLibrary(.downloads)
            func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            func cancels(in e: NSObject, depth: Int = 0) -> [NSAccessibilityCustomAction] {
                let own = (ax(e, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).filter { $0.name == "Cancel" }
                guard depth < 60 else { return own }
                return own + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { cancels(in: $0, depth: depth + 1) } ?? [] }
            }
            let content = BrowserWindows.shared.window(of: manager)?.contentView ?? NSView()
            await settle { cancels(in: content).count >= 2 }
            let offered = cancels(in: content).count
            let pressed = cancels(in: content).first.map { $0.handler?() ?? ($0.target?.perform($0.selector) != nil) } ?? false
            await settle { running.contains { $0.state == .cancelled } }
            record(
                "downloads: with two running, Library › Downloads cancels each on its own",
                offered == 2 && pressed && running.filter { $0.state == .cancelled }.count == 1,
                "offered \(offered) pressed \(pressed) \(running.map { "\($0.state)" })")
            for item in running {
                item.cancel()
                DownloadManager.shared.remove(item)
            }
            manager.isLibraryOpen = shown.0
            UserDefaults.standard.set(shown.1, forKey: LibraryMode.storageKey)

            // alone on the shelf, a download of unknown size shows what has arrived
            DownloadManager.shared.clearFinished()
            let unsized = await tab.webView.startDownload(using: request)
            DownloadManager.shared.register(unsized, isPrivate: false)
            let unsizedItem = DownloadManager.shared.items[0]
            unsizedItem.download(unsized, decideDestinationUsing: reply, suggestedFilename: "unsized-\(UUID().uuidString.prefix(8)).zip") { _ in }
            unsized.progress.totalUnitCount = -1
            unsized.progress.completedUnitCount = 5_000_000
            func pill(in e: NSObject, depth: Int = 0) -> String? {
                if (ax(e, "accessibilityLabel") as? String)?.hasPrefix("unsized-") == true { return ax(e, "accessibilityValue") as? String }
                guard depth < 60 else { return nil }
                return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { pill(in: $0, depth: depth + 1) } }.first
            }
            await settle { pill(in: content).map { $0 != "0%" } == true }
            record(
                "downloads: a download of unknown size shows what has arrived, not a 0% that never moves",
                pill(in: content) == ByteCountFormatter.string(fromByteCount: 5_000_000, countStyle: .file), pill(in: content) ?? "no pill")
            unsizedItem.cancel()
            DownloadManager.shared.remove(unsizedItem)
            unsized.cancel(nil)
            for download in [lateFail, lateFinish, privateDownload] { download.cancel(nil) }
        } else {
            record("downloads: a stalled local server for the cancel checks", false)
        }

        // the PDF viewer's download button reaches WebKit's save SPI, not a WKDownload
        let pdfName = "artemis-selftest-\(UUID().uuidString.prefix(8)).pdf"
        let spi = NSSelectorFromString("_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:")
        tab.webView(
            tab.webView, saveDataToFile: Data("%PDF-1.4".utf8), suggestedFilename: pdfName, mimeType: "application/pdf",
            originatingURL: URL(string: "https://downloads.selftest.example/doc.pdf"))
        await settle { DownloadManager.shared.shelf.contains { $0.filename == pdfName } }
        let saved = DownloadManager.shared.shelf.first { $0.filename == pdfName }
        record(
            "downloads: the PDF viewer's download button saves the file to the shelf",
            tab.responds(to: spi) && saved?.state == .finished
                && saved?.destination.map { FileManager.default.fileExists(atPath: $0.path) } == true,
            "spi=\(tab.responds(to: spi)) \(saved.map { "\($0.state)" } ?? "nothing")")
        if let saved {
            DownloadManager.shared.remove(saved)
            if let file = saved.destination { try? FileManager.default.removeItem(at: file) }
        }

        let defaults = UserDefaults.standard
        let picked = defaults.string(forKey: DownloadManager.folderKey)
        defaults.set(FileManager.default.temporaryDirectory.appendingPathComponent("gone-\(UUID().uuidString)").path, forKey: DownloadManager.folderKey)
        let fallback = DownloadManager.folder
        defaults.set(picked, forKey: DownloadManager.folderKey)
        record(
            "downloads: a picked folder that's gone saves to Downloads instead",
            fallback == DownloadManager.defaultFolder, fallback.path)

        let listed = FileManager.default.temporaryDirectory.appendingPathComponent("artemis-listed-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: listed, withIntermediateDirectories: true)
        try? Data("x".utf8).write(to: listed.appendingPathComponent("listed.pdf"))
        try? Data("x".utf8).write(to: listed.appendingPathComponent("running.zip.download"))
        defaults.set(listed.path, forKey: DownloadManager.folderKey)
        let files = await DownloadFile.loadAllOffMain(in: DownloadManager.folder)
        defaults.set(picked, forKey: DownloadManager.folderKey)
        try? FileManager.default.removeItem(at: listed)
        record(
            "downloads: the Library lists the picked folder, each file draggable with its type's icon",
            files.map(\.name) == ["listed.pdf"] && files[0].contentType == .pdf
                && files[0].dragItem.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
            files.map { "\($0.name) \($0.contentType?.identifier ?? "nil") \($0.dragItem.registeredTypeIdentifiers)" }.joined(separator: ", "))
        record(
            "downloads: the Library leaves out the partial file of a download still running",
            !files.contains { $0.name.hasSuffix(".download") }, files.map(\.name).joined(separator: ", "))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("artemis-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = dir.appendingPathComponent("report.txt")
        func partial(_ text: String) -> URL {
            let url = dir.appendingPathComponent("report.txt.download")
            try? Data(text.utf8).write(to: url)
            return url
        }
        try? Data("old".utf8).write(to: report)
        let replaced = try? DownloadItem.place(partial("new"), at: report, replacing: true)
        let kept = try? DownloadItem.place(partial("newer"), at: report, replacing: false)
        func text(_ url: URL?) -> String { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "nil" }
        record(
            "downloads: Replace in the save panel replaces the file, and a chosen folder never overwrites",
            replaced?.lastPathComponent == "report.txt" && text(report) == "new"
                && kept?.lastPathComponent == "report (2).txt" && text(kept) == "newer",
            "\(replaced?.lastPathComponent ?? "nil") \(text(report)) \(kept?.lastPathComponent ?? "nil") \(text(kept))")
        // a name the panel was given while nothing had it, taken by another file before the download ends
        let invoice = dir.appendingPathComponent("invoice.txt")
        let free = DownloadItem.answer(invoice)
        try? Data("first".utf8).write(to: invoice)
        let second = try? DownloadItem.place(partial("second"), at: invoice, replacing: free.picked)
        record(
            "downloads: a name free when the save panel answered never replaces a file that took it since",
            !free.picked && DownloadItem.answer(invoice).picked
                && text(invoice) == "first" && second?.lastPathComponent == "invoice (2).txt",
            "\(free.picked) \(text(invoice)) \(second?.lastPathComponent ?? "nil")")

        let page = manager.newTab(select: false)
        defer { manager.close(page) }
        await navigate(page, to: URL(string: "https://export.selftest.example/")!)
        var exported: [String: Bool] = [:]
        for kind in [BrowserTab.PageExport.pdf, .webArchive] {
            let before = Set((try? FileManager.default.contentsOfDirectory(atPath: DownloadManager.defaultFolder.path)) ?? [])
            await page.export(kind)
            let made = ((try? FileManager.default.contentsOfDirectory(atPath: DownloadManager.defaultFolder.path)) ?? [])
                .filter { !before.contains($0) }
            for name in made {
                let file = DownloadManager.defaultFolder.appendingPathComponent(name)
                exported[name] = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
                try? FileManager.default.removeItem(at: file)
            }
        }
        record(
            "downloads: a page saved as a PDF or web archive is quarantined like any download",
            exported.count == 2 && exported.values.allSatisfy { $0 }, "\(exported)")

        let root = AppStorageLocation.directory.appendingPathComponent("selftest-reach-\(UUID().uuidString.prefix(8))")
        let folder = root.appendingPathComponent("page")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try? Data("document.title = 'reached'".utf8).write(to: root.appendingPathComponent("outside.js"))
        var reached: [Bool] = []
        for quarantined in [false, true] {
            let file = folder.appendingPathComponent("\(quarantined).html")
            try? Data("<script>document.title = 'not'</script><script src=\"../outside.js\"></script>".utf8).write(to: file)
            if quarantined { DownloadItem.quarantine(file, from: nil) }
            page.load(file)
            await settle(.seconds(6)) { !page.webView.isLoading && page.webView.url == file }
            try? await Task.sleep(for: .milliseconds(300))
            reached.append(page.webView.title == "reached")
        }
        record(
            "downloads: a downloaded page opened from disk reads only its own folder",
            reached == [true, false], "local, downloaded reached \(reached)")
    }
}
#endif
