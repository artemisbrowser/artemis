// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os

/// where Artemis keeps its on-device data, and the durable write and load every
/// store goes through
nonisolated enum AppStorageLocation {
    /// whether this process runs inside an App Sandbox container
    static let isContainerised = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    /// the data folder's and Keychain services' name when the Info.plist's `ArtemisStorageName` gives one
    static let storageName = Bundle.main.object(forInfoDictionaryKey: "ArtemisStorageName") as? String

    /// outside a container every build on the Mac shares ~/Library: the original
    /// bundle keeps "Artemis", any other (a tester build, a lab) gets its bundle ID
    static let folderName: String = {
        if let storageName { return storageName }
        let id = Bundle.main.bundleIdentifier ?? "dev.findles.Artemis"
        return isContainerised || id == "dev.findles.Artemis" ? "Artemis" : id
    }()

    /// `~/Library/Application Support/<folderName>`, created on first use
    static let directory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// the extension compatibility lab (`ARTEMIS_DIAG=extlab` or `perf`) runs signed differently, so
    /// anything that could prompt on the user's screen stays fenced off
    static let isExtensionLab = ["extlab", "perf"].contains(ProcessInfo.processInfo.environment["ARTEMIS_DIAG"])
    /// a lab copy or a self-test run: nobody is there to answer a macOS prompt, so the Keychain is
    /// a dictionary and the downloads folder sits in the data folder
    static let isTestRun = isExtensionLab || ProcessInfo.processInfo.environment["ARTEMIS_SELFTEST"] != nil
    /// whether this launch reports and updates itself: never a test run, nor a perflab or extlab
    /// copy started without its script, which the bundle id both scripts write still marks
    static func reportsAndUpdates(
        testRun: Bool = AppStorageLocation.isTestRun, bundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        !testRun && bundleID?.hasPrefix("dev.findles.Artemis.") != true
    }
    /// `ARTEMIS_DIAG=ext`: the extension runtime traces its compat calls
    static let isExtensionsDiag = ProcessInfo.processInfo.environment["ARTEMIS_DIAG"] == "ext"

    static func file(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    /// `~/Library/Logs/Artemis/<stem>.<ext>`, the one folder for self-test, diag and bench output;
    /// a lab copy "Artemis <ID>" gets `<stem>-<ID>.<ext>`, so parallel runs never share a file
    static func devFile(_ stem: String, _ ext: String) -> URL {
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appending(path: "Logs/Artemis", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Artemis"
        let lab = bundleName.dropFirst("Artemis".count).trimmingCharacters(in: .whitespaces)
        return logs.appending(path: lab.isEmpty ? "\(stem).\(ext)" : "\(stem)-\(lab).\(ext)")
    }

    /// serialises every durable write in the process: overlapping rotations could
    /// copy a half-written primary over the backup
    private static let writes = DispatchQueue(label: "com.artemis.durable-write")

    /// when each file's newest written snapshot was taken; touched only on `writes`
    nonisolated(unsafe) private static var newestWritten: [URL: UInt64] = [:]

    /// a monotonic stamp for a snapshot, to pass to `writeDurable(_:to:takenAt:)`
    static func snapshotTime() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// write atomically, keeping the previous non-empty copy as `<name>.bak` for
    /// `loadDurable` to fall back to. queued, not awaited; writes land in call order,
    /// except that one stamped older than a write already made to `url` is dropped
    static func writeDurable(_ data: Data, to url: URL, takenAt: UInt64? = nil, keepsBackup: Bool = true) {
        writes.async {
            if let takenAt {
                guard takenAt >= newestWritten[url, default: 0] else { return }
                newestWritten[url] = takenAt
            }
            rotate(data, to: url, keepsBackup: keepsBackup)
        }
    }

    /// `writeDurable` of `value` as JSON, encoded on the write queue instead of the caller's thread
    static func writeDurable(encoding value: some Encodable & Sendable, to url: URL) {
        writes.async { if let data = try? JSONEncoder().encode(value) { rotate(data, to: url) } }
    }

    /// `writeDurable`, finished before it returns: for `applicationWillTerminate`
    /// and the other save-now paths, where a queued write dies with the process.
    /// a clear passes `keepsBackup: false`, so the `.bak` can't hold what it erased. false when the write failed
    @discardableResult
    static func writeDurableNow(_ data: Data, to url: URL, keepsBackup: Bool = true) -> Bool {
        let takenAt = snapshotTime()
        return writes.sync {
            newestWritten[url] = takenAt
            rotate(data, to: url, keepsBackup: keepsBackup)
            return unsaved[url] == nil
        }
    }

    /// runs `work` on the durable-write queue, after every write queued before it
    static func enqueueDurable(_ work: @escaping @Sendable () -> Void) {
        writes.async(execute: work)
    }

    /// `enqueueDurable`, finished before it returns: for the quit and background paths
    static func enqueueDurableNow(_ work: () -> Void) {
        writes.sync(execute: work)
    }

    /// one version of a file on disk: every durable write makes a new one
    private struct Version: Equatable {
        let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            (inode, size) = (info.st_ino, info.st_size)
            (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
    }

    /// each file's version as this process last loaded it whole or wrote it
    private static let ours = OSAllocatedUnfairLock(initialState: [URL: Version]())

    /// whether `url` still holds what this process last loaded whole or wrote there
    static func isOurs(_ url: URL) -> Bool { ours.withLock { $0[url] }.map { $0 == Version(url) } ?? false }

    /// told of each durable write before it is tried, on the write queue; touched only there
    nonisolated(unsafe) private static var onWrite: (@Sendable (URL, Data) -> Void)?

    static func watchWrites(_ watch: @escaping @Sendable (URL, Data) -> Void) { writes.async { onWrite = watch } }

    /// a self-test's stand-in for a failing disk: the error a write to this URL throws; touched only on `writes`
    nonisolated(unsafe) static var writeFailure: (@Sendable (URL) -> (any Error)?)?

    private static func write(_ data: Data, to url: URL) throws {
        if let error = writeFailure?(url) { throw error }
        try data.write(to: url, options: .atomic)
    }

    /// why saves are failing, for the sidebar's notice
    enum SaveFailure: Sendable { case diskFull, other }

    private struct Owed {
        var data: Data?
        var keepsBackup: Bool
        var isDiskFull: Bool
        /// when `retryOwed` last failed to write it
        var retriedAt: ContinuousClock.Instant?
        var size: Int { data?.count ?? 0 }
    }

    /// each file's newest failed write, or delete with no `data`, until one lands there; touched only on `writes`
    nonisolated(unsafe) private static var unsaved: [URL: Owed] = [:] {
        didSet {
            guard unsaved.isEmpty else { return }
            logged = []
            show(nil)
        }
    }
    /// whether a turn of `retryOwed` is queued; touched only on `writes`
    nonisolated(unsafe) private(set) static var isRetryQueued = false
    /// seconds between turns of `retryOwed`, and between its tries of a file that keeps failing. touched only on `writes`
    nonisolated(unsafe) static var retryBase = 30.0
    /// touched only on `writes`
    nonisolated(unsafe) private static var isRetrying = false
    /// the causes logged since nothing was unsaved; touched only on `writes`
    nonisolated(unsafe) private static var logged: Set<String> = []
    /// what the notice shows; touched only on `writes`
    nonisolated(unsafe) private static var shown: SaveFailure?

    /// `.other` never replaces `.diskFull`; runs on `writes` only
    private static func show(_ failure: SaveFailure?) {
        guard failure != shown, failure != .other || shown == nil else { return }
        shown = failure
        DispatchQueue.main.async { StorageNotice.shared.failure = failure }
    }

    /// writes every failed write again; runs on `writes` only, through `enqueueDurable`
    static func retryUnsaved() {
        for (url, write) in unsaved {
            if let data = write.data { rotate(data, to: url, keepsBackup: write.keepsBackup) } else { erase(url) }
        }
    }

    /// writes owed files smallest first, up to one the disk has no room for; one a retry failed on waits `retryBase`,
    /// unless a save of `landed` bytes shows it now fits. runs on `writes` only
    private static func retryOwed(landed: Int = 0) {
        isRetrying = true
        defer { isRetrying = false }
        for (url, owed) in unsaved.sorted(by: { $0.value.size < $1.value.size }) {
            let isWaiting = owed.retriedAt.map { .now - $0 < .seconds(retryBase) } == true && !(owed.isDiskFull && owed.size <= landed)
            if !isWaiting {
                if let data = owed.data { rotate(data, to: url, keepsBackup: owed.keepsBackup) } else { erase(url) }
            }
            if unsaved[url]?.isDiskFull == true { return }
        }
    }

    private static func queueRetry() {
        guard !isRetryQueued, !unsaved.isEmpty else { return }
        isRetryQueued = true
        writes.asyncAfter(deadline: .now() + retryBase) {
            isRetryQueued = false
            retryOwed()
            queueRetry()
        }
    }

    /// deletes each of `files` with every copy of it after the writes queued before, tried again until it is gone
    static func removeDurable(_ files: @escaping @Sendable () -> [URL]) {
        writes.async { files().forEach(erase) }
    }

    private static func erase(_ url: URL) {
        guard !discarded.contains(where: { url.path.hasPrefix($0) }) else { return }
        for file in [url, url.appendingPathExtension("bak")] { try? FileManager.default.removeItem(at: file) }
        discardUnreadable(of: url)
        guard isOnDisk(url) else { return unsaved[url] = nil }
        keep(nil, for: url, keepsBackup: false, after: CocoaError(.fileWriteNoPermission) as NSError)
    }

    /// the files whose cleared rows are still on disk
    static func unsavedClears() -> Set<URL> { writes.sync { Set(unsaved.filter { !$0.value.keepsBackup }.keys) } }

    /// `retryUnsaved` for a quit, waited on for at most `seconds`: a stalled volume can't hold the quit.
    /// Why something is still unsaved; nil when nothing is
    @discardableResult
    static func retryUnsavedNow(within seconds: Double = 2) -> SaveFailure? { unsavedNow(within: seconds).failure }

    /// `retryUnsavedNow`, with whether changes or clears are what is left
    static func unsavedNow(within seconds: Double = 2) -> (failure: SaveFailure?, changes: Bool, clears: Bool) {
        let done = DispatchSemaphore(value: 0)
        let left = OSAllocatedUnfairLock<(failure: SaveFailure?, changes: Bool, clears: Bool)>(initialState: (.other, true, false))
        writes.async {
            retryUnsaved()
            left.withLock { $0 = (shown, unsaved.values.contains(where: \.keepsBackup), unsaved.values.contains { !$0.keepsBackup }) }
            done.signal()
        }
        _ = done.wait(timeout: .now() + seconds)
        return left.withLock { $0 }
    }

    /// forgets the failed write to each of `urls`, for a caller removing them; runs on `writes` only
    static func forgetUnsaved(_ urls: [URL]) {
        for url in urls { unsaved[url] = nil }
    }

    /// folders whose writes are dropped, each path ending in "/"; touched only on `writes`
    nonisolated(unsafe) private static var discarded: Set<String> = []

    /// drops every failed and later write under `folder`, until `keepWrites(under:)`;
    /// writes queued before it still land
    static func discardWrites(under folder: URL) {
        let prefix = folder.path + "/"
        writes.async {
            discarded.insert(prefix)
            unsaved = unsaved.filter { !$0.key.path.hasPrefix(prefix) }
        }
    }

    static func keepWrites(under folder: URL) {
        let prefix = folder.path + "/"
        writes.async { discarded.remove(prefix) }
    }

    /// removes all of `folder` but `kept` after the writes queued before it, unless `keepWrites(under:)` followed its discard
    static func removeDiscarded(_ folder: URL, keeping kept: String? = nil) {
        let prefix = folder.path + "/"
        writes.async {
            guard discarded.contains(prefix) else { return }
            remove(folder, keeping: kept)
        }
    }

    /// removes all of `folder` but `kept` after the writes queued before it; false if more than that is still there
    static func removeNow(_ folder: URL, keeping kept: String? = nil) -> Bool {
        writes.sync {
            remove(folder, keeping: kept)
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).allSatisfy { $0 == kept }
        }
    }

    private static func remove(_ folder: URL, keeping kept: String?) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let kept, names.contains(kept) else { return _ = try? FileManager.default.removeItem(at: folder) }
        for name in names where name != kept { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    private static func rotate(_ data: Data, to url: URL, keepsBackup: Bool = true) {
        guard !discarded.contains(where: { url.path.hasPrefix($0) }) else { return }
        onWrite?(url, data)
        // a clear yet to land stays a clear: the primary still holds what it erased
        let keepsBackup = keepsBackup && unsaved[url]?.keepsBackup != false
        let backup = url.appendingPathExtension("bak")
        let marking = Result { if let files = unmarked.withLock({ $0[url] }) { try markLost(url, settingAside: files) } }
        // the backup is the replaced file's own inode, linked aside, so keeping it writes nothing
        let staged = url.appendingPathExtension("bak-next")
        unlink(staged.path)
        // unreadable to every later load too, so it never becomes the backup, nor lends the new file its permissions
        if access(url.path, F_OK) == 0, access(url.path, R_OK) != 0 { unlink(url.path) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let linked = keepsBackup && size > 0 && link(url.path, staged.path) == 0
        let previous = keepsBackup && !linked ? (try? Data(contentsOf: url)) : nil
        do {
            try marking.get()
            do { try write(data, to: url) } catch {
                let folder = url.deletingLastPathComponent()
                if !FileManager.default.fileExists(atPath: folder.path) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                } else {
                    // a failed clear frees its backup's space for one more try, only while a
                    // loadable primary remains; the primary itself is never removed
                    guard !keepsBackup, (try? Data(contentsOf: url))?.isEmpty == false,
                        (try? FileManager.default.removeItem(at: backup)) != nil
                    else { throw error }
                }
                try write(data, to: url)
            }
            // only behind a landed write: a failed one leaves both files as they were
            if linked { rename(staged.path, backup.path) }
            if let previous, !previous.isEmpty { try? write(previous, to: backup) }
            if !keepsBackup { try? FileManager.default.removeItem(at: backup) }
            ours.withLock { $0[url] = Version(url) }
            unsaved[url] = nil
            if !isRetrying, !unsaved.isEmpty { writes.async { retryOwed(landed: data.count) } }
        } catch {
            if linked { unlink(staged.path) }
            keep(data, for: url, keepsBackup: keepsBackup, after: error as NSError)
        }
    }

    /// holds what couldn't be written to `url`, or its delete with no `data`, and queues a retry
    private static func keep(_ data: Data?, for url: URL, keepsBackup: Bool, after failure: NSError) {
        let reason =
            switch (failure.domain, failure.code) {
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError): "disk full"
            case (NSCocoaErrorDomain, NSFileWriteNoPermissionError): "no permission"
            case (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError): "read-only volume"
            default: "\(failure.domain) \(failure.code)"
            }
        // one event per cause until nothing is unsaved; it names no file or volume
        if logged.insert(reason).inserted {
            Diagnostics.record(area: "storage", message: "save failed: \(reason)", level: .warning)
        }
        show(reason == "disk full" ? .diskFull : .other)
        unsaved[url] = Owed(
            data: data, keepsBackup: keepsBackup, isDiskFull: reason == "disk full",
            retriedAt: isRetrying ? .now : unsaved[url]?.retriedAt)
        queueRetry()
    }

    /// decode `url`, falling back to its `.bak` sibling when the primary is
    /// missing, empty, or unusable, which marks a loss. returns nil only when neither is usable.
    /// an unusable file is moved aside, so the next save can't rotate it over the good one
    static func loadDurable<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        let decoder = JSONDecoder()
        return loadDurable(from: url) { try decoder.decode(type, from: $0) }
    }

    /// `loadDurable` for a list: a bad record costs only itself, and marks a loss with a copy of the file kept aside,
    /// once: the good rows are then saved without it
    static func loadRows<Row: Codable>(_ type: [Row].Type, from url: URL) -> [Row]? {
        loadRows(type, from: url) { (rows: [Lossy<Row>]) in rows.compactMap(\.value) }
    }

    static func loadRows<Row: Codable>(_ type: [String: Row].Type, from url: URL) -> [String: Row]? {
        loadRows(type, from: url) { (rows: [String: Lossy<Row>]) in rows.compactMapValues(\.value) }
    }

    /// a file with no good record at all is unusable
    private static func loadRows<Rows: Codable & Collection, Raw: Decodable & Collection>(
        _ type: Rows.Type, from url: URL, keeping good: (Raw) -> Rows
    ) -> Rows? {
        let decoder = JSONDecoder()
        var dropped = 0
        let rows = loadDurable(from: url) { data in
            do { return try decoder.decode(type, from: data) } catch {
                guard let raw = try? decoder.decode(Raw.self, from: data) else { throw error }
                let rows = good(raw)
                guard !rows.isEmpty else { throw error }
                dropped = raw.count - rows.count
                return rows
            }
        }
        if dropped > 0 {
            Diagnostics.record(area: "storage", message: "\(url.lastPathComponent) dropped records it couldn't decode: \(dropped)")
            // the good rows replace the file only while the copy on disk still holds all of it
            if let copy = keepLossy(url), let data = try? JSONEncoder().encode(rows) {
                writes.async {
                    if FileManager.default.contentsEqual(atPath: lossySource(url).path, andPath: copy.path) { rotate(data, to: url) }
                }
            }
        }
        return rows
    }

    /// `loadDurable` for a file that isn't `Decodable`; `decode` throws on one it can't use
    static func loadDurable<T>(from url: URL, decode: (Data) throws -> T) -> T? {
        let backup = url.appendingPathExtension("bak"), version = Version(url)
        var unusable: [URL] = [], isLost = false, value: T?
        for candidate in [url, backup] {
            let data: Data
            do { data = try Data(contentsOf: candidate) } catch {
                // a locked device refuses to read good files, so only a Mac's are moved
                guard (error as? CocoaError)?.code != .fileReadNoSuchFile else { continue }
                unusable.append(candidate)
                Diagnostics.record(area: "storage", message: "a file can't be read: \((error as NSError).code)", level: .warning)
                continue
            }
            guard !data.isEmpty else {
                isLost = true
                continue
            }
            do {
                value = try decode(data)
                // the backup is a save behind at least
                if candidate == backup { isLost = true }
                break
            } catch {
                debugLog("store: failed to decode \(candidate.lastPathComponent), trying backup")
                unusable.append(candidate)
                // the case alone: a decoding error's text names the keys on its path,
                // and some stores are keyed by host or by what was typed
                let reason =
                    switch error as? DecodingError {
                    case .typeMismatch: "typeMismatch"
                    case .valueNotFound: "valueNotFound"
                    case .keyNotFound: "keyNotFound"
                    case .dataCorrupted: "dataCorrupted"
                    default: "\(Swift.type(of: error))"
                    }
                Diagnostics.record(
                    area: "storage", message: "\(candidate.lastPathComponent) failed to decode: \(reason)")
            }
        }
        let isWhole = value != nil && !isLost && unusable.isEmpty
        ours.withLock { $0[url] = isWhole ? version : nil }
        if isLost || !unusable.isEmpty { try? markLost(url, settingAside: unusable) }
        return value
    }

    /// losses whose marker couldn't be written, with the files still to set aside
    private static let unmarked = OSAllocatedUnfairLock(initialState: [URL: [URL]]())

    private static func marker(of url: URL) -> URL { url.appendingPathExtension("lost") }

    /// the marker lands before any file moves; without one the files stay, and `rotate` tries again before it writes
    private static func markLost(_ url: URL, settingAside unusable: [URL]) throws {
        unmarked.withLock { $0[url] = unusable }
        try write(Data(), to: marker(of: url))
        unmarked.withLock { $0[url] = nil }
        unusable.forEach(setAside)
    }

    /// for a store that decoded without some of its items: marks the loss and keeps a copy of the file it came from aside.
    /// the copy, nil when it couldn't be made
    @discardableResult
    static func keepLossy(_ url: URL) -> URL? {
        ours.withLock { $0[url] = nil }
        try? markLost(url, settingAside: [])
        let place = freeAside(of: url)
        try? FileManager.default.removeItem(at: place)
        guard (try? FileManager.default.copyItem(at: lossySource(url), to: place)) != nil else { return nil }
        keptAside(place)
        return place
    }

    /// the file a load of the store at `url` that dropped records read
    private static func lossySource(_ url: URL) -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int ?? 0
        return size > 0 ? url : url.appendingPathExtension("bak")
    }

    /// when the store at `url` last lost anything, nil if it never did or a clear settled it since.
    /// `distantFuture` while that can't be read or marked on disk
    static func lastLoss(at url: URL) -> Date? {
        guard unmarked.withLock({ $0[url] == nil }) else { return .distantFuture }
        return ([marker(of: url)] + [url, url.appendingPathExtension("bak")].flatMap(asides)).compactMap { file in
            var info = stat()
            guard lstat(file.path, &info) == 0 else { return errno == ENOENT ? nil : .distantFuture }
            return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        }.max()
    }

    /// whether the store at `url` still lacks what a loss took. a marker that can't be read counts
    static func isLost(at url: URL) -> Bool {
        unmarked.withLock { $0[url] != nil } || access(marker(of: url).path, F_OK) == 0 || errno != ENOENT
    }

    /// the store at `url` is whole again as last saved: its marker goes, unless that save has yet to land
    static func endLoss(at url: URL) {
        writes.async {
            guard unsaved[url] == nil, unmarked.withLock({ $0[url] == nil }) else { return }
            unlink(marker(of: url).path)
        }
    }

    /// where `setAside` puts `file`: the first one it moved, then the latest
    private static func asides(of file: URL) -> [URL] {
        ["unreadable", "unreadable2"].map(file.appendingPathExtension)
    }

    private static func freeAside(of file: URL) -> URL {
        let places = asides(of: file)
        return places.first { !FileManager.default.fileExists(atPath: $0.path) } ?? places[1]
    }

    /// moves `file` where no save or rotation reaches it, dated now
    private static func setAside(_ file: URL) {
        let place = freeAside(of: file)
        if rename(file.path, place.path) == 0 { keptAside(place) }
    }

    /// dates the copy at `place` now and has the sidebar mention it
    private static func keptAside(_ place: URL) {
        utimes(place.path, nil)
        DispatchQueue.main.async { DamagedFiles.shared.add(place) }
    }

    /// whether `loadDurable` ever set the file at `url` aside, and no clear has removed it since
    static func hasUnreadable(of url: URL) -> Bool {
        asides(of: url).contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// whether any copy of the store at `url` is on disk, readable or not
    static func isOnDisk(_ url: URL) -> Bool {
        let backup = url.appendingPathExtension("bak")
        return ([url, backup, marker(of: url)] + asides(of: url) + asides(of: backup)).contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// for a clear that empties the store at `url` for good: what `loadDurable` set aside goes too
    static func discardUnreadable(of url: URL) {
        unmarked.withLock { $0[url] = nil }
        let copies = [url, url.appendingPathExtension("bak")].flatMap(asides)
        for file in copies + [marker(of: url)] { try? FileManager.default.removeItem(at: file) }
        DispatchQueue.main.async { DamagedFiles.shared.forget(copies) }
    }
}

/// an element that decodes to nil instead of throwing, so one bad record costs only itself
nonisolated struct Lossy<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}
