// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import SwiftUI
import WebKit

extension SelfTest {
    /// easels outlive their profile's delete and open wherever their tab goes; the Trash is a stand-in folder throughout
    static func testEaselSafety(manager: TabManager) async {
        await Addons.shared.install(.easels)
        guard let service = Addons.easels else { return record("easel safety: the Easels add-on is loaded", false) }
        let files = FileManager.default, home = manager.currentSpace, moves = EaselPages.moveToTrash
        let bin = files.temporaryDirectory.appendingPathComponent("easel-safety-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: bin, withIntermediateDirectories: true)
        EaselPages.moveToTrash = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
        defer {
            EaselPages.moveToTrash = moves
            try? files.removeItem(at: bin)
            manager.selectSpace(home, animatePosition: false)
        }
        func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }
        func text(_ folder: URL, _ id: String) -> String {
            ((try? String(contentsOf: folder.appendingPathComponent("\(id)/easel.json"), encoding: .utf8)) ?? "").replacingOccurrences(of: "\\/", with: "/")
        }
        let link = URL(string: "https://artemisbrowser.app/kept")!

        let doomed = manager.createProfile(name: "SelfTest Easel Owner", icon: "person")
        let folder = EaselPages.folder(of: doomed), directory = Profile.directory(for: doomed.id)
        let id = service.create(in: folder)?.id ?? "none"
        // still inside the add-on's save delay as the profile goes
        _ = service.addLink(link, to: id, in: folder)
        manager.deleteProfile(doomed)
        await settle(.seconds(5)) { !exists(directory) }
        // past the add-on's 0.8 s save delay
        try? await Task.sleep(for: .milliseconds(1200))
        record(
            "easel safety: a deleted profile's easels go to the Trash with their last edit, and its folder goes",
            text(bin, id).contains(link.absoluteString) && !exists(directory),
            "in the Trash \(exists(bin.appendingPathComponent(id))), last edit \(text(bin, id).contains(link.absoluteString)), folder left \(exists(directory))")

        let synced = Profile(name: "SelfTest Gone Elsewhere", icon: "person"), other = service.create(in: EaselPages.folder(of: synced))?.id ?? "none"
        // what a delete arriving by sync runs, its profile already out of the browser
        synced.discardFiles()
        await settle(.seconds(5)) { !exists(Profile.directory(for: synced.id)) }
        record(
            "easel safety: a profile deleted by sync sends its easels to the Trash too",
            exists(bin.appendingPathComponent("\(other)/easel.json")) && !exists(Profile.directory(for: synced.id)))

        let stuck = manager.createProfile(name: "SelfTest Easel Stuck", icon: "person"), held = EaselPages.folder(of: stuck)
        let plain = ProfileDeletion.detail(stuck, in: manager)
        let first = service.create(in: held)?.id ?? "none"
        let one = ProfileDeletion.detail(stuck, in: manager)
        _ = service.create(in: held)
        let two = ProfileDeletion.detail(stuck, in: manager)
        record(
            "easel safety: deleting a profile names its easels, when it has any",
            !plain.contains("easel") && one.contains("Its easel goes to the Trash.") && two.contains("Its 2 easels go to the Trash."), two)

        let (toBin, says) = (EaselPages.moveToTrash, EaselPages.sayKept)
        var said: [Int] = []
        EaselPages.moveToTrash = { if $0.lastPathComponent == first { throw CocoaError(.fileWriteNoPermission) } else { try toBin($0) } }
        EaselPages.sayKept = { count, _ in said.append(count) }
        let rest = Profile.directory(for: stuck.id).appendingPathComponent("history.json")
        try? Data("{}".utf8).write(to: rest)
        manager.deleteProfile(stuck)
        await settle(.seconds(5)) { !exists(rest) }
        let kept = exists(held.appendingPathComponent("\(first)/easel.json")), cleared = !exists(rest)
        let revived = await ProfileStore.revive(stuck.id), after = exists(held.appendingPathComponent("\(first)/easel.json"))
        (EaselPages.moveToTrash, EaselPages.sayKept) = (toBin, says)
        try? files.removeItem(at: Profile.directory(for: stuck.id))
        record(
            "easel safety: an easel the Trash refuses stays on disk and is said, even if the profile comes back",
            kept && cleared && said == [1] && revived && after,
            "kept \(kept), the rest gone \(cleared), said \(said), back \(revived), still there \(after)")

        testEaselSaveNotice(manager: manager, service: service)
        await testEaselFolderMissing(manager: manager, service: service)
        testEaselUnmade(manager: manager)
        await testUnreadableEasel(manager: manager, service: service)
        await testDamagedEasel(manager: manager, service: service)
        await testEaselList(manager: manager, service: service)
        testEaselTrashRefused(manager: manager, service: service)
        testEaselCaptureRefused(manager: manager, service: service)
        await testEaselMovedSpace(manager: manager, service: service)
        await testEaselsStillOpen(manager: manager, service: service)
    }

