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
        await settle { tab.webView.window != nil }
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
        record(
            "downloads: it finishes under its real name, nothing left as .download",
            item.state == .finished && file?.lastPathComponent == name
                && !FileManager.default.fileExists(atPath: (file?.path ?? "") + ".download"),
            "\(item.state) \(file?.lastPathComponent ?? "nil")")
        record("downloads: the Dock badge clears once nothing is running", NSApp.dockTile.badgeLabel == nil,
            NSApp.dockTile.badgeLabel ?? "")
        record("downloads: a finished download stays on the shelf a moment", DownloadManager.shared.shelf.contains { $0.id == item.id })
        DownloadManager.shared.remove(item)
        for path in [file?.path, file.map { $0.path + ".download" }] {
            if let path { try? FileManager.default.removeItem(atPath: path) }
        }

        // a save that can't write still lands on the shelf, as failed
        let unwritable = Set(DownloadManager.shared.items.map(\.id))
        DownloadManager.shared.save(Data("hello".utf8), as: "missing-\(UUID().uuidString.prefix(8))/\(name)", from: nil, in: tab.webView)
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
            for extra in manager.currentSpace.tabs where !tabs.contains(extra.id) { manager.close(extra) }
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
            let cancelled = DownloadItem(download: lateFail, filename: "cancel.txt")
            cancelled.cancel()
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
            let raced = DownloadItem(download: lateFinish, filename: "raced-\(UUID().uuidString.prefix(8)).txt")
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

            // a rename that fails leaves the file under its .download name: it is still quarantined
            let stuck = await tab.webView.startDownload(using: request)
            let unmoved = DownloadItem(download: stuck, filename: "stuck-\(UUID().uuidString.prefix(8)).app")
            var stuckPartial: URL?
            unmoved.download(stuck, decideDestinationUsing: reply, suggestedFilename: "stuck.app") { stuckPartial = $0 }
            let folder = DownloadManager.defaultFolder
            if let stuckPartial, (try? Data("hello".utf8).write(to: stuckPartial)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
                unmoved.downloadDidFinish(stuck)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            }
            let kept = unmoved.destination
            let marked = (try? kept?.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties
            record(
                "downloads: a file the rename left behind is still quarantined",
                kept != nil && kept == stuckPartial && marked?[kLSQuarantineTypeKey as String] as? String
                    == kLSQuarantineTypeWebDownload as String,
                "\(kept?.lastPathComponent ?? "nil") \(marked.map { "\($0.count) keys" } ?? "unmarked")")
            if let kept { try? FileManager.default.removeItem(at: kept) }

            // a private page closed before its download fails still logs the failure as private
            let privateConfig = WKWebViewConfiguration()
            privateConfig.websiteDataStore = .nonPersistent()
            var privatePage: WKWebView? = WKWebView(frame: .zero, configuration: privateConfig)
            let privateDownload = await privatePage!.startDownload(using: request)
            let privateItem = DownloadItem(download: privateDownload, filename: "private.txt")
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
            for download in [lateFail, lateFinish, stuck, privateDownload] { download.cancel(nil) }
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
        defaults.set(listed.path, forKey: DownloadManager.folderKey)
        let files = await DownloadFile.loadAllOffMain(in: DownloadManager.folder)
        defaults.set(picked, forKey: DownloadManager.folderKey)
        try? FileManager.default.removeItem(at: listed)
        record(
            "downloads: the Library lists the picked folder, each file draggable with its type's icon",
            files.map(\.name) == ["listed.pdf"] && files[0].contentType == .pdf
                && files[0].dragItem.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
            files.map { "\($0.name) \($0.contentType?.identifier ?? "nil") \($0.dragItem.registeredTypeIdentifiers)" }.joined(separator: ", "))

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
