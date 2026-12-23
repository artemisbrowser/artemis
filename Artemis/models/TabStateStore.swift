// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os

/// one file per tab holding its `WKWebView.interactionState`: scroll position,
/// form contents and the back/forward list. a missing blob only costs the tab
/// its history, so failures return nil. never write an incognito tab here
enum TabStateStore {
    /// a larger blob is dropped rather than written; the tab restores at its url
    private nonisolated static let maxBlobBytes = 512 * 1024
    private nonisolated static let maxCacheEntries = 64
    private nonisolated static let maxCacheBytes = 2 * 1024 * 1024
    private nonisolated static let maxKnownMissingEntries = 512
    /// every read, write and delete runs here in call order
    private nonisolated static let queue = DispatchQueue(label: "com.artemis.tabstate", qos: .utility)

    private nonisolated struct State: Sendable {
        var next: UInt64 = 0
        /// each tab's newest save; a queued write that is no longer it, or whose tab was removed, skips
        var by: [UUID: UInt64] = [:]
        var cache: [UUID: Data] = [:]
        var cacheOrder: [UUID] = []
        var cachedBytes = 0
        var pendingWrites: Set<UUID> = []
        var knownMissing: Set<UUID> = []

        mutating func touch(_ id: UUID) {
            guard cacheOrder.last != id, let index = cacheOrder.firstIndex(of: id) else { return }
            cacheOrder.remove(at: index)
            cacheOrder.append(id)
        }

        mutating func removeCached(_ id: UUID) {
            if let removed = cache.removeValue(forKey: id) {
                cachedBytes = max(0, cachedBytes - removed.count)
            }
            if let index = cacheOrder.firstIndex(of: id) {
                cacheOrder.remove(at: index)
            }
        }

        mutating func store(_ data: Data, for id: UUID, pendingWrite: Bool) {
            if let old = cache[id] {
                cachedBytes = max(0, cachedBytes - old.count)
            }
            cache[id] = data
            cachedBytes += data.count
            knownMissing.remove(id)
            if pendingWrite {
                pendingWrites.insert(id)
            }
            if let index = cacheOrder.firstIndex(of: id) {
                cacheOrder.remove(at: index)
            }
            cacheOrder.append(id)
            evictIfNeeded()
        }

        mutating func markMissing(_ id: UUID) {
            removeCached(id)
            pendingWrites.remove(id)
            if knownMissing.count >= TabStateStore.maxKnownMissingEntries {
                knownMissing.removeAll(keepingCapacity: true)
            }
            knownMissing.insert(id)
        }

        mutating func completeWrite(for id: UUID, generation: UInt64) {
            guard by[id] == generation else { return }
            pendingWrites.remove(id)
            evictIfNeeded()
        }

        mutating func evictIfNeeded() {
            var index = 0
            while (cache.count > TabStateStore.maxCacheEntries || cachedBytes > TabStateStore.maxCacheBytes),
                index < cacheOrder.count
            {
                let candidate = cacheOrder[index]
                if pendingWrites.contains(candidate) {
                    index += 1
                    continue
                }
                cacheOrder.remove(at: index)
                if let removed = cache.removeValue(forKey: candidate) {
                    cachedBytes = max(0, cachedBytes - removed.count)
                }
            }
        }
    }

    private nonisolated static let state = OSAllocatedUnfairLock(initialState: State())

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
        let generation = Self.state.withLock { s in
            s.next &+= 1
            s.by[id] = s.next
            s.store(data, for: id, pendingWrite: true)
            return s.next
        }
        let url = file(id)
        let write: @Sendable () -> Void = {
            guard Self.state.withLock({ $0.by[id] == generation }) else { return }
            try? data.write(to: url, options: .atomic)
            Self.state.withLock { $0.completeWrite(for: id, generation: generation) }
        }
        if immediately { queue.sync(execute: write) } else { queue.async(execute: write) }
    }

    static func load(_ id: UUID) -> Data? {
        enum Lookup { case hit(Data?), miss(UInt64?) }
        let lookup = state.withLock { s -> Lookup in
            if let data = s.cache[id] {
                s.touch(id)
                return .hit(data)
            }
            if s.knownMissing.contains(id) {
                return .hit(nil)
            }
            return .miss(s.by[id])
        }
        let expectedGeneration: UInt64?
        switch lookup {
        case .hit(let data): return data
        case .miss(let generation): expectedGeneration = generation
        }
        let url = file(id)
        let loaded = queue.sync { try? Data(contentsOf: url) }
        state.withLock { s in
            guard s.by[id] == expectedGeneration, s.cache[id] == nil, !s.knownMissing.contains(id) else { return }
            if let loaded, !loaded.isEmpty {
                s.store(loaded, for: id, pendingWrite: false)
            } else {
                s.markMissing(id)
            }
        }
        return loaded
    }

    /// no queued save for `id` lands after this; `immediately` returns once the file is gone,
    /// for state that must not survive a quit
    static func remove(_ id: UUID, immediately: Bool = false) {
        state.withLock { s in
            _ = s.by.removeValue(forKey: id)
            s.markMissing(id)
        }
        let url = file(id)
        let delete: @Sendable () -> Void = { try? FileManager.default.removeItem(at: url) }
        if immediately { queue.sync(execute: delete) } else { queue.async(execute: delete) }
    }

    /// drop blobs for tabs that no longer exist; run at launch, since a crash
    /// between closing a tab and the next save leaves its file behind
    static func sweep(keeping ids: Set<UUID>) {
        guard !SessionStore.awaitsRecovery() else { return }
        state.withLock { s in
            s.by = s.by.filter { ids.contains($0.key) }
            s.cache = s.cache.filter { ids.contains($0.key) }
            s.cacheOrder.removeAll { !ids.contains($0) }
            s.pendingWrites = s.pendingWrites.filter { ids.contains($0) }
            s.knownMissing = s.knownMissing.filter { ids.contains($0) }
            s.cachedBytes = s.cache.values.reduce(0) { $0 + $1.count }
        }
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