    /// a profile goes while one of its easels is open in its own space, one is pinned in another profile's and one is closed
    private static func testEaselsStillOpen(manager: TabManager, service: EaselService) async {
        let files = FileManager.default, gone = manager.createProfile(name: "SelfTest Easel Leaver", icon: "person")
        let other = manager.createProfile(name: "SelfTest Easel Keeper", icon: "person")
        let folder = EaselPages.folder(of: gone), fallback = EaselPages.folder(of: manager.core.defaultProfile), elsewhere = EaselPages.folder(of: other)
        let own = Space(name: "SelfTest Leaver", icon: "folder", profileID: gone.id), theirs = Space(name: "SelfTest Keeper", icon: "folder", profileID: other.id)
        manager.spaces += [own, theirs]
        let ids = (0..<3).map { _ in service.create(in: folder)?.id ?? "none" }
        func has(_ folder: URL, _ id: String) -> Bool { files.fileExists(atPath: folder.appendingPathComponent("\(id)/easel.json").path) }
        let tabs = [manager.newTab(url: EaselPages.url(ids[0]), select: false, in: own), manager.newTab(url: EaselPages.url(ids[1]), select: false, in: theirs)]
        manager.togglePin(tabs[1])
        await settle { tabs.allSatisfy { EaselPages.canvas(over: $0) != nil } }
        let before = tabs.allSatisfy { EaselPages.canvas(over: $0) != nil }, says = ProfileDeletion.detail(gone, in: manager)
        manager.deleteProfile(gone)
        let moved = has(fallback, ids[0]) && has(elsewhere, ids[1])
        await settle(.seconds(5)) { tabs.allSatisfy { EaselPages.canvas(over: $0) != nil && !$0.isLoading } }
        let link = URL(string: "https://artemisbrowser.app/after-delete")!
        let took = manager.dropLink(link, onRowOf: tabs[0]) && manager.dropLink(link, onRowOf: tabs[1])
        service.flushAll()
        let saved = [(fallback, ids[0]), (elsewhere, ids[1])].allSatisfy { folder, id in
            (try? String(contentsOf: folder.appendingPathComponent("\(id)/easel.json"), encoding: .utf8))?.contains("after-delete") == true
        }
        record(
            "easel safety: easels a tab still has move to that tab's profile when theirs is deleted",
            before && moved && took && saved && tabs.allSatisfy { EaselPages.canvas(over: $0) != nil } && !files.fileExists(atPath: folder.path),
            "before \(before), moved \(moved), link \(took), saved \(saved), old folder \(files.fileExists(atPath: folder.path))")
        record("easel safety: the profile's delete counts only the easels that go", says.contains("Its easel goes to the Trash."), says)
        for tab in tabs { manager.close(tab, files: false) }
        for (folder, id) in [(fallback, ids[0]), (elsewhere, ids[1])] {
            try? files.removeItem(at: folder.appendingPathComponent(id))
            service.delete(id, in: folder)
        }
        manager.selectSpace(manager.spaces[0], animatePosition: false)
        for space in [own, theirs] { manager.deleteSpace(space) }
        manager.deleteProfile(other)
    }

