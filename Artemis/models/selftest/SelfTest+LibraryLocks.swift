// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import WebKit

extension SelfTest {
    /// what the Library holds of a space, while that space is locked
    static func testLibraryLocks(manager: TabManager) async {
        let home = manager.currentSpace, check = OwnerUnlock.check
        let vault = manager.createSpace(
            name: "SelfTest Library Vault", icon: "lock.fill", appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
        OwnerUnlock.check = { _ in false }
        await testCaptureLocks(manager: manager, vault: vault, home: home)
        await testEaselLocks(manager: manager, vault: vault, home: home)
        vault.requiresUnlock = false
        manager.selectSpace(home, animatePosition: false)
        if manager.spaces.contains(where: { $0 === vault }) { manager.deleteSpace(vault) }
        OwnerUnlock.check = check
    }

    /// a capture taken in `vault`, one taken in `home` and one from a build that kept no spaces
    private static func testCaptureLocks(manager: TabManager, vault: Space, home: Space) async {
        await Addons.shared.install(.capture)
        guard let service: CaptureService & CaptureSelfTests = AddonPlugins.shared.service(.capture) else {
            return record("library locks: the Capture add-on is loaded", false)
        }
        let clipboard = service.pasteboard, board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-librarylocks-\(UUID().uuidString)"))
        service.pasteboard = board
        defer {
            service.pasteboard = clipboard
            board.releaseGlobally()
        }
        let old = CaptureLibrary.folder.appendingPathComponent("selftest-locks-old.png")
        try? Data("png".utf8).write(to: old)
        /// the names this group's captures have, among those the Library lists
        func listed() async -> Set<String> {
            Set(CaptureSpaces.unlocked(await CaptureLibrary.load()).map(\.url.lastPathComponent).filter { $0.contains("selftest-locks") })
        }
        for (space, name) in [(vault, "selftest-locks-vault"), (home, "selftest-locks-home")] {
            manager.selectSpace(space, animatePosition: false)
            let tab = manager.newTab(url: nil, select: true)
            manager.isCommandBarVisible = false
            await load(tab, html: "<title>\(name)</title><p>page</p>", at: "https://capture-locks.selftest.example/")
            await settle { tab.displayTitle == name }
            await service.take(.visible, of: tab.webView)
            await settle { FileManager.default.fileExists(atPath: CaptureLibrary.folder.appendingPathComponent("\(name).png").path) }
            service.editor?.window.close()
            manager.close(tab, files: false)
        }
        let open = await listed()
        vault.requiresUnlock = true
        let shut = await listed()
        vault.requiresUnlock = false
        let again = await listed()
        let all: Set = ["selftest-locks-vault.png", "selftest-locks-home.png", "selftest-locks-old.png"]
        record(
            "library locks: a capture leaves the Library while the space it was taken in is locked",
            open == all && shut == all.subtracting(["selftest-locks-vault.png"]) && again == all, "open \(open), locked \(shut), then \(again)")

        // the same name, given to a picture that came from no page
        try? FileManager.default.removeItem(at: CaptureLibrary.folder.appendingPathComponent("selftest-locks-vault.png"))
        let reused = AddonHosting.shared.freshFile(named: "selftest-locks-vault", in: CaptureLibrary.folder)
        try? Data("png".utf8).write(to: reused)
        vault.requiresUnlock = true
        let fresh = await listed()
        vault.requiresUnlock = false
        record("library locks: a new picture under a gone capture's name isn't hidden with its space", fresh == all, "locked \(fresh)")
        for name in all { try? FileManager.default.removeItem(at: CaptureLibrary.folder.appendingPathComponent(name)) }

        // two captures of one page, the first still waiting for its scan as the second is named
        let page = manager.newTab(url: nil, select: true), host = AddonHosting.shared
        manager.isCommandBarVisible = false
        func named() -> URL {
            _ = host.title(of: page.webView)
            return host.freshFile(named: "selftest-locks-twice", in: CaptureLibrary.folder)
        }
        let pair = [named(), named()]
        for file in pair { try? Data("png".utf8).write(to: file) }
        let third = named()
        for file in pair { try? FileManager.default.removeItem(at: file) }
        let freed = named()
        record(
            "library locks: two captures of one page never share a file, and a written one's name is free once it is gone",
            Set(pair + [third]).count == 3 && freed == pair[0], (pair + [third, freed]).map(\.lastPathComponent).joined(separator: ", "))
        manager.close(page, files: false)
        // a favourite and an incognito page have no space to record
        let spaceless = [CaptureLibrary.folder, FileManager.default.temporaryDirectory].map { folder in
            (0..<2).map { _ in host.freshFile(named: "selftest-locks-spaceless", in: folder) }
        }
        record(
            "library locks: nor do two captures of a favourite or an incognito page", spaceless.allSatisfy { $0[0] != $0[1] },
            spaceless.joined().map(\.lastPathComponent).joined(separator: ", "))
    }

    /// easels last shown in `vault`, once no tab and no archive entry names them
    private static func testEaselLocks(manager: TabManager, vault: Space, home: Space) async {
        await Addons.shared.install(.easels)
        guard let service = Addons.easels else { return record("library locks: the Easels add-on is loaded", false) }
        let files = FileManager.default, folder = EaselPages.folder(of: manager.currentProfile)
        var made: [String] = []
        func easel() -> String {
            made.append(service.create(in: folder)?.id ?? "none")
            return made.last!
        }
        func placed(_ id: String) -> String? {
            AppStorageLocation.enqueueDurableNow {}
            return try? String(contentsOf: folder.appendingPathComponent("\(id)/space"), encoding: .utf8)
        }
        func forget(_ id: String) { manager.archive.forget { EaselPages.id(of: $0.url) == id } }
        func hidden(_ id: String) -> Bool {
            vault.requiresUnlock = true
            defer { vault.requiresUnlock = false }
            return EaselPages.locked().contains(id)
        }
        defer {
            for id in made {
                forget(id)
                try? files.removeItem(at: folder.appendingPathComponent(id))
                service.delete(id, in: folder)
            }
        }

        let closed = easel(), before = try? Data(contentsOf: folder.appendingPathComponent("\(closed)/easel.json"))
        let shown = manager.newTab(url: EaselPages.url(closed), select: false, in: vault)
        await settle { EaselPages.canvas(over: shown) != nil }
        manager.close(shown)
        forget(closed)
        let after = try? Data(contentsOf: folder.appendingPathComponent("\(closed)/easel.json"))
        record(
            "library locks: an easel closed in a locked space stays hidden once the archive has forgotten it",
            hidden(closed) && !EaselPages.locked().contains(closed) && placed(closed) == vault.id.uuidString,
            "recorded \(placed(closed) ?? "nothing"), space \(vault.id)")
        record("library locks: easel.json is as it was", before != nil && before == after)

        // the space locks while the easel is open elsewhere, then a page outside asks for it
        vault.requiresUnlock = true
        EaselPages.place(closed, in: home.id)
        let held = placed(closed)
        vault.requiresUnlock = false
        EaselPages.place(closed, in: home.id)
        record(
            "library locks: a locked space's easel is recorded elsewhere only once that space is open",
            held == vault.id.uuidString && placed(closed) == home.id.uuidString && !hidden(closed), "locked \(held ?? "nothing")")

        let open = easel(), tab = manager.newTab(url: EaselPages.url(open), select: false, in: vault)
        await settle { placed(open) == vault.id.uuidString }
        let first = placed(open)
        manager.moveTab(tab, toSpace: home)
        await settle(.seconds(5)) { placed(open) == home.id.uuidString }
        let moved = placed(open), left = hidden(open)
        manager.close(tab)
        record(
            "library locks: an easel moved out of a space isn't hidden with it",
            first == vault.id.uuidString && moved == home.id.uuidString && !left, "first \(first ?? "nothing"), then \(moved ?? "nothing"), hidden \(left)")

        // from a build that recorded no space
        let old = easel(), bare = easel()
        manager.archive.add(id: UUID(), url: EaselPages.url(old), title: "Old", spaceName: home.name, space: home.id, name: nil)
        manager.archive.add(id: UUID(), url: EaselPages.url(old), title: "Old", spaceName: vault.name, space: vault.id, name: nil)
        manager.archive.add(id: UUID(), url: EaselPages.url(old), title: "Old", spaceName: home.name, space: home.id, name: nil)
        vault.requiresUnlock = true
        EaselPages.placeOld()
        vault.requiresUnlock = false
        forget(old)
        record(
            "library locks: an older easel is recorded from the archive, one it never held is left listed",
            hidden(old) && placed(bare) == "" && !hidden(bare), "old \(placed(old) ?? "nothing"), other \(placed(bare) ?? "nothing")")

        vault.requiresUnlock = true
        let easels = deletionDetail(of: vault), empty = Space(name: "SelfTest Library Empty", icon: "lock.fill", profileID: manager.currentProfile.id)
        empty.requiresUnlock = true
        let none = deletionDetail(of: empty), capture = CaptureLibrary.folder.appendingPathComponent("selftest-locks-kept.png")
        try? Data("png".utf8).write(to: capture)
        CaptureSpaces.note(capture, in: vault.id)
        let both = deletionDetail(of: vault)
        CaptureSpaces.note(capture, in: empty.id)
        let captures = deletionDetail(of: empty)
        try? files.removeItem(at: capture)
        let gone = deletionDetail(of: empty)
        CaptureSpaces.note(capture, in: nil)
        vault.requiresUnlock = false
        let unlocked = deletionDetail(of: vault), end = "stay in the Library, without the lock."
        record(
            "library locks: deleting a locked space says which of its easels and captures stay",
            easels.contains("Its easels \(end)") && both.contains("Its easels and captures \(end)") && captures.contains("Its captures \(end)")
                && [none, gone, unlocked].allSatisfy { !$0.contains(end) }, [easels, both, captures, none, gone, unlocked].joined(separator: " / "))
    }
}
#endif
