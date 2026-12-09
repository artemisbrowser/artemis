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
    /// each tab's newest save; a queued write that is no longer it, or whose tab was removed, skips
    private nonisolated static let latest = OSAllocatedUnfairLock(initialState: (next: UInt64(0), by: [UUID: UInt64]()))

    private nonisolated static let directory: URL = {
        let dir = AppStorageLocation.directory.appendingPathComponent("tabstate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private nonisolated static func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).state")
    }

    /// `state` is WebKit's opaque `interactionState`; anything but non-empty `Data`
    /// removes the file. `immediately` is for app termination, where a queued
    /// write dies with the process
    static func save(_ state: Any?, for id: UUID, immediately: Bool = false) {
        guard let data = state as? Data, !data.isEmpty, data.count <= maxBlobBytes else {
            return remove(id, immediately: immediately)
        }
        let generation = latest.withLock { state in
            state.next &+= 1
            state.by[id] = state.next
            return state.next
        }
        let url = file(id)
        let write: @Sendable () -> Void = {
            guard latest.withLock({ $0.by[id] == generation }) else { return }
            try? data.write(to: url, options: .atomic)
        }
        if immediately { queue.sync(execute: write) } else { queue.async(execute: write) }
    }

    static func load(_ id: UUID) -> Data? {
        let url = file(id)
        return queue.sync { try? Data(contentsOf: url) }
    }

    /// no queued save for `id` lands after this; `immediately` returns once the file is gone,
    /// for state that must not survive a quit
    static func remove(_ id: UUID, immediately: Bool = false) {
        latest.withLock { _ = $0.by.removeValue(forKey: id) }
        let url = file(id)
        let delete: @Sendable () -> Void = { try? FileManager.default.removeItem(at: url) }
        if immediately { queue.sync(execute: delete) } else { queue.async(execute: delete) }
    }

    /// drop blobs for tabs that no longer exist; run at launch, since a crash
    /// between closing a tab and the next save leaves its file behind
    static func sweep(keeping ids: Set<UUID>) {
        guard !SessionStore.awaitsRecovery() else { return }
        latest.withLock { state in state.by = state.by.filter { ids.contains($0.key) } }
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
