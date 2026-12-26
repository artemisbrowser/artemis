// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// one auto-archived tab — a Today tab that aged out and was closed for you
nonisolated struct ArchiveEntry: Codable, Identifiable {
    var id: UUID
    var url: URL
    var title: String
    var archivedAt: Date
    /// the name of the space the tab was archived from
    var spaceName: String
    /// that space; nil when filed before spaces were recorded or on another device
    var space: UUID?
    /// the name you gave the tab, which it takes back when restored
    var name: String?
    /// true when it was closed by hand; any other aged out, or nobody kept which
    var isManual: Bool?

    init(
        id: UUID = UUID(), url: URL, title: String, archivedAt: Date = Date(), spaceName: String,
        name: String? = nil, isManual: Bool? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.archivedAt = archivedAt
        self.spaceName = spaceName
        self.name = name
        self.isManual = isManual
    }
}

/// the auto-archive: Today tabs that went stale, newest first, restorable from
/// the Library
@Observable
final class ArchiveStore {
    private(set) var entries: [ArchiveEntry] = [] {
        didSet { searchKeys = nil }
    }
    /// each entry's lowercased "title url" and the a–z and 0–9 it holds, in `entries` order; built by the first search
    @ObservationIgnored private var searchKeys: [(key: String, mask: UInt64)]?

    @ObservationIgnored let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private static let maxEntries = 5000

    /// `entries` from `read(_:)` skips the load, so a caller can decode off main
    init(fileURL: URL, entries: [ArchiveEntry]? = nil) {
        self.fileURL = fileURL
        self.entries = entries ?? Self.read(fileURL) ?? []
    }

    nonisolated static func read(_ url: URL) -> [ArchiveEntry]? {
        AppStorageLocation.loadRows([ArchiveEntry].self, from: url)
    }

    /// file a freshly-archived tab at the front, under the tab's own id: a tab is filed once
    func add(id: UUID, url: URL, title: String, spaceName: String, space: UUID? = nil, name: String?, isManual: Bool? = nil) {
        var entry = ArchiveEntry(id: id, url: url, title: title, spaceName: spaceName, name: name, isManual: isManual)
        entry.space = space
        add(entry)
    }

    private func add(_ entry: ArchiveEntry) {
        let id = entry.id
        entries.removeAll { $0.id == id }
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        scheduleSave()
    }

    /// fold in another browser's archive; a url already filed here is left alone.
    /// returns how many new entries the cap left in
    @discardableResult
    func merge(_ incoming: [ArchiveEntry]) -> Int {
        guard !incoming.isEmpty else { return 0 }
        let known = Set(entries.map(\.url))
        let fresh = incoming.filter { !known.contains($0.url) }
        entries.append(contentsOf: fresh)
        entries.sort { $0.archivedAt > $1.archivedAt }
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        scheduleSave()
        let ids = Set(fresh.map(\.id))
        return entries.count { ids.contains($0.id) }
    }

    /// give each unnamed entry the name `name` finds for its url
    func nameUnnamed(_ name: (URL) -> String?) {
        var named: [String] = []
        for i in entries.indices where entries[i].name == nil {
            entries[i].name = name(entries[i].url)
            if entries[i].name != nil { named.append(entries[i].id.uuidString) }
        }
        guard !named.isEmpty else { return }
        scheduleSave()
    }

    func remove(_ entry: ArchiveEntry) {
        entries.removeAll { $0.id == entry.id }
        scheduleSave()
    }

    /// drop the entries that match
    func forget(where shouldForget: (ArchiveEntry) -> Bool) {
        let gone = entries.filter(shouldForget).map(\.id.uuidString)
        guard !gone.isEmpty else { return }
        entries.removeAll(where: shouldForget)
        scheduleSave()
    }

    /// a history clear's share: tabs closed by hand from `date` on, but those `kept`; aged-out ones stay
    func forgetClosedByHand(since date: Date, keeping kept: (ArchiveEntry) -> Bool = { _ in false }) {
        let before = entries.count
        forget { $0.isManual == true && $0.archivedAt >= date && !kept($0) }
        if entries.count != before { saveNow(keepsBackup: false) }
    }

    /// write now: a save still waiting on its debounce dies with the process
    func saveNow(keepsBackup: Bool = true) {
        saveTask?.cancel()
        guard let data = try? JSONEncoder().encode(entries) else { return }
        AppStorageLocation.writeDurableNow(data, to: fileURL, keepsBackup: keepsBackup)
    }

    /// drop everything archived from `date` up to `end` (Clear Browsing Data's time range)
    func clear(since date: Date, until end: Date = .distantFuture) {
        // a full clear takes the copies on disk too: a backup or a lost file can hold what isn't listed
        let clearsDisk = date == .distantPast && end == .distantFuture && AppStorageLocation.isOnDisk(fileURL)
        if clearsDisk { AppStorageLocation.discardUnreadable(of: fileURL) }
        let before = entries.count
        entries.removeAll { $0.archivedAt >= date && $0.archivedAt < end }
        guard clearsDisk || entries.count != before else { return }
        saveNow(keepsBackup: false)
    }

    /// whether one of `spaces` filed an entry: by the space's id, or by its name for an entry that predates recorded spaces
    static func filed(by spaces: [Space]) -> (ArchiveEntry) -> Bool {
        let ids = Set(spaces.map(\.id)), names = Set(spaces.map(\.name))
        return { entry in entry.space.map(ids.contains) ?? names.contains(entry.spaceName) }
    }

    /// matches for a query — title or url substring, recency order — less what `locked` spaces filed
    func search(_ query: String, hiding locked: [Space] = []) -> [ArchiveEntry] {
        let hidden = Self.filed(by: locked)
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries.filter { !hidden($0) } }
        let keys = searchKeys ?? entries.map {
            let key = ($0.title + " " + $0.url.absoluteString).lowercased()
            return (key: key, mask: CommandMatcher.mask(key.utf8))
        }
        searchKeys = keys
        let mask = CommandMatcher.mask(q.utf8), needle = Array(q.utf8)
        return zip(entries, keys).compactMap { entry, key in
            (mask & ~key.mask) == 0 && CommandMatcher.contains(needle, key.key) && !hidden(entry) ? entry : nil
        }
    }

    // MARK: - Persistence

    /// willWrite and the snapshot share one step after the debounce, once callers have left the sidebar
    private func scheduleSave() {
        saveTask?.cancel()
        let url = fileURL
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let snapshot = entries
            let takenAt = AppStorageLocation.snapshotTime()
            // thousands of entries: encode off the main actor too
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) {
                    AppStorageLocation.writeDurable(data, to: url, takenAt: takenAt)
                }
            }.value
        }
    }
}
