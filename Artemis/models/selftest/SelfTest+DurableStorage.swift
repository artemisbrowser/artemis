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
    static func testDurableStorage(manager: TabManager) async {
        let url = AppStorageLocation.file("selftest-durable.json")
        let backup = url.appendingPathExtension("bak")
        let aside = url.appendingPathExtension("unreadable")
        let backupAside = backup.appendingPathExtension("unreadable")
        for file in [url, backup, aside, backupAside] { try? FileManager.default.removeItem(at: file) }

        // a session that loses one space to a bad field is set aside, and tab state waits for its recovery
        let sessionURL = AppStorageLocation.file("selftest-session.json")
        let sessionAside = sessionURL.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: sessionAside)
        try? Data("""
            {"spaces":[{"id":"\(UUID())","name":"Kept","tabs":[]},
                       {"id":"\(UUID())","name":"Lost","requiresUnlock":"yes"}]}
            """.utf8).write(to: sessionURL)
        let lossy = SessionStore.load(from: sessionURL)
        let setAside = FileManager.default.fileExists(atPath: sessionAside.path)
        let stray = UUID()
        TabStateStore.save(Data("state".utf8), for: stray, immediately: true)
        let liveAside = SessionStore.fileURL.appendingPathExtension("unreadable")
        let hadAside = FileManager.default.fileExists(atPath: liveAside.path)
        if !hadAside { try? Data("{}".utf8).write(to: liveAside) }
        TabStateStore.sweep(keeping: Set(manager.spaces.flatMap(\.tabs).map(\.id)))
        let held = TabStateStore.read(stray) != nil
        let unowned = Profile.directory(for: UUID())
        try? FileManager.default.createDirectory(at: unowned, withIntermediateDirectories: true)
        SessionStore.save(manager.sessionSnapshot())
        manager.reloadFromDisk()
        let keptFolder = FileManager.default.fileExists(atPath: unowned.path)
        try? FileManager.default.removeItem(at: unowned)
        if !hadAside { try? FileManager.default.removeItem(at: liveAside) }
        TabStateStore.remove(stray, immediately: true)
        for file in [sessionURL, sessionURL.appendingPathExtension("bak"), sessionAside] { try? FileManager.default.removeItem(at: file) }
        record("durable storage: a session that loses a space is set aside, and tab state is kept while it waits",
            lossy?.spaces.map(\.name) == ["Kept"] && setAside && held, "spaces \(lossy?.spaces.map(\.name) ?? []), aside \(setAside), held \(held)")

        record("durable storage: a restore sweeps no profile's data while a lost session may come back", keptFolder)

        struct Payload: Codable, Equatable { var value: String }

        AppStorageLocation.writeDurableNow(try! JSONEncoder().encode(Payload(value: "first")), to: url)
        AppStorageLocation.writeDurableNow(try! JSONEncoder().encode(Payload(value: "second")), to: url)
        let loaded = AppStorageLocation.loadDurable(Payload.self, from: url)
        record("durable: round-trip", loaded == Payload(value: "second"), "got \(loaded?.value ?? "nil")")

        // a corrupt primary must fall back to the rotated backup
        try? Data("{ not json".utf8).write(to: url)
        let recovered = AppStorageLocation.loadDurable(Payload.self, from: url)
        record(
            "durable: recovers from corrupt primary via .bak",
            recovered == Payload(value: "first"), "got \(recovered?.value ?? "nil")")
        record(
            "durable: and keeps the corrupt bytes where no save rotates them away",
            (try? Data(contentsOf: aside)) == Data("{ not json".utf8))
        // neither file is a history, so a history store sets both aside
        HistoryStore(fileURL: url).clear(since: .distantPast)
        let leftover = [aside, backupAside].filter { FileManager.default.fileExists(atPath: $0.path) }
        record(
            "durable: a full clear deletes what was set aside",
            leftover.isEmpty, leftover.map(\.lastPathComponent).joined(separator: ", "))
        for file in leftover { try? FileManager.default.removeItem(at: file) }

        // a clear's write leaves no backup holding what it erased
        AppStorageLocation.writeDurableNow(
            try! JSONEncoder().encode(Payload(value: "cleared")), to: url, keepsBackup: false)
        record(
            "durable: a clear drops the backup",
            !FileManager.default.fileExists(atPath: backup.path)
                && AppStorageLocation.loadDurable(Payload.self, from: url) == Payload(value: "cleared"))

        await testUnusableFiles()
        testSessionLoss(manager.sessionSnapshot())
        await testFullClears()
        testBadRecords()
        testStoreLoss()

        // concurrent writers must not interleave the read-rotate-write: the
        // window where the primary is half-written is exactly the window where
        // another writer would copy it over the good backup
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: backup)
        let big = String(repeating: "x", count: 200_000)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<24 {
                group.addTask {
                    let payload = Payload(value: "\(i)-\(big)")
                    AppStorageLocation.writeDurableNow(
                        try! JSONEncoder().encode(payload), to: url)
                }
            }
        }
        record(
            "durable: concurrent writes leave a readable file",
            AppStorageLocation.loadDurable(Payload.self, from: url) != nil)
        record(
            "durable: and a readable backup",
            AppStorageLocation.loadDurable(Payload.self, from: backup) != nil)

        // every store holding something browsing can't recreate survives a torn primary,
        // driven through real store instances on scratch files. favicons are a cache and
        // excluded
        await recordStoreRecovery("history") { url in
            let store = HistoryStore(fileURL: url)
            store.record(url: URL(string: "https://durable.selftest.example/one")!, title: "one")
            store.saveNow()
            store.record(url: URL(string: "https://durable.selftest.example/two")!, title: "two")
            store.saveNow()
        } reload: { url in
            HistoryStore(fileURL: url).entries.count
        }
        await recordStoreRecovery("archive") { url in
            let store = ArchiveStore(fileURL: url)
            store.add(
                id: UUID(), url: URL(string: "https://durable.selftest.example/a")!, title: "a",
                spaceName: "s", name: nil)
            await settle { FileManager.default.fileExists(atPath: url.path) }
            store.add(
                id: UUID(), url: URL(string: "https://durable.selftest.example/b")!, title: "b",
                spaceName: "s", name: nil)
            await settle {
                FileManager.default.fileExists(atPath: url.appendingPathExtension("bak").path)
            }
        } reload: { url in
            ArchiveStore(fileURL: url).entries.count
        }
        await recordStoreRecovery("zoom") { url in
            let store = ZoomStore(fileURL: url)
            store.setZoom(1.5, for: URL(string: "https://durable.selftest.example/")!)
            await settle { FileManager.default.fileExists(atPath: url.path) }
            store.setZoom(2.0, for: URL(string: "https://durable2.selftest.example/")!)
            await settle {
                FileManager.default.fileExists(atPath: url.appendingPathExtension("bak").path)
            }
        } reload: { url in
            ZoomStore(fileURL: url).levels.count
        }

        await recordQuitSave("archive", empty: "[]") { url in
            let store = ArchiveStore(fileURL: url)
            store.add(id: UUID(), url: URL(string: "https://quit.selftest.example/")!, title: "q", spaceName: "s", name: nil)
            store.saveNow()
        } reload: { ArchiveStore(fileURL: $0).entries.count }
        await recordQuitSave("zoom", empty: "{}") { url in
            let store = ZoomStore(fileURL: url)
            store.setZoom(1.5, for: URL(string: "https://quit.selftest.example/")!)
            store.saveNow()
        } reload: { ZoomStore(fileURL: $0).levels.count }
        await recordQuitSave("routing", empty: "[]") { url in
            let store = RoutingStore(fileURL: url)
            store.add(pattern: "quit.selftest.example", spaceID: UUID())
            store.saveNow()
        } reload: { RoutingStore(fileURL: $0).rules.count }

        let quitApp = WebApps.shared.install(
            URL(string: "https://quit.selftest.example/")!, name: "SelfTest Quit App",
            from: manager.currentSpace, icon: nil)
        var editedQuitApp = quitApp
        editedQuitApp.floats = true
        WebApps.shared.update(editedQuitApp)
        WebApps.shared.saveNow()
        let persistedApps = AppStorageLocation.loadDurable([WebApp].self, from: AppStorageLocation.file("apps.json"))
        record(
            "durable: WebApps saveNow flushes debounced edits synchronously",
            persistedApps?.first(where: { $0.id == quitApp.id })?.floats == true)
        WebApps.shared.remove(quitApp)
        WebApps.shared.saveNow()

        let zoomFile = AppStorageLocation.file("selftest-zoom-debounce.json")
        try? FileManager.default.removeItem(at: zoomFile)
        weak var released: ZoomStore?
        do {
            let store = ZoomStore(fileURL: zoomFile)
            store.setZoom(1.5, for: URL(string: "https://released.selftest.example/")!)
            released = store
        }
        record("durable: a pending debounced save keeps no store alive", released == nil)
        let zoomKept = ZoomStore(fileURL: zoomFile)
        zoomKept.setZoom(1.25, for: URL(string: "https://kept.selftest.example/")!)
        zoomKept.setZoom(2.0, for: URL(string: "https://kept.selftest.example/")!)
        try? await Task.sleep(for: .milliseconds(1200))
        let zoomLanded = ZoomStore(fileURL: zoomFile).levels
        record(
            "durable: a debounced save writes the state as it stands when the write runs",
            zoomLanded == ["kept.selftest.example": 2.0], "\(zoomLanded)")
        zoomKept.setZoom(1.0, for: URL(string: "https://kept.selftest.example/")!)
        zoomKept.saveNow()
        try? FileManager.default.removeItem(at: zoomFile)
        try? FileManager.default.removeItem(at: zoomFile.appendingPathExtension("bak"))

        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: backup)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-durable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sealed = root.appendingPathComponent("sealed", isDirectory: true)
        let one = sealed.appendingPathComponent("one.json"), two = sealed.appendingPathComponent("two.json")
        func encoded(_ value: String) -> Data { try! JSONEncoder().encode(Payload(value: value)) }
        func load(_ file: URL) -> String { AppStorageLocation.loadDurable(Payload.self, from: file)?.value ?? "nil" }
        func changeACL(_ arguments: String...) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/chmod")
            process.arguments = arguments + [sealed.path]
            if (try? process.run()) != nil { process.waitUntilExit() }
        }

        let missing = root.appendingPathComponent("missing/store.json")
        AppStorageLocation.writeDurableNow(encoded("recreated"), to: missing)
        record("durable: a write into a missing folder recreates it", load(missing) == "recreated", "got \(load(missing))")

        let gone = root.appendingPathComponent("gone", isDirectory: true)
        let late = gone.appendingPathComponent("late.json")
        AppStorageLocation.writeDurableNow(encoded("early"), to: late)
        AppStorageLocation.discardWrites(under: gone)
        AppStorageLocation.removeDiscarded(gone)
        AppStorageLocation.writeDurableNow(encoded("late"), to: late)
        record(
            "durable: a write under a discarded folder never recreates it",
            !FileManager.default.fileExists(atPath: gone.path), "got \(load(late))")
        AppStorageLocation.keepWrites(under: gone)
        AppStorageLocation.writeDurableNow(encoded("back"), to: late)
        record("durable: a folder kept again takes writes", load(late) == "back", "got \(load(late))")

        func exists(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: Profile.directory(for: id).path) }
        let deleted = Profile(name: "SelfTest Deleted", icon: "person")
        _ = deleted.file("history.json")
        let hadFolder = exists(deleted.id)
        deleted.discardFiles()
        await settle { !exists(deleted.id) }
        _ = deleted.file("history.json")
        _ = AgentChats.folder(deleted)
        record("durable: a deleted profile's lingering object makes no folder", hadFolder && !exists(deleted.id))

        let visited = manager.createProfile(name: "SelfTest Visited", icon: "person")
        let page = URL(string: "https://deleted-profile.selftest.example/")!
        visited.history.record(url: page, title: "Visited")
        visited.archive.add(id: UUID(), url: page, title: "Visited", spaceName: "SelfTest", name: nil)
        let pending = exists(visited.id)
            && !FileManager.default.fileExists(atPath: visited.file("history.json").path)
        manager.deleteProfile(visited)
        // past the stores' 1 s debounce
        try? await Task.sleep(for: .seconds(2.5))
        record(
            "durable: a deleted profile's pending saves never bring its folder back",
            pending && !exists(visited.id), "pending \(pending), folder \(exists(visited.id))")

        let orphan = UUID(), holding = UUID(), owned = UUID()
        for id in [orphan, holding, owned] {
            try? FileManager.default.createDirectory(at: Profile.directory(for: id), withIntermediateDirectories: true)
        }
        try? encoded("kept").write(to: Profile.directory(for: holding).appendingPathComponent("history.json"))
        Profile.sweepEmptyFolders(keeping: Set(BrowserCore.shared.profiles.map(\.id) + [owned]))
        record(
            "durable: the launch sweep takes only an empty folder no profile owns",
            !exists(orphan) && exists(holding) && exists(owned),
            "orphan \(exists(orphan)), holding \(exists(holding)), owned \(exists(owned))")
        for id in [holding, owned] { try? FileManager.default.removeItem(at: Profile.directory(for: id)) }

        // a full disk, stood in for by `writeFailure`: nothing real is filled
        func retryQueued() -> Bool {
            var queued = false
            AppStorageLocation.enqueueDurableNow { queued = AppStorageLocation.isRetryQueued }
            return queued
        }
        await settle(.seconds(35)) { !retryQueued() }
        let stores = (1...6).map { root.appendingPathComponent("full/store\($0).json") }
        let outOfSpace = NSError(
            domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "You can’t save the file “store1.json” because the volume “Macintosh HD” is out of space."
            ])
        func fill(_ isFull: (@Sendable (URL) -> Bool)?) {
            AppStorageLocation.enqueueDurableNow {
                AppStorageLocation.writeFailure = isFull.map { isFull in { isFull($0) ? outOfSpace : nil } }
            }
        }
        for store in stores {
            AppStorageLocation.writeDurableNow(encoded("old"), to: store)
            AppStorageLocation.writeDurableNow(encoded("kept"), to: store)
        }
        try? Data("{ torn".utf8).write(to: stores[0])
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 0.5 }
        let filledAt = Date.now
        // the backups still fit: only the stores themselves are refused
        let refuses: @Sendable (URL) -> Bool = { $0.pathExtension == "json" }
        /// the notice, behind every change the writes so far have queued on main
        func notice() async -> AppStorageLocation.SaveFailure? {
            await withCheckedContinuation { drained in DispatchQueue.main.async { drained.resume() } }
            return StorageNotice.shared.failure
        }
        /// how tall the sidebar's pill stands: nothing while no save is failing
        func pillHeight() -> CGFloat {
            NSHostingView(rootView: StoragePill().environment(TooltipState())).fittingSize.height
        }
        fill(refuses)
        for value in ["new", "newer"] {
            for store in stores { AppStorageLocation.writeDurableNow(encoded(value), to: store) }
        }
        let survivors = stores.dropFirst().map(load)
        record(
            "durable: a save failing on a full disk leaves the file as it was",
            survivors.allSatisfy { $0 == "kept" }, "got \(survivors)")
        record(
            "durable: and never copies a damaged file over its good backup",
            load(stores[0]) == "old", "got \(load(stores[0]))")
        let events = Diagnostics.recent
            .filter { $0.t >= filledAt && $0.area == "storage" && $0.message.hasPrefix("save failed") }.map(\.message)
        record(
            "durable: six stores failing on a full disk log one event, naming no file or volume",
            events == ["save failed: disk full"], "\(events)")
        record(
            "durable: and raise the sidebar's notice",
            await notice() == .diskFull && pillHeight() >= 28, "pill \(pillHeight())")
        fill { $0 != stores[5] && refuses($0) }
        AppStorageLocation.writeDurableNow(encoded("newer"), to: stores[5])
        record("durable: the notice stays while any save is still failing", await notice() == .diskFull)
        fill(nil)
        await settle(.seconds(8)) { stores.dropFirst().allSatisfy { load($0) == "newer" } }
        // the retry round that landed them has finished
        AppStorageLocation.enqueueDurableNow {}
        let landed = stores.map(load)
        record(
            "durable: every failed save lands by itself once space returns",
            landed.allSatisfy { $0 == "newer" }, "got \(landed)")
        record(
            "durable: and the notice goes with the last of them",
            await notice() == nil && pillHeight() < 28, "pill \(pillHeight())")
        let freed = stores[1].appendingPathExtension("bak")
        fill { $0 == stores[1] && FileManager.default.fileExists(atPath: freed.path) }
        AppStorageLocation.writeDurableNow(encoded("cleared"), to: stores[1], keepsBackup: false)
        record(
            "durable: a clear on a full disk lands in the space its backup frees",
            load(stores[1]) == "cleared" && !FileManager.default.fileExists(atPath: freed.path),
            "got \(load(stores[1]))")
        fill(nil)
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 30 }
        await settle(.seconds(8)) { !retryQueued() }

        // space returns for a site permission, not for a file of 200 KB
        let tooBig = root.appendingPathComponent("full/big.json"), sites = root.appendingPathComponent("full/permissions.json")
        let site = "https://retry.selftest.example", permissions = SitePermissionStore(fileURL: sites)
        let attempts = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        permissions.set(.allow, for: site, .camera, ephemeral: false)
        AppStorageLocation.enqueueDurableNow {}
        fill(refuses)
        AppStorageLocation.writeDurableNow(Data(repeating: 32, count: 200_000), to: tooBig)
        permissions.set(.deny, for: site, .camera, ephemeral: false)
        fill { url in
            if url == tooBig { attempts.withLock { $0.append(.now) } }
            return url == tooBig
        }
        func saved() -> PermissionDecision? { SitePermissionStore(fileURL: sites).decision(for: site, .camera, ephemeral: false) }
        let before = saved(), freedAt = ContinuousClock.now
        AppStorageLocation.writeDurableNow(encoded("other"), to: stores[5])
        await settle(.seconds(5)) { saved() == .deny }
        record(
            "durable: a refused site permission is on disk within 5 s of another save landing",
            before == .allow && saved() == .deny, "\(ContinuousClock.now - freedAt)")
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 3 }
        while ContinuousClock.now - freedAt < .seconds(11) {
            AppStorageLocation.writeDurableNow(encoded("other"), to: stores[5])
            try? await Task.sleep(for: .milliseconds(100))
        }
        let tries = attempts.withLock { $0 }, gaps = zip(tries.dropFirst(), tries).map { $0 - $1 }
        record(
            "durable: a file that still doesn't fit is tried once a turn, however many other saves land",
            gaps.count >= 2 && gaps.allSatisfy { $0 >= .seconds(3) }, "\(gaps)")
        fill(nil)
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 30 }
        await settle(.seconds(35)) { !retryQueued() }

        // a file where its folder should be fails the write
        let blocker = root.appendingPathComponent("blocker")
        let blocked = blocker.appendingPathComponent("store.json")
        func failWrite() {
            try? FileManager.default.removeItem(at: blocker)
            FileManager.default.createFile(atPath: blocker.path, contents: nil)
            AppStorageLocation.writeDurableNow(encoded("held"), to: blocked)
        }
        failWrite()
        try? FileManager.default.removeItem(at: blocker)
        AppStorageLocation.retryUnsavedNow()
        record("durable: the quit retry lands a failed write", load(blocked) == "held", "got \(load(blocked))")
        failWrite()
        try? FileManager.default.removeItem(at: blocker)
        let gate = DispatchSemaphore(value: 0)
        AppStorageLocation.enqueueDurable { gate.wait() }
        let began = ContinuousClock.now
        AppStorageLocation.retryUnsavedNow(within: 0.05)
        let waited = ContinuousClock.now - began
        let early = load(blocked)
        gate.signal()
        AppStorageLocation.enqueueDurableNow {}
        record(
            "durable: the quit retry stops waiting on a held queue",
            waited < .seconds(1) && early == "nil" && load(blocked) == "held",
            "waited \(waited), got \(early) then \(load(blocked))")

        func retry() { AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryUnsaved() } }
        failWrite()
        try? FileManager.default.removeItem(at: blocker)
        AppStorageLocation.writeDurableNow(encoded("cleared"), to: blocked, keepsBackup: false)
        retry()
        record("durable: a retry never undoes a clear that landed after the failed write", load(blocked) == "cleared", "got \(load(blocked))")
        failWrite()
        AppStorageLocation.writeDurableNow(encoded("cleared"), to: blocked, keepsBackup: false)
        try? FileManager.default.removeItem(at: blocker)
        retry()
        record("durable: and retries a clear that failed after it, not the write before", load(blocked) == "cleared", "got \(load(blocked))")

        // a file where a profile's chats folder should be fails their saves
        let owner = Profile(name: "SelfTest Retry", icon: "person")
        let chats = owner.file("AgentChats")
        FileManager.default.createFile(atPath: chats.path, contents: nil)
        let kept = AgentChat(id: UUID(), name: "kept", space: UUID(), updated: .now, entries: [])
        let removed = AgentChat(id: UUID(), name: "removed", space: UUID(), updated: .now, entries: [])
        for chat in [kept, removed] { AgentChats.shared.save(chat, in: owner) }
        AgentChats.shared.delete(removed.id, in: owner)
        AppStorageLocation.enqueueDurableNow {}
        try? FileManager.default.removeItem(at: chats)
        retry()
        func saved(_ chat: AgentChat) -> Bool {
            FileManager.default.fileExists(atPath: chats.appending(path: "\(chat.id.uuidString).json").path)
        }
        record(
            "durable: a retry writes back a kept chat, never one deleted while it waited",
            saved(kept) && !saved(removed), "kept \(saved(kept)), removed \(saved(removed))")

        let wedge = owner.file("wedge")
        FileManager.default.createFile(atPath: wedge.path, contents: nil)
        AppStorageLocation.writeDurableNow(encoded("held"), to: wedge.appendingPathComponent("store.json"))
        owner.discardFiles()
        await settle { !exists(owner.id) }
        retry()
        record("durable: a retry never brings a deleted profile's folder back", !exists(owner.id))

        try? FileManager.default.createDirectory(at: sealed, withIntermediateDirectories: true)
        AppStorageLocation.writeDurableNow(encoded("kept"), to: one)
        AppStorageLocation.writeDurableNow(encoded("kept again"), to: one)

        // this ACL refuses new files in the folder while the ones in it can still be removed
        changeACL("+a", "everyone deny add_file")
        guard !FileManager.default.createFile(atPath: sealed.appendingPathComponent("probe").path, contents: nil) else {
            return note("durable: failed-write records skipped: the scratch folder took no ACL")
        }
        let sealedAt = Date.now
        let oneBackup = one.appendingPathExtension("bak")
        AppStorageLocation.writeDurableNow(encoded("cleared"), to: one, keepsBackup: false)
        record(
            "durable: a failed clear keeps the file it could not replace, without its backup",
            load(one) == "kept again" && !FileManager.default.fileExists(atPath: oneBackup.path), "got \(load(one))")
        AppStorageLocation.writeDurableNow(encoded("after"), to: one)
        AppStorageLocation.writeDurableNow(encoded("kept too"), to: two)
        let logged = Diagnostics.recent
            .filter { $0.t >= sealedAt && $0.area == "storage" && $0.message.hasPrefix("save failed: ") }.map(\.message)
        record(
            "durable: two files failing for one cause log one storage event, naming no file",
            logged.count == 1 && !logged.contains { $0.contains("json") }, "\(logged)")
        changeACL("-N")
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryUnsaved() }
        record(
            "durable: a failed write is retried until it lands",
            load(one) == "after" && load(two) == "kept too", "got \(load(one)), \(load(two))")
        record(
            "durable: and a write behind a failed clear backs up nothing it erased",
            !FileManager.default.fileExists(atPath: oneBackup.path))
        await settle { StorageNotice.shared.failure == nil }
        record("durable: the group leaves no save failing and no notice up", StorageNotice.shared.failure == nil)
    }

    /// a store file no load can use never takes the backup's place, and a full clear leaves nothing of it
    private static func testUnusableFiles() async {
        struct Payload: Codable, Equatable { var value: String }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("selftest-unusable-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        func write(_ value: String, to url: URL) {
            AppStorageLocation.writeDurableNow(try! JSONEncoder().encode(Payload(value: value)), to: url)
        }
        func plain(_ url: URL) -> String {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Payload.self, from: $0) }?.value ?? "nil"
        }
        func mode(_ url: URL) -> Int { (try? files.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int ?? 0 }
        func forbid(_ url: URL) { try? files.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path) }
        func left(_ url: URL) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(url.lastPathComponent) }.sorted()
        }

        let locked = folder.appendingPathComponent("locked.json"), backup = locked.appendingPathExtension("bak")
        write("first", to: locked)
        write("second", to: locked)
        forbid(locked)
        let began = Date.now
        let recovered = AppStorageLocation.loadDurable(Payload.self, from: locked)?.value ?? "nil"
        write("third", to: locked)
        let aside = locked.appendingPathExtension("unreadable")
        let isAside = files.fileExists(atPath: aside.path)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
        record(
            "durable: a file that can't be read is set aside whole, and the save after it keeps the good backup",
            recovered == "first" && isAside && plain(aside) == "second" && plain(locked) == "third" && plain(backup) == "first",
            "loaded \(recovered), aside \(plain(aside)), now \(plain(locked)), backup \(plain(backup))")
        record(
            "durable: the file written in its place has normal permissions", mode(locked) & 0o600 == 0o600,
            String(mode(locked), radix: 8))
        let logged = Diagnostics.recent.filter { $0.t >= began && $0.area == "storage" }.map(\.message)
        record(
            "durable: a file that can't be read logs one event, naming no file",
            logged.count == 1 && !logged[0].contains("locked"), "\(logged)")

        let late = folder.appendingPathComponent("late.json")
        write("first", to: late)
        write("second", to: late)
        forbid(late)
        write("third", to: late)
        record(
            "durable: a file that turned unreadable since its load never replaces the backup",
            plain(late) == "third" && plain(late.appendingPathExtension("bak")) == "first" && mode(late) & 0o600 == 0o600,
            "now \(plain(late)), backup \(plain(late.appendingPathExtension("bak"))), mode \(String(mode(late), radix: 8))")

        let torn = folder.appendingPathComponent("torn.json")
        write("first", to: torn)
        write("second", to: torn)
        for damage in ["{ one", "{ two", "{ three"] {
            try? Data(damage.utf8).write(to: torn)
            _ = AppStorageLocation.loadDurable(Payload.self, from: torn)
            write("after", to: torn)
            try? files.removeItem(at: torn)
        }
        let kept = ["unreadable", "unreadable2"].map { (try? String(contentsOf: torn.appendingPathExtension($0), encoding: .utf8)) ?? "nil" }
        record(
            "durable: a save after a damaged file keeps the good backup, and the first and latest damaged files stay",
            plain(torn.appendingPathExtension("bak")) == "first" && kept == ["{ one", "{ three"],
            "backup \(plain(torn.appendingPathExtension("bak"))), kept \(kept)")

        let cleared = folder.appendingPathComponent("cleared.json")
        for _ in 0..<2 {
            for file in [cleared, cleared.appendingPathExtension("bak")] {
                try? Data("{ torn".utf8).write(to: file)
                forbid(file)
            }
            _ = HistoryStore(fileURL: cleared)
        }
        let before = left(cleared)
        HistoryStore(fileURL: cleared).clear(since: .distantPast)
        record(
            "durable: a full clear of a store that couldn't be read leaves only an empty list on disk",
            before.count == 5 && left(cleared) == ["cleared.json"] && (try? Data(contentsOf: cleared)) == Data("[]".utf8), "had \(before), left \(left(cleared))")

        let addresses = folder.appendingPathComponent("autofill.json")
        try? Data("{ torn".utf8).write(to: addresses)
        let vault = CardVault(put: { _, _ in true }, read: { _ in nil }, delete: { _ in })
        let states = (0..<2).map { _ in
            let store = AutofillStore(file: addresses, vault: vault)
            store.saveNow()
            return store.isUnreadable
        }
        record(
            "durable: an autofill file that won't decode stays marked at the next launch, with nothing written over it",
            states == [true, true] && !left(addresses).contains("autofill.json.bak") && plain(addresses) == "nil", "\(states) \(left(addresses))")

        let bare = folder.appendingPathComponent("certificates.json")
        try? JSONEncoder().encode(["bare.selftest.example": Data([1])]).write(to: bare)
        let trust = CertificateTrust(fileURL: bare, strictURL: folder.appendingPathComponent("strict.json"))
        record(
            "durable: certificate exceptions in the old format load without counting as damaged",
            trust.hasException(for: "bare.selftest.example") && left(bare) == ["certificates.json"], "\(left(bare))")
    }

    /// one record a store can't decode costs that record, and the file it came from stays aside
    private static func testBadRecords() {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("selftest-records-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        func json(_ url: URL) -> Any? { (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
        func write(_ value: Any, to url: URL) { try? JSONSerialization.data(withJSONObject: value).write(to: url) }

        let trail = folder.appendingPathComponent("history.json")
        let history = HistoryStore(fileURL: trail)
        for name in ["one", "two"] { history.record(url: URL(string: "https://\(name).records.selftest.example/")!, title: name) }
        history.saveNow()
        write((json(trail) as? [Any] ?? []) + [["title": "no url"]], to: trail)
        let read = HistoryStore(fileURL: trail)
        record("records: a bad history entry costs only itself", read.entries.count == 2, "\(read.entries.count) of 2 entries")
        record(
            "records: the store counts as having lost something, and the file as it was stays aside",
            AppStorageLocation.isLost(at: trail)
                && (json(trail.appendingPathExtension("unreadable")) as? [Any])?.count == 3)

        let sites = folder.appendingPathComponent("permissions.json")
        let answer = SitePermissionRecord(origin: "https://records.selftest.example", decisions: [:], updated: .now)
        var rows = (try? JSONEncoder().encode([answer.origin: answer])).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        rows["https://newer.selftest.example"] = ["origin": 7]
        write(rows, to: sites)
        let permissions = SitePermissionStore(fileURL: sites)
        record("records: a bad site answer costs only itself", Array(permissions.records.keys) == [answer.origin], "\(permissions.records.count) of 1 site")

        let rules = folder.appendingPathComponent("routing.json")
        write([["bad": true]], to: rules)
        let good = try? JSONEncoder().encode([RoutingRule(pattern: "records.selftest.example", spaceID: UUID())])
        try? good?.write(to: rules.appendingPathExtension("bak"))
        record("records: a file with no good record at all falls back to its backup", good != nil && RoutingStore(fileURL: rules).rules.count == 1)

        let suite = "selftest-records-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved: [[String: Any]] = [
            ["id": "whole", "source": "chrome", "isEnabled": true, "isPinned": false], ["id": "torn", "source": "chrome", "isEnabled": true],
        ]
        let data = try? JSONSerialization.data(withJSONObject: saved)
        defaults.set(data, forKey: ExtensionManager.recordsKey)
        let extensions = ExtensionManager.savedRecords(in: defaults).map(\.id)
        record(
            "records: a bad extension record costs only itself, and the list as it was is kept",
            extensions == ["whole"] && defaults.data(forKey: ExtensionManager.unreadableRecordsKey) == data, "\(extensions)")
    }

    /// a clear of everything leaves none of a store's text in any file beside it
    private static func testFullClears() async {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("selftest-clears-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let word = "vexilcrane", page = URL(string: "https://vexilcrane.selftest.example/")!
        func holding(_ name: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
                $0.hasPrefix(name) && (try? Data(contentsOf: folder.appendingPathComponent($0)))?.range(of: Data(word.utf8)) != nil
            }.sorted()
        }
        func check(_ what: String, _ name: String, _ clear: () async -> Void) async {
            let before = holding(name)
            await clear()
            record("clear: \(what)", !before.isEmpty && holding(name).isEmpty, "had \(before), left \(holding(name))")
        }

        let history = HistoryStore(fileURL: folder.appendingPathComponent("history.json"))
        history.record(url: page, title: "Page")
        history.saveNow()
        history.forget { _ in true }
        history.saveNow()
        // builds before kept one of the forgotten visits
        try? Data(#"[{"title":"\#(word)"}]"#.utf8).write(to: folder.appendingPathComponent("history.json.bak"))
        await check("an empty history's backup goes too", "history.json") { history.clear(since: .distantPast) }

        let archive = ArchiveStore(fileURL: folder.appendingPathComponent("archive.json"))
        archive.add(id: UUID(), url: page, title: "Page", spaceName: "SelfTest", name: nil)
        archive.saveNow()
        archive.forget { _ in true }
        archive.saveNow()
        await check("an empty archive's backup goes too", "archive.json") { archive.clear(since: .distantPast) }

        let zoom = ZoomStore(fileURL: folder.appendingPathComponent("zoom.json"))
        for level in [1.5, ZoomStore.defaultZoom] {
            zoom.setZoom(level, for: page)
            zoom.saveNow()
        }
        await check("an empty zoom list's backup goes too", "zoom.json") { zoom.clear() }

        let names = TabNameStore(file: folder.appendingPathComponent("tabnames.json"))
        names.setGenerated("Page", from: word, for: page)
        names.saveNow()
        names.setGenerated("Page 2", from: word, for: page)
        names.saveNow()
        await check("a generated tab name leaves its backup too", "tabnames.json") { names.eraseGenerated() }
        let tornNames = folder.appendingPathComponent("torn-names.json")
        try? Data("{ \(word)".utf8).write(to: tornNames)
        await check("tab names that couldn't be read go too", "torn-names.json") { TabNameStore(file: tornNames).eraseGenerated() }

        let addresses = folder.appendingPathComponent("autofill.json")
        try? Data("{ \(word)".utf8).write(to: addresses)
        let numbers = OSAllocatedUnfairLock(initialState: ["one", "one.cvc", "two"])
        let autofill = AutofillStore(
            file: addresses,
            vault: CardVault(
                put: { _, _ in true }, read: { _ in nil }, delete: { id in numbers.withLock { $0.removeAll { $0 == id } } },
                accounts: { numbers.withLock { $0 } }))
        await check("addresses and cards that couldn't be read go too", "autofill.json") { autofill.eraseUnreadable() }
        let left = numbers.withLock { $0 }
        record(
            "clear: the unread cards' numbers go too, and the store saves again", left.isEmpty && !autofill.isUnreadable
                && !AutofillStore(file: addresses, vault: CardVault(put: { _, _ in true }, read: { _ in nil }, delete: { _ in })).isUnreadable,
            "\(left)")

        let database = folder.appendingPathComponent("pages.sqlite")
        try? Data(String(repeating: "\(word) ", count: 2000).utf8).write(to: database)
        let index = FullTextIndex(fileURL: database)
        var recent = true, all = false
        await check("a page-text index that can't be read goes too", "pages.sqlite") {
            recent = await index.clear(since: .now - 3600)
            all = await index.clear(since: .distantPast)
        }
        await index.record(url: page, title: "Page", body: "selftest quarrelwort")
        let hits = await index.search("quarrelwort").count
        record("clear: that index works again, and a clear of the last hour alone starts it over", recent && all && hits == 1, "\(recent) \(all) \(hits)")
        await index.close()
    }

    /// a session file that lost anything holds the sweeps for 30 days, over launches and saves
    private static func testSessionLoss(_ session: BrowsingSession) {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("selftest-session-loss-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let good = (try? JSONEncoder().encode(session)) ?? Data(), torn = Data("{ torn".utf8)
        func place(_ name: String, _ main: Data?, _ backup: Data?) -> URL {
            let url = folder.appendingPathComponent("\(name).json")
            try? main?.write(to: url)
            try? backup?.write(to: url.appendingPathExtension("bak"))
            return url
        }
        func left(_ url: URL) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(url.lastPathComponent) }.sorted()
        }
        func date(_ url: URL, _ days: Double) {
            for name in left(url) where name != url.lastPathComponent {
                try? files.setAttributes(
                    [.modificationDate: Date(timeIntervalSinceNow: days * 86400)], ofItemAtPath: folder.appendingPathComponent(name).path)
            }
        }

        let cases: [(String, Data?, Data?)] = [
            ("both-torn", torn, torn), ("empty", Data(), nil), ("both-empty", Data(), Data()), ("torn-backup-alone", nil, torn),
            ("empty-over-good", Data(), good), ("torn-over-good", torn, good), ("backup-alone", nil, good),
        ]
        var missed: [String] = [], unsaved: [String] = []
        for (name, main, backup) in cases {
            let url = place(name, main, backup)
            _ = SessionStore.load(from: url)
            if !SessionStore.awaitsRecovery(url) { missed.append(name) }
            for _ in 0..<2 {
                AppStorageLocation.writeDurableNow(good, to: url)
                if SessionStore.load(from: url) == nil || !SessionStore.awaitsRecovery(url) { unsaved.append(name) }
            }
        }
        record("session loss: every way a session file can lose tabs is marked before the first save", missed.isEmpty, "unmarked \(missed)")
        record("session loss: the mark outlasts saves and later launches", unsaved.isEmpty, "gone in \(Set(unsaved).sorted())")

        let fresh = place("fresh", nil, nil), fine = place("fine", good, good)
        for url in [fresh, fine] { _ = SessionStore.load(from: url) }
        record(
            "session loss: a first launch and a good file mark nothing",
            !SessionStore.awaitsRecovery(fresh) && !SessionStore.awaitsRecovery(fine) && left(fresh).isEmpty && left(fine).count == 2,
            "\(left(fresh) + left(fine))")

        let dated = place("dated", Data(), nil)
        _ = SessionStore.load(from: dated)
        var held: [Bool] = []
        for days in [-31.0, -29, 400] {
            date(dated, days)
            held.append(SessionStore.awaitsRecovery(dated))
        }
        try? files.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        held.append(SessionStore.awaitsRecovery(dated))
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        record(
            "session loss: the mark ends after 30 days, and one dated ahead or out of reach still counts",
            held == [false, true, true, true], "\(held)")

        let refused = place("refused", torn, torn)
        func refuse(_ on: Bool) {
            AppStorageLocation.enqueueDurableNow {
                AppStorageLocation.writeFailure = { on && $0.pathExtension == "lost" ? CocoaError(.fileWriteOutOfSpace) : nil }
            }
        }
        refuse(true)
        _ = SessionStore.load(from: refused)
        let waits = SessionStore.awaitsRecovery(refused)
        AppStorageLocation.writeDurableNow(good, to: refused)
        let untouched = (try? Data(contentsOf: refused)) == torn
        refuse(false)
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryUnsaved() }
        let landed = (try? Data(contentsOf: refused)) == good
        record(
            "session loss: while the mark can't be written, nothing is swept and no save replaces the lost file",
            waits && untouched && landed && SessionStore.awaitsRecovery(refused), "waits \(waits), untouched \(untouched), landed \(landed)")
    }

    /// a store's loss lasts until its rows are back on disk, or the person clears it
    private static func testStoreLoss() {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("selftest-store-loss-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        func lost(_ name: String) -> (URL, ZoomStore) {
            let url = folder.appendingPathComponent("\(name).json")
            try? Data("{ torn".utf8).write(to: url)
            return (url, ZoomStore(fileURL: url))
        }
        func flush() { AppStorageLocation.enqueueDurableNow {} }

        let (kept, store) = lost("kept")
        store.setZoom(1.5, for: URL(string: "https://loss.selftest.example/")!)
        store.saveNow()
        let outlasts = AppStorageLocation.isLost(at: kept)
        AppStorageLocation.endLoss(at: kept)
        flush()
        record(
            "store loss: it outlasts a save, and ends once the store is whole",
            outlasts && !AppStorageLocation.isLost(at: kept) && ZoomStore(fileURL: kept).levels.count == 1, "outlasts \(outlasts)")

        let (full, unsaved) = lost("full")
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = { $0.pathExtension == "json" ? CocoaError(.fileWriteOutOfSpace) : nil }
        }
        unsaved.setZoom(1.5, for: URL(string: "https://loss.selftest.example/")!)
        unsaved.saveNow()
        AppStorageLocation.endLoss(at: full)
        flush()
        let stands = AppStorageLocation.isLost(at: full)
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = nil
            AppStorageLocation.retryUnsaved()
        }
        record("store loss: it stands while the rows put back have yet to reach the disk", stands)

        let (cleared, empty) = lost("cleared")
        empty.clear()
        record(
            "store loss: clearing a store that came up empty ends it and saves the clear",
            !AppStorageLocation.isLost(at: cleared) && (try? Data(contentsOf: cleared)) == Data("{}".utf8))
    }

    /// one change written by `saveNow` is on disk when it returns; a debounced write of an
    /// older snapshot landing afterwards is dropped, and a newer one still lands
    private static func recordQuitSave(
        _ name: String, empty: String, change: (URL) -> Void, reload: (URL) -> Int
    ) async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quitsave-\(name)-\(UUID().uuidString).json")
        let stale = AppStorageLocation.snapshotTime()
        change(url)
        record("quit save: \(name) is on disk when saveNow returns", reload(url) == 1)
        AppStorageLocation.writeDurable(Data(empty.utf8), to: url, takenAt: stale)
        try? await Task.sleep(for: .seconds(1.5))
        record("quit save: \(name) drops a late, older debounced write", reload(url) == 1)
        AppStorageLocation.writeDurable(Data(empty.utf8), to: url, takenAt: AppStorageLocation.snapshotTime())
        await settle { reload(url) == 0 }
        record("quit save: \(name) still takes a newer debounced write", reload(url) == 0)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("bak"))
    }

    /// Write two records through a real store, corrupt the primary, and reopen:
    /// a store on the rotating path comes back with the first write, one writing
    /// plain atomic comes back empty.
    private static func recordStoreRecovery(
        _ name: String,
        write: (URL) async -> Void,
        reload: (URL) -> Int
    ) async {
        let url = AppStorageLocation.file("selftest-\(name).json")
        let backup = url.appendingPathExtension("bak")
        let files = [url, backup, url.appendingPathExtension("unreadable")]
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        for file in files { try? FileManager.default.removeItem(at: file) }

        await write(url)
        record(
            "durable: \(name) keeps a backup copy",
            FileManager.default.fileExists(atPath: backup.path))
        try? Data("{ torn".utf8).write(to: url)
        let recovered = reload(url)
        record(
            "durable: \(name) survives a torn primary", recovered > 0,
            "\(recovered) entries came back")
    }
}
#endif
