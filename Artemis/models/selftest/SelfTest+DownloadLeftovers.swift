// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// what a quit, a crash or the last incognito window's close leaves of downloads
    static func testDownloadLeftovers(manager: TabManager) async {
        let disk = FileManager.default, folder = DownloadManager.defaultFolder, shared = DownloadManager.shared
        let tag = String(UUID().uuidString.prefix(8)), earlier = Set(shared.items.map(\.id)), before = Set(names())
        let head = "200 OK\r\nContent-Disposition: attachment; filename=left-\(tag).bin"
        guard let slow = serveLoopback(String(repeating: "x", count: 400_000), type: "application/octet-stream", status: head, trickle: 12) else {
            return record("download leftovers: a slow local server", false)
        }
        defer {
            shutdown(slow.socket, SHUT_RDWR)
            close(slow.socket)
            for item in shared.items where !earlier.contains(item.id) {
                item.cancel()
                shared.remove(item)
            }
            for name in names() where !before.contains(name) { try? disk.removeItem(at: folder.appendingPathComponent(name)) }
        }
        func names() -> [String] { (try? disk.contentsOfDirectory(atPath: folder.path)) ?? [] }
        func write(_ name: String, in folder: URL = folder) -> URL {
            let file = folder.appendingPathComponent(name)
            try? Data("kept".utf8).write(to: file)
            return file
        }
        func exists(_ file: URL) -> Bool { (try? disk.attributesOfItem(atPath: file.path)) != nil }
        func listed() -> [String] {
            AppStorageLocation.enqueueDurableNow {}
            return (try? JSONDecoder().decode([UnfinishedDownloads.Entry].self, from: Data(contentsOf: UnfinishedDownloads.list)))?.map(\.path) ?? []
        }
        // handed over in the completion: WebKit cancels a download it finds without a delegate
        func start(in tab: BrowserTab) async -> DownloadItem {
            await withCheckedContinuation { (made: CheckedContinuation<Void, Never>) in
                tab.webView.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:\(slow.port)/")!)) { web in
                    tab.webView(tab.webView, contextMenuDidCreateDownload: web)
                    made.resume()
                }
            }
            return shared.items[0]
        }

        let tab = manager.newTab(select: false), incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: manager.currentProfile)
        defer {
            incognito.windowWillClose()
            manager.close(tab)
        }
        let open = await start(in: tab)
        await settle(.seconds(30)) { !listed().isEmpty }
        let unfinished = names().filter { !before.contains($0) }, list = listed()
        record(
            "download leftovers: a running download's unfinished file is listed for the next launch",
            unfinished.count == 1 && list.map { ($0 as NSString).lastPathComponent } == unfinished, "\(unfinished) listed \(list.count)")
        let hidden = await start(in: incognito.newTab(url: nil, select: false))
        await settle(.seconds(30)) { names().count == before.count + 2 }
        try? await Task.sleep(for: .seconds(1))
        let nameless = names().filter { !before.contains($0) && !unfinished.contains($0) }
        record(
            "download leftovers: a private download's unfinished file has a name that says nothing, and is never listed",
            hidden.isPrivate && nameless.count == 1 && nameless[0].wholeMatch(of: /[0-9A-F]{8}\.download/) != nil && listed() == list,
            "\(nameless) listed \(listed().count)")
        let theirs = write("left-\(tag).bin.0A1B2C3D.download")
        shared.cancelRunning()
        record(
            "download leftovers: a quit deletes the unfinished files of running downloads and no other",
            open.state == .cancelled && hidden.state == .cancelled && names().filter { !before.contains($0) } == [theirs.lastPathComponent] && listed().isEmpty,
            "\(open.state) \(hidden.state) \(names().filter { !before.contains($0) }) listed \(listed().count)")

        let crashed = write("crash-\(tag).bin.11111111.download"), swapped = write("swap-\(tag).bin.22222222.download")
        let linked = write("link-\(tag).bin.33333333.download"), target = write("target-\(tag).txt"), plain = write("plain-\(tag).txt")
        let left = [crashed, swapped, linked].compactMap { UnfinishedDownloads.Entry($0.path) }
        let aside = write("aside-\(tag).txt")
        _ = try? disk.replaceItemAt(swapped, withItemAt: aside)
        try? disk.removeItem(at: linked)
        try? disk.createSymbolicLink(at: linked, withDestinationURL: target)
        UnfinishedDownloads.delete(left)
        record(
            "download leftovers: after a crash only the very file listed is deleted, never one that took its name, a link or what it points at",
            left.count == 3 && !exists(crashed) && exists(swapped) && exists(linked) && exists(target)
                && UnfinishedDownloads.Entry(plain.path) == nil && UnfinishedDownloads.Entry(linked.path) == nil,
            "listed \(left.count), crashed \(exists(crashed)) swapped \(exists(swapped)) link \(exists(linked)) target \(exists(target))")

        /// what a launch does with `list` in the data folder
        func launch(with list: Data) async {
            AppStorageLocation.enqueueDurableNow { try? list.write(to: UnfinishedDownloads.list) }
            UnfinishedDownloads.clear()
            AppStorageLocation.enqueueDurableNow {}
            try? await Task.sleep(for: .seconds(1))
        }
        let again = write("again-\(tag).bin.44444444.download")
        let whole = (try? JSONEncoder().encode([again].compactMap { UnfinishedDownloads.Entry($0.path) })) ?? Data()
        await launch(with: whole.dropLast())
        let survived = exists(again)
        await launch(with: whole)
        record(
            "download leftovers: a list that can't be read deletes nothing, a whole one does its work", survived && !exists(again),
            "kept \(survived), then left \(exists(again))")

        let agents = disk.temporaryDirectory.appendingPathComponent("selftest-agents-\(tag)", isDirectory: true)
        let away = agents.appendingPathExtension("link"), own = "\(UUID().uuidString).download"
        try? disk.createDirectory(at: agents, withIntermediateDirectories: true)
        try? disk.createSymbolicLink(at: away, withDestinationURL: agents)
        defer { for file in [agents, away] { try? disk.removeItem(at: file) } }
        let ours = write(own, in: agents), note = write("notes.download", in: agents)
        let link = agents.appendingPathComponent("\(UUID().uuidString).download")
        try? disk.createSymbolicLink(at: link, withDestinationURL: target)
        UnfinishedDownloads.empty(agents, unless: agents.path)
        let picked = exists(ours)
        UnfinishedDownloads.empty(away, unless: nil)
        let through = exists(ours)
        UnfinishedDownloads.empty(agents, unless: nil)
        record(
            "download leftovers: the agents' own folder loses its unfinished files, never through a link nor where the user picked that folder",
            picked && through && !exists(ours) && exists(note) && exists(link) && exists(target),
            "picked \(picked) link \(through) own \(exists(ours)) note \(exists(note)) link \(exists(link)) target \(exists(target))")

        let other = TabManager(core: manager.core, kind: .incognito)
        other.openIncognitoSpace(parent: manager.currentProfile)
        await shared.save(Data("kept".utf8), as: "private-\(tag).txt", from: nil, isPrivate: true, in: nil)
        let saved = shared.items[0], running = await start(in: incognito.newTab(url: nil, select: false))
        func isListed(_ item: DownloadItem) -> Bool { (shared.items + shared.shelf).contains { $0.id == item.id } }
        await settle(.seconds(120)) { running.fractionCompleted > 0 }
        let part = running.fractionCompleted
        other.windowWillClose()
        let stays = isListed(saved)
        incognito.windowWillClose()
        let isDropped = !isListed(saved), runs = isListed(running) && running.state == .downloading
        await settle(.seconds(120)) { running.state != .downloading }
        let files = [saved, running].map { $0.destination.flatMap { try? disk.attributesOfItem(atPath: $0.path)[.size] as? Int } ?? -1 }
        record(
            "download leftovers: private downloads leave the list with the last incognito window, one still running once it is whole; the files stay",
            part > 0 && part < 1 && stays && isDropped && runs && running.state == .finished && !isListed(running) && files == [4, 400_000],
            "arrived \(part) listed with a window open \(stays) dropped \(isDropped) running \(runs) \(running.state) listed \(isListed(running)) sizes \(files)")
    }
}
#endif
