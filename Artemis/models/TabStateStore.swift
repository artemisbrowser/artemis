// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os

/// one file per tab holding its `WKWebView.interactionState`: scroll position,
/// form contents and the back/forward list. a missing blob only costs the tab
/// its history, so failures return nil. never write an incognito tab here
enum TabStateStore {
    /// a larger blob is dropped rather than written; the tab restores at its url
    private static let maxBlobBytes = 512 * 1024
    /// every read, write and delete runs here in call order
    private nonisolated static let queue = DispatchQueue(label: "com.artemis.tabstate", qos: .utility)
    /// `by` is each tab's newest save; a queued write that is no longer it, or whose tab was removed, skips.
    /// `written` holds the newest saves' bytes as they went to disk, by save, up to `maxWrittenBytes`
    private nonisolated static let latest = OSAllocatedUnfairLock(
        initialState: (next: UInt64(0), by: [UUID: UInt64](), written: [UInt64: Data]()))
    private nonisolated static let maxWrittenBytes = 2 * 1024 * 1024

    private nonisolated static let directory: URL = {
        let dir = AppStorageLocation.directory.appendingPathComponent("tabstate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// every id with a file, and more: listed once, after the writes queued before it;
    /// a save adds its id before queueing, so an id missing here has no file
    private static var held: Set<UUID> = queue.sync {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    private nonisolated static func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).state")
    }

    /// `state` is WebKit's opaque `interactionState`; anything but non-empty `Data`
    /// removes the file. `immediately` is for app termination, where a queued
    /// write dies with the process
    static func save(_ state: Any?, for id: UUID, immediately: Bool = false) {
        guard let data = state as? Data, !data.isEmpty, data.count <= maxBlobBytes else {
            remove(id, immediately: immediately)
            return
        }
        held.insert(id)
        forget(id)
        let generation = latest.withLock { state in
            state.next &+= 1
            state.by[id] = state.next
            return state.next
        }
        let url = file(id)
        let write: @Sendable () -> Void = {
            guard latest.withLock({ $0.by[id] == generation }) else { return }
            if let clean = SecretText.cleaned(data) {
                guard (try? clean.write(to: url, options: .atomic)) != nil else { return }
                latest.withLock { state in
                    guard state.by[id] == generation else { return }
                    state.written[generation] = clean
                    while state.written.values.reduce(0, { $0 + $1.count }) > maxWrittenBytes, let oldest = state.written.keys.min() {
                        state.written[oldest] = nil
                    }
                }
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if immediately { queue.sync(execute: write) } else { queue.async(execute: write) }
    }

    static func load(_ id: UUID) -> Data? {
        guard held.contains(id) else { return nil }
        if let recent = latest.withLock({ state in state.by[id].flatMap { state.written[$0] } }) { return recent }
        return read(id)
    }

    /// the file itself, after every write queued before
    static func read(_ id: UUID) -> Data? {
        let url = file(id)
        return queue.sync { try? Data(contentsOf: url) }
    }

    private static func forget(_ id: UUID) {
        latest.withLock { state in
            if let save = state.by.removeValue(forKey: id) { state.written[save] = nil }
        }
    }

    /// no queued save for `id` lands after this; `immediately` returns once the file is gone,
    /// for state that must not survive a quit
    /// the file when it couldn't be deleted, known only with `immediately`
    @discardableResult
    static func remove(_ id: UUID, immediately: Bool = false) -> URL? {
        forget(id)
        let url = file(id)
        let delete: @Sendable () -> Void = { try? FileManager.default.removeItem(at: url) }
        guard immediately else {
            queue.async(execute: delete)
            return nil
        }
        queue.sync(execute: delete)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// drops, once, the files written before `save` looked for secrets. a launch cut short looks again at the next
    static func dropOldSecrets() {
        let key = "tabStatesCheckedForSecrets"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            // one item a file, so a tab opening meanwhile waits for one at most
            for url in files {
                queue.async {
                    // whole: a card's security code may be in there too
                    guard let data = try? Data(contentsOf: url), SecretText.cleaned(data) != data else { return }
                    try? FileManager.default.removeItem(at: url)
                }
            }
            queue.async { UserDefaults.standard.set(true, forKey: key) }
        }
    }

    /// drop blobs for tabs that no longer exist; run at launch, since a crash
    /// between closing a tab and the next save leaves its file behind
    static func sweep(keeping ids: Set<UUID>) {
        guard !SessionStore.awaitsRecovery() else { return }
        for id in latest.withLock({ Array($0.by.keys) }) where !ids.contains(id) { forget(id) }
        queue.async {
            guard
                let files = try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil)
            else { return }
            for url in files where url.pathExtension == "state" {
                if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent), ids.contains(id) {
                    continue
                }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
