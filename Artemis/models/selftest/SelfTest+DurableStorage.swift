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
        let held = TabStateStore.load(stray) != nil
        if !hadAside { try? FileManager.default.removeItem(at: liveAside) }
        TabStateStore.remove(stray, immediately: true)
        for file in [sessionURL, sessionURL.appendingPathExtension("bak"), sessionAside] { try? FileManager.default.removeItem(at: file) }
        record("durable storage: a session that loses a space is set aside, and tab state is kept while it waits",
            lossy?.spaces.map(\.name) == ["Kept"] && setAside && held, "spaces \(lossy?.spaces.map(\.name) ?? []), aside \(setAside), held \(held)")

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
        let attempts = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        let filledAt = Date.now
        // the backups still fit: only the stores themselves are refused
        let refuses: @Sendable (URL) -> Bool = { url in
            if url == stores[0] { attempts.withLock { $0.append(.now) } }
            return url.pathExtension == "json"
        }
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
        await settle(.seconds(8)) { attempts.withLock { $0.count } >= 4 }
        let tries = attempts.withLock { $0 }
        if tries.count >= 4 {
            let first = tries[2] - tries[0], second = tries[3] - tries[2]
            record(
                "durable: each retry of a failing save waits longer than the last",
                second - first > .milliseconds(200), "waited \(first), then \(second)")
        } else {
            record("durable: each retry of a failing save waits longer than the last", false, "\(tries.count) tries")
        }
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
