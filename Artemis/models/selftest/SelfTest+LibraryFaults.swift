// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the Library's rows act on what they stand for: deletes, opens from a locked space, files gone from disk,
    /// a filter whose place has gone, and what each empty list says
    static func testLibraryFaults(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("library faults: the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func texts(in e: NSObject, depth: Int = 0) -> [(String, NSObject)] {
            guard depth < 60, !(e is WKWebView) else { return [] }
            // a SwiftUI Menu has its name in its title alone, as styled text
            let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityPlaceholderValue"]
                .compactMap { ax(e, $0) }.compactMap { $0 as? String ?? ($0 as? NSAttributedString)?.string }
            return own.map { ($0, e) }
                + (ax(e, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { texts(in: $0, depth: depth + 1) }
        }
        func row(_ text: String) -> NSObject? { texts(in: content).first { $0.0.replacingOccurrences(of: "\u{00A0}", with: " ").contains(text) }?.1 }
        func frame(_ e: NSObject?) -> NSRect? { e.flatMap { ax($0, "accessibilityFrame") as? NSValue }?.rectValue }
        /// the row once it has stopped moving
        func rested(_ text: String) async -> NSObject? {
            var last: NSRect?, held = 0
            await settle(.seconds(6)) {
                let now = frame(row(text))
                held = now != nil && now == last ? held + 1 : 0
                last = now
                return held == 5
            }
            return held == 5 ? row(text) : nil
        }
        func press(_ text: String) async -> Bool {
            await rested(text)?.perform(Selector(("accessibilityPerformPress"))) != nil
        }
        /// takes `title` from the menu a right-click on the row brings
        func choose(_ title: String, on text: String) async -> Bool {
            guard let box = frame(await rested(text)),
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: window.convertPoint(fromScreen: CGPoint(x: box.midX, y: box.midY)),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return false }
            let menus = sequence(first: content.hitTest(event.locationInWindow), next: { $0?.superview }).lazy.compactMap { $0?.menu(for: event) }
            guard let menu = menus.first(where: { _ in true }) else { return false }
            menu.delegate?.menuNeedsUpdate?(menu)
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
            menu.performActionForItem(at: index)
            return true
        }

        let defaults = UserDefaults.standard, addons = Addons.shared, files = FileManager.default
        let keys = [LibraryMode.storageKey, ArchiveKind.storageKey, DownloadManager.folderKey]
        let saved = keys.map(defaults.object(forKey:))
        let was = (manager.isLibraryOpen, manager.isSidebarCollapsed), home = manager.currentSpace, shown = manager.selectedTabID
        let check = OwnerUnlock.check, say = FileNotice.say
        var said: [String] = [], asked = 0
        FileNotice.say = { message, _ in said.append(message) }
        let folder = files.temporaryDirectory.appending(path: "selftest-faults-\(UUID().uuidString)")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let profile = manager.createProfile(name: "SelfTest Library Faults", icon: "star")
        func space(_ name: String) -> Space {
            manager.createSpace(name: name, icon: "star", appearance: SpaceAppearance(), profileID: profile.id)
        }
        let open = space("Faults Open"), other = space("Faults Other"), vault = space("Faults Vault")
        let capture = CaptureLibrary.folder.appending(path: "selftest-faults-capture.png")
        defer {
            (OwnerUnlock.check, FileNotice.say) = (check, say)
            try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: CaptureLibrary.folder.path)
            for file in [folder, capture] { try? files.removeItem(at: file) }
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            for space in [open, other, vault] { space.requiresUnlock = false }
            manager.selectSpace(home)
            for space in [open, other, vault] { manager.deleteSpace(space) }
            manager.deleteProfile(profile)
            manager.selectedTabID = shown
            (manager.isLibraryOpen, manager.isSidebarCollapsed) = was
        }
        func link(_ name: String) -> URL { URL(string: "https://\(name).libraryfaults.selftest.example/")! }
        func file(_ name: String, in space: Space) {
            profile.archive.add(id: UUID(), url: link(name), title: "faults \(name)", spaceName: space.name, space: space.id, name: nil, isManual: true)
        }
        func isFiled(_ name: String) -> Bool { profile.archive.entries.contains { $0.url == link(name) } }
        func isVisited(_ name: String) -> Bool { profile.history.entries.contains { $0.url == link(name) } }
        func show(_ mode: LibraryMode, _ kind: ArchiveKind = .all) {
            defaults.set(mode.rawValue, forKey: LibraryMode.storageKey)
            defaults.set(kind.rawValue, forKey: ArchiveKind.storageKey)
        }
        manager.selectSpace(open, animatePosition: false)
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false

        // an archive holding only a locked space's tab
        vault.requiresUnlock = true
        file("hidden", in: vault)
        show(.archive, .tabs)
        manager.isLibraryOpen = true
        await settle(.seconds(6)) { row("Nothing archived yet") != nil || row("Nothing matches") != nil }
        record(
            "library faults: an Archive holding only a locked space's tabs reads as empty, not as a search with no match",
            row("Nothing archived yet") != nil && row("Nothing matches") == nil && row("faults hidden") == nil)

        // Delete takes the visit the row stood for
        show(.archive)
        for name in ["deleted", "revisited"] {
            profile.history.record(url: link(name), title: "faults \(name)", space: open.id)
            await profile.pageIndex.record(url: link(name), title: "faults \(name)", body: "words of the page")
            try? await Task.sleep(for: .milliseconds(20))
            file(name, in: open)
        }
        try? await Task.sleep(for: .milliseconds(20))
        profile.history.record(url: link("revisited"), title: "faults revisited", space: open.id)
        let indexed = await profile.pageIndex.lead(of: link("deleted"), limit: 100) != nil
        let deleted = await choose("Delete", on: "faults deleted")
        await settle { row("faults deleted") == nil }
        await settle { await profile.pageIndex.lead(of: link("deleted"), limit: 100) == nil }
        let unindexed = await profile.pageIndex.lead(of: link("deleted"), limit: 100) == nil
        record(
            "library faults: Delete on an archived tab takes its page off the list, history and indexed text included",
            deleted && row("faults deleted") == nil && !isFiled("deleted") && !isVisited("deleted") && indexed && unindexed,
            "chosen \(deleted), row \(row("faults deleted") != nil), filed \(isFiled("deleted")), visited \(isVisited("deleted")), indexed \(indexed) then \(!unindexed)")
        if let entry = profile.archive.entries.first(where: { $0.url == link("revisited") }) { manager.deleteFromArchive(entry) }
        record(
            "library faults: a visit made since the tab was archived keeps its row",
            !isFiled("revisited") && isVisited("revisited"))

        // a From choice whose space locks
        file("here", in: open)
        file("there", in: other)
        var offered: [String] = []
        let menus = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking, .common]) {
                    MainActor.assumeIsolated {
                        offered = menu.items.map(\.title)
                        if let index = menu.items.firstIndex(where: { $0.title == other.name }) { menu.performActionForItem(at: index) }
                        menu.cancelTracking()
                    }
                }
            }
        }
        _ = await rested("faults there")
        becomeKey(window)
        _ = await press("Filter Archive")
        await settle { row("faults here") == nil }
        NotificationCenter.default.removeObserver(menus)
        let narrowed = row("faults there") != nil && row("faults here") == nil
        other.requiresUnlock = true
        await settle { row("faults here") != nil }
        record(
            "library faults: a From choice is dropped when its space locks",
            narrowed && row("faults here") != nil && row("faults there") == nil && row("Nothing matches") == nil,
            "offered \(offered), narrowed \(narrowed), here \(row("faults here") != nil), no match \(row("Nothing matches") != nil)")
        other.requiresUnlock = false

        // opening from the Library while the space on screen is locked
        try? Data("png".utf8).write(to: capture)
        let from = try? PropertyListSerialization.data(fromPropertyList: [link("captured").absoluteString], format: .binary, options: 0)
        _ = from?.withUnsafeBytes { setxattr(capture.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0) }
        profile.history.record(url: link("page"), title: "faults page", space: open.id)
        var allowed = false
        OwnerUnlock.check = { _ in
            asked += 1
            return allowed
        }
        manager.selectSpace(vault, animatePosition: false)
        manager.isCommandBarVisible = false
        manager.isLibraryOpen = true
        func tabs() -> Int { manager.allTabs.count }
        var wrong: [String] = []
        for (name, act) in [
            ("tab", { await press("faults here") }), ("page", { await press("faults page") }),
            ("capture", {
                show(.captures)
                return await choose("Open Page", on: capture.lastPathComponent)
            }),
        ] as [(String, () async -> Bool)] {
            // a view that comes on screen locked may ask by itself first
            try? await Task.sleep(for: .milliseconds(300))
            let before = (tabs(), asked), acted = await act()
            await settle(.seconds(1)) { asked > before.1 }
            if !acted || tabs() != before.0 || asked != before.1 + 1 {
                wrong.append("\(name): acted \(acted), \(tabs() - before.0) opened, asked \(asked - before.1)")
            }
        }
        record(
            "library faults: a tab, a page and a capture's page opened over a locked space ask first, and cancelled open nothing",
            wrong.isEmpty && isFiled("here"), "\(wrong.joined(separator: "; ")) still filed \(isFiled("here"))")
        allowed = true
        await SpaceLock.shared.unlock(vault)
        show(.archive)
        let before = tabs(), pressed = await press("faults here")
        await settle { !isFiled("here") }
        record(
            "library faults: with the space open again, the archived tab opens and leaves the Archive",
            pressed && tabs() == before + 1 && !isFiled("here"), "\(tabs() - before) opened")
        manager.selectSpace(open, animatePosition: false)
        manager.isCommandBarVisible = false
        manager.isLibraryOpen = true

        // Downloads, its folder empty, filled and emptied behind it
        defaults.set(folder.path, forKey: DownloadManager.folderKey)
        show(.downloads)
        await settle(.seconds(6)) { row("downloads to show") != nil || row("downloaded anything") != nil }
        record(
            "library faults: an empty Downloads list names its folder and never says nothing was downloaded",
            row("No downloads to show") != nil && row("“\(folder.lastPathComponent)” folder") != nil && row("downloaded anything") == nil)
        let download = folder.appending(path: "selftest-faults.txt")
        try? Data("text".utf8).write(to: download)
        await settle(.seconds(5)) { row(download.lastPathComponent) != nil }
        let followed = row(download.lastPathComponent) != nil
        let stale = await rested(download.lastPathComponent)
        said = []
        // pressed in the same turn the file goes, before the list can follow
        try? files.removeItem(at: download)
        _ = stale?.perform(Selector(("accessibilityPerformPress")))
        let told = said
        await settle(.seconds(5)) { row(download.lastPathComponent) == nil }
        record(
            "library faults: Downloads follows its folder while it is on screen",
            followed && row(download.lastPathComponent) == nil, "came \(followed), went \(row(download.lastPathComponent) == nil)")
        record("library faults: opening a downloaded file that has gone says so", told == ["“\(download.lastPathComponent)” couldn't be found."], "\(told)")

        // a capture the Trash refuses
        show(.captures)
        said = []
        _ = await rested(capture.lastPathComponent)
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: CaptureLibrary.folder.path)
        let trashed = await choose("Move to Trash", on: capture.lastPathComponent)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: CaptureLibrary.folder.path)
        record(
            "library faults: a capture the Trash refuses says so",
            trashed && said == ["“\(capture.lastPathComponent)” couldn't be moved to the Trash."], "chosen \(trashed), said \(said)")

        // a section whose add-on goes while it is on screen
        addons.uninstall(.capture)
        await settle { row("Search Downloads…") != nil }
        record(
            "library faults: with Capture removed, its section gives way to Downloads, search included",
            row("Search Downloads…") != nil && row("Search Captures…") == nil)
        await addons.install(.capture)
        await settle { row("Search Captures…") != nil }
        record("library faults: with Capture back, so is its section", row("Search Captures…") != nil)
    }
}
#endif
