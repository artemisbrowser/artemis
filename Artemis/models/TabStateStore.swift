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
    private nonisolated static let queue = DispatchQueue(label: "com.artemis.tabstate", qos: .utility)

    private nonisolated struct GenerationState: Sendable {
        var next: UInt64 = 0
        var latest: [UUID: UInt64] = [:]

        mutating func advance(_ id: UUID) -> UInt64 {
            next &+= 1
            latest[id] = next
            return next
        }
    }

    private nonisolated static let state = OSAllocatedUnfairLock(initialState: GenerationState())

    private nonisolated static let directory: URL = {
        let dir = AppStorageLocation.directory.appendingPathComponent("tabstate", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private nonisolated static func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).state")
    }

    /// `state` is WebKit's opaque `interactionState`; anything but non-empty `Data`
    /// removes the file. `immediately` is for app termination, where an async
    /// write dies with the process
    static func save(_ state: Any?, for id: UUID, immediately: Bool = false) {
        guard let data = state as? Data, !data.isEmpty, data.count <= maxBlobBytes else {
            return remove(id)
        }
        let generation = Self.state.withLock { $0.advance(id) }
        let url = file(id)
        let write: @Sendable () -> Void = {
            guard Self.state.withLock({ $0.latest[id] == generation }) else { return }
            try? data.write(to: url, options: .atomic)
        }
        if immediately {
            queue.sync(execute: write)
        } else {
            queue.async(execute: write)
        }
    }

    static func load(_ id: UUID) -> Data? {
        let url = file(id)
        return queue.sync { try? Data(contentsOf: url) }
    }

    static func remove(_ id: UUID) {
        state.withLock { $0.latest.removeValue(forKey: id) }
        let url = file(id)
        queue.sync { try? FileManager.default.removeItem(at: url) }
    }

    /// drop blobs for tabs that no longer exist; run at launch, since a crash
    /// between closing a tab and the next save leaves its file behind
    static func sweep(keeping ids: Set<UUID>) {
        state.withLock { s in
            for id in s.latest.keys where !ids.contains(id) { s.latest.removeValue(forKey: id) }
        }
        queue.sync {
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