    /// an easel a check made goes past the Trash, and its open copy with it
    static func dropEasel(_ id: String, in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
        Addons.easels?.delete(id, in: folder)
    }

    /// what the easel groups before it left behind: an edit is saved 0.8 s after it
    static func testEaselSavesDone() async {
        try? await Task.sleep(for: .seconds(2))
        record("easel saves: the easel groups leave no save failing", StorageNotice.shared.shown == nil)
    }

    /// an easel's folder refuses a save, then takes it
    private static func testEaselSaveNotice(manager: TabManager, service: EaselService) {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile)
        guard let id = service.create(in: folder)?.id, let link = URL(string: "https://artemisbrowser.app/saved") else {
            return record("easel safety: an easel to fail a save on", false)
        }
        let easel = folder.appendingPathComponent(id)
        let before = StorageNotice.shared.shown
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: easel.path)
        let took = service.addLink(link, to: id, in: folder)
        service.flushAll()
        let up = StorageNotice.shared.shown
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: easel.path)
        StorageNotice.shared.retry()
        let landed = (try? String(contentsOf: easel.appendingPathComponent("easel.json"), encoding: .utf8))?.contains("saved") == true
        record(
            "easel safety: an easel that can't be saved brings up the sidebar's notice, and its click saves it",
            before == nil && took && up == .other && landed && StorageNotice.shared.shown == nil,
            "up \(String(describing: up)), landed \(landed), then \(String(describing: StorageNotice.shared.shown))")

        let toBin = EaselPages.moveToTrash
        defer { EaselPages.moveToTrash = toBin }
        // the delete's own save still fails; a folder that can't be written can't be moved either
        EaselPages.moveToTrash = {
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: $0.path)
            try toBin($0)
        }
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: easel.path)
        _ = service.addLink(link, to: id, in: folder)
        service.flushAll()
        let failing = StorageNotice.shared.shown, went = EaselPages.shared.delete(id, in: folder)
        record(
            "easel safety: deleting an easel whose save is failing takes the notice down",
            failing == .other && went && StorageNotice.shared.shown == nil,
            "up \(String(describing: failing)), deleted \(went), then \(String(describing: StorageNotice.shared.shown))")
    }

    /// an open easel's folder leaves the disk, takes a link and a picture meanwhile, loses its tab and comes back
    private static func testEaselFolderMissing(manager: TabManager, service: EaselService) async {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile)
        let page = URL(string: "https://artemisbrowser.app/while-away")!
        let sheet = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let id = service.create(in: folder)?.id, let png = sheet?.representation(using: .png, properties: [:]) else {
            return record("easel safety: an easel to lose the folder of", false)
        }
        let easel = folder.appendingPathComponent(id, isDirectory: true)
        let away = files.temporaryDirectory.appendingPathComponent("easel-away-\(UUID().uuidString)", isDirectory: true)
        let tab = manager.newTab(url: EaselPages.url(id), select: false)
        await settle { EaselPages.canvas(over: tab) != nil }
        let before = StorageNotice.shared.shown
        try? files.moveItem(at: easel, to: away)
        let took = service.addLink(page, to: id, in: folder)
            && service.addCapture(png, from: page, title: "Away", live: nil, every: 0, to: id, in: folder)
        service.flushAll()
        let missing = !files.fileExists(atPath: easel.path), up = StorageNotice.shared.shown
        record(
            "easel safety: an easel whose folder is gone is never made again without its pictures; the sidebar's notice comes up",
            before == nil && took && missing && up == .other, "took \(took), still missing \(missing), up \(String(describing: up))")
        manager.close(tab, files: false)
        let quit = UnsavedAtQuit.afterTrying()
        record("easel safety: with its tab closed the unsaved easel is still owed, and a quit asks", quit.changes && StorageNotice.shared.shown == .other)
        try? files.moveItem(at: away, to: easel)
        StorageNotice.shared.retry()
        let saved = (try? String(contentsOf: easel.appendingPathComponent("easel.json"), encoding: .utf8)) ?? ""
        let pictures = (try? files.contentsOfDirectory(atPath: easel.appendingPathComponent("assets").path)) ?? []
        record(
            "easel safety: once its folder is back, the easel is saved with what was added meanwhile, its picture too",
            saved.contains("while-away") && pictures.count == 1 && saved.contains(pictures[0]) && StorageNotice.shared.shown == nil,
            "link \(saved.contains("while-away")), pictures \(pictures.count), then \(String(describing: StorageNotice.shared.shown))")
        try? files.removeItem(at: easel)
        service.delete(id, in: folder)
        try? files.removeItem(at: away)
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
    }

    /// New Easel while the profile's folder refuses writes, then once it takes them
    private static func testEaselUnmade(manager: TabManager) {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile), says = EaselPages.sayUnmade
        var said = 0
        EaselPages.sayUnmade = { said += 1 }
        defer { EaselPages.sayUnmade = says }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let tabs = manager.currentSpace.tabs.count
        manager.newEasel()
        let (refused, opened) = (said, manager.currentSpace.tabs.count - tabs)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        manager.newEasel()
        let made = manager.selectedTab, id = made?.easelID
        record(
            "easel safety: New Easel says when the easel can't be written, and opens no tab for it",
            refused == 1 && opened == 0 && said == 1 && id != nil, "said \(refused), opened \(opened), then \(said), made \(id != nil)")
        guard let made, let id else { return }
        manager.togglePin(made)
        manager.close(made, files: false)
        try? files.removeItem(at: folder.appendingPathComponent(id))
        Addons.easels?.delete(id, in: folder)
    }

    /// an easel saved by a newer Artemis
    private static func testUnreadableEasel(manager: TabManager, service: EaselService) async {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile)
        let id = UUID().uuidString.lowercased(), easel = folder.appendingPathComponent(id), file = easel.appendingPathComponent("easel.json")
        let newer = Data(#"{"version":99,"name":"Later","items":[]}"#.utf8)
        try? files.createDirectory(at: easel, withIntermediateDirectories: true)
        try? newer.write(to: file)
        defer { try? files.removeItem(at: easel) }
        let read = service.easels(in: folder), row = EaselPages.unreadable(in: folder, beside: read).first { $0.id == id }
        record(
            "easel safety: an easel that can't be read is still listed, as unreadable",
            !read.contains { $0.id == id } && row?.name == "Unreadable easel" && abs(row?.edited.timeIntervalSinceNow ?? 99) < 60)
        let tab = manager.newTab(url: EaselPages.url(id), select: false)
        await settle { tab.url == EaselPages.url(id) && !tab.isLoading }
        let text = (try? await tab.webView.evaluateJavaScript("document.body.innerText")) as? String ?? ""
        let took = service.addLink(EaselPages.url(id), to: id, in: folder)
        service.flushAll()
        manager.close(tab)
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
        record(
            "easel safety: an unreadable easel's tab says so and nothing writes over it",
            text.contains("can't be read") && !took && (try? Data(contentsOf: file)) == newer, text)
    }

    /// Delete in the Library while the Trash refuses, then when it doesn't
    /// an easel whose name reads and whose items don't
    private static func testDamagedEasel(manager: TabManager, service: EaselService) async {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile)
        let id = UUID().uuidString.lowercased(), easel = folder.appendingPathComponent(id), file = easel.appendingPathComponent("easel.json")
        let damaged = Data(#"{"version":1,"name":"Damaged","items":"none"}"#.utf8)
        try? files.createDirectory(at: easel, withIntermediateDirectories: true)
        try? damaged.write(to: file)
        defer { try? files.removeItem(at: easel) }
        let name = service.easels(in: folder).first { $0.id == id }?.name
        let tab = manager.newTab(url: EaselPages.url(id), select: false)
        await settle { tab.url == EaselPages.url(id) && !tab.isLoading }
        let text = (try? await tab.webView.evaluateJavaScript("document.body.innerText")) as? String ?? "", covered = EaselPages.canvas(over: tab) != nil
        let took = service.addLink(EaselPages.url(id), to: id, in: folder)
            || service.addCapture(Data(), from: EaselPages.url(id), title: "", live: nil, every: 60, to: id, in: folder)
        service.flushAll()
        manager.close(tab)
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
        record(
            "easel safety: an easel with damaged items is listed by its name, its tab says it can't be read and nothing writes over it",
            name == "Damaged" && text.contains("can't be read") && !covered && !took && (try? Data(contentsOf: file)) == damaged,
            "listed as \(name ?? "nothing"), covered \(covered), took \(took): \(text)")
    }

    /// the Library's list, in a window of its own, while easels are saved, made and deleted under it
    private static func testEaselList(manager: TabManager, service: EaselService) async {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile), home = manager.currentSpace
        var ids: [String] = []
        defer {
            for id in ids {
                try? files.removeItem(at: folder.appendingPathComponent(id))
                service.delete(id, in: folder)
            }
        }
        func put(_ name: String, age: TimeInterval) -> String {
            let id = UUID().uuidString.lowercased(), file = folder.appendingPathComponent("\(id)/easel.json")
            ids.append(id)
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(#"{"version":1,"name":"\#(name)","items":[]}"#.utf8).write(to: file)
            try? files.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
            return id
        }
        let rows = (0..<40).map { put("Listed \($0).", age: 1000 + Double($0) * 60) }, secret = put("Listed secret.", age: 0)
        let vault = manager.createSpace(
            name: "ListVault", icon: "lock.fill", appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
        let held = manager.newTab(url: EaselPages.url(secret), select: false, in: vault)
        await settle { EaselPages.canvas(over: held) != nil }
        manager.selectSpace(home, animatePosition: false)
        vault.requiresUnlock = true
        defer {
            vault.requiresUnlock = false
            manager.close(held)
            manager.deleteSpace(vault)
            for entry in manager.archive.entries where EaselPages.id(of: entry.url) == secret { manager.archive.remove(entry) }
        }

        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 280, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(EaselsList(query: "").environment(manager).environment(TooltipState())))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        /// the names of the rows laid out, top to bottom
        func shown() -> [String] {
            func labels(_ e: NSObject, _ depth: Int) -> [String] {
                let own = (ax(e, "accessibilityLabel") as? String).map { [$0] } ?? []
                return own + (depth < 40 ? (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { labels($0, depth + 1) } : [])
            }
            return labels(host, 0).compactMap { $0.firstMatch(of: #/Listed \w+\.|Untitled Easel( \d+)?/#).map { String($0.output.0) } }
        }
        func scroller(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first }
        var bare = true
        let watch = NotificationCenter.default.addObserver(forName: Notification.Name("ArtemisEasels.changed"), object: nil, queue: nil) { note in
            let empty = note.object == nil && note.userInfo == nil
            MainActor.assumeIsolated { bare = bare && empty }
        }
        defer { NotificationCenter.default.removeObserver(watch) }

        await settle { shown().first == "Listed 0." }
        let first = shown(), quiet = EaselsList.reads
        for _ in 0..<10 {
            _ = service.addLink(URL(string: "https://list.selftest.example/")!, to: rows[5], in: folder)
            service.flushAll()
        }
        await settle { shown().first == "Listed 5." }
        try? await Task.sleep(for: .seconds(2.5))
        let burst = EaselsList.reads - quiet, moved = shown()
        record(
            "easel safety: the open Library list puts an easel just saved first, and ten saves in a row cost it at most two reads",
            first.first == "Listed 0." && moved.first == "Listed 5." && (1...2).contains(burst) && bare,
            "\(first.prefix(3)), then \(moved.prefix(3)); \(burst) reads, notification empty \(bare)")
        record(
            "easel safety: a locked space's easel stays out of the list when it is read again",
            !first.contains("Listed secret.") && !moved.contains("Listed secret.") && EaselPages.locked().contains(secret) && !moved.isEmpty, "\(moved.prefix(4))")

        let made = service.create(in: folder)
        made.map { ids.append($0.id) }
        await settle { made.map { shown().contains($0.name) } == true }
        let appeared = made.map { shown().contains($0.name) } == true
        try? files.removeItem(at: folder.appendingPathComponent(rows[0]))
        service.delete(rows[0], in: folder)
        await settle { !shown().contains("Listed 0.") }
        record(
            "easel safety: the open list shows an easel made elsewhere and drops one deleted elsewhere",
            appeared && !shown().contains("Listed 0.") && shown().contains("Listed 1."), "made shown \(appeared); \(shown().prefix(4))")

        let scroll = scroller(host)
        scroll?.contentView.scroll(to: NSPoint(x: 0, y: 400))
        scroll.map { $0.reflectScrolledClipView($0.contentView) }
        try? await Task.sleep(for: .seconds(2.2))
        let at = scroll?.contentView.bounds.minY, before = EaselsList.reads
        _ = service.addLink(URL(string: "https://list.selftest.example/2")!, to: rows[20], in: folder)
        service.flushAll()
        await settle { EaselsList.reads > before }
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "easel safety: the list stays where it is scrolled to when it is read again",
            EaselsList.reads > before && at == 400 && scroll?.contentView.bounds.minY == at, "at \(at ?? -1), then \(scroll?.contentView.bounds.minY ?? -1)")

        host.rootView = AnyView(EmptyView())
        try? await Task.sleep(for: .seconds(2.2))
        let closed = EaselsList.reads
        _ = service.addLink(URL(string: "https://list.selftest.example/3")!, to: rows[20], in: folder)
        service.flushAll()
        try? await Task.sleep(for: .seconds(2.5))
        record("easel safety: a list that is closed reads nothing", EaselsList.reads == closed, "\(EaselsList.reads - closed) reads")
    }

    private static func testEaselTrashRefused(manager: TabManager, service: EaselService) {
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile), toBin = EaselPages.moveToTrash
        guard let id = service.create(in: folder)?.id, let link = URL(string: "https://artemisbrowser.app/last-edit") else {
            return record("easel safety: an easel to delete", false)
        }
        let easel = folder.appendingPathComponent(id), tab = manager.newTab(url: EaselPages.url(id), select: false)
        EaselPages.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        let refused = !EaselPages.shared.delete(id, in: folder)
        let kept = files.fileExists(atPath: easel.path) && manager.currentSpace.tabs.contains { $0.id == tab.id }
        EaselPages.moveToTrash = toBin
        record("easel safety: an easel the Trash refuses keeps its file and its tabs", refused && kept, "refused \(refused), kept \(kept)")
        _ = service.addLink(link, to: id, in: folder)
        var last = ""
        EaselPages.moveToTrash = {
            last = (try? String(contentsOf: $0.appendingPathComponent("easel.json"), encoding: .utf8)) ?? ""
            try files.removeItem(at: $0)
        }
        let went = EaselPages.shared.delete(id, in: folder)
        EaselPages.moveToTrash = toBin
        record(
            "easel safety: a deleted easel goes with its last edit, and its tabs close",
            went && last.contains("last-edit") && !files.fileExists(atPath: easel.path) && !manager.currentSpace.tabs.contains { $0.id == tab.id })
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
    }

    /// a capture that can't be stored, for a new easel and one already there
    private static func testEaselCaptureRefused(manager: TabManager, service: EaselService) {
        let folder = EaselPages.folder(of: manager.currentProfile), page = URL(string: "https://artemisbrowser.app/")!
        guard let id = service.create(in: folder)?.id else { return record("easel safety: an easel to capture to", false) }
        let before = Set(EaselPages.easels(in: folder).map(\.lastPathComponent))
        func keep(_ easel: String?) -> String? {
            TabManager.keep(Data("not a picture".utf8), from: page, title: "Page", live: nil, every: 0, on: easel, of: manager.currentSpace, in: folder)
        }
        let new = keep(nil), old = keep(id)
        let same = Set(EaselPages.easels(in: folder).map(\.lastPathComponent)) == before
        record(
            "easel safety: a capture that can't be added isn't called a full easel, and leaves no empty new one",
            new == TabManager.notAdded && old == TabManager.notAdded && same, "new \(new ?? "added"), old \(old ?? "added"), same easels \(same)")
        for _ in 0..<500 { _ = service.addLink(page, to: id, in: folder) }
        let full = keep(id)
        record("easel safety: a capture for a full easel says it is full", full == "This easel is full.", full ?? "added")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        service.delete(id, in: folder)
    }

    /// an easel whose space changed profile, asked for from its own tab, incognito and beside a locked space
    private static func testEaselMovedSpace(manager: TabManager, service: EaselService) async {
        let owner = manager.createProfile(name: "SelfTest Easel Mover", icon: "person"), folder = EaselPages.folder(of: owner)
        let space = Space(name: "SelfTest Easel Move", icon: "folder", profileID: owner.id)
        manager.spaces.append(space)
        manager.selectSpace(space, animatePosition: false)
        let id = service.create(in: folder)?.id ?? "none", name = "Untitled Easel"
        let tab = manager.newTab(url: EaselPages.url(id), in: space)
        manager.togglePin(tab)
        await settle { EaselPages.canvas(over: tab) != nil }
        let before = EaselPages.canvas(over: tab) != nil
        manager.setProfile(Profile.defaultID, for: space)
        await settle(.seconds(5)) { EaselPages.canvas(over: tab) != nil && tab.title == name }
        record(
            "easel safety: an easel opens after its space moves to another profile", before && EaselPages.canvas(over: tab) != nil && tab.title == name,
            "before the move \(before), after \(EaselPages.canvas(over: tab) != nil), title \(tab.title)")

        let link = URL(string: "https://artemisbrowser.app/moved")!
        let took = manager.dropLink(link, onRowOf: tab)
        service.flushAll()
        let json = (try? String(contentsOf: folder.appendingPathComponent("\(id)/easel.json"), encoding: .utf8)) ?? ""
        record("easel safety: a link dropped on the moved easel's row joins it", took && json.contains("moved"), "took \(took)")

        let incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: manager.currentProfile)
        let secret = incognito.newTab(url: EaselPages.url(id), select: false)
        await settle { secret.url == EaselPages.url(id) && !secret.isLoading }
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "easel safety: an incognito page gets neither another profile's easel nor its name",
            EaselPages.canvas(over: secret) == nil && secret.title != name, "title \(secret.title)")
        incognito.close(secret)

        space.requiresUnlock = true
        let outside = manager.spaces.first { $0 !== space && $0.profileID == Profile.defaultID && !SpaceLock.shared.isLocked($0) }
        /// the whole page an easel's address gives a tab outside the locked space; nil if an easel covers it
        func page(_ id: String) async -> String? {
            let probe = manager.newTab(url: EaselPages.url(id), select: false, in: outside)
            await settle { probe.url == EaselPages.url(id) && !probe.isLoading }
            try? await Task.sleep(for: .milliseconds(300))
            let html = (try? await probe.webView.evaluateJavaScript("document.documentElement.outerHTML")) as? String
            let covered = EaselPages.canvas(over: probe) != nil
            manager.close(probe)
            return covered ? nil : html
        }
        let gone = await page(UUID().uuidString.lowercased()), hidden = await page(id)
        record(
            "easel safety: a locked space's easel in another profile gives a tab outside it the page of a missing one",
            outside != nil && gone?.contains("isn't on this Mac") == true && hidden == gone, "locked \(hidden ?? "an easel"), missing \(gone ?? "an easel")")
        space.requiresUnlock = false

        manager.close(tab)
        manager.selectSpace(manager.spaces[0], animatePosition: false)
        manager.deleteSpace(space)
        for entry in manager.archive.entries where EaselPages.id(of: entry.url) == id { manager.archive.remove(entry) }
        manager.deleteProfile(owner)
    }
}
#endif
