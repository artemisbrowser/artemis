// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import CryptoKit
import ImageIO
import os

/// one thing on an easel; a `kind` this build doesn't know is kept and not drawn
nonisolated struct EaselItem: Codable, Identifiable, Equatable {
    nonisolated enum Kind: String {
        case text, image, link, ink, box, oval, line, arrow

        var isDrawn: Bool { ![.text, .image, .link].contains(self) }
    }

    nonisolated enum Ink: String, CaseIterable {
        case ink, red, orange, green, blue, purple

        var color: NSColor {
            switch self {
            case .ink: .labelColor
            case .red: .systemRed
            case .orange: .systemOrange
            case .green: .systemGreen
            case .blue: .systemBlue
            case .purple: .systemPurple
            }
        }
    }

    static let weights: [CGFloat] = [2, 4, 8]

    nonisolated enum TextSize: String, Codable, CaseIterable {
        case title, heading, body

        var font: NSFont {
            switch self {
            case .title: .systemFont(ofSize: 28, weight: .bold)
            case .heading: .systemFont(ofSize: 18, weight: .semibold)
            case .body: .systemFont(ofSize: 14)
            }
        }
    }

    var id = UUID()
    var kind: String
    /// in canvas points, y down
    var frame: CGRect
    var text: String?
    var size: TextSize?
    /// a file in the easel's `assets`
    var asset: String?
    var url: URL?
    var title: String?
    /// a drawn item's path, each point 0…1 across `frame`
    var points: [CGPoint]?
    var color: String?
    var weight: CGFloat?
    /// a box or oval filled with its colour at 75 %; absent is an outline
    var filled: Bool?
    /// set on an image taken from a page that refreshes
    var live: EaselLive?

    var known: Kind? { Kind(rawValue: kind) }

    /// as read from a file or another app: finite, its rects' origins within ±1,000,000 pt, its frame 1…100,000 pt a side
    /// (a live capture's rects 0…100,000) and its points within 10 frames of it
    var bounded: EaselItem {
        func bound(_ value: CGFloat, _ range: ClosedRange<CGFloat>, else fallback: CGFloat) -> CGFloat {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        func bound(_ rect: CGRect, least: CGFloat) -> CGRect {
            CGRect(
                x: bound(rect.minX, -1_000_000...1_000_000, else: 0), y: bound(rect.minY, -1_000_000...1_000_000, else: 0),
                width: bound(rect.width, least...100_000, else: least), height: bound(rect.height, least...100_000, else: least))
        }
        var item = self
        item.frame = bound(frame, least: 1)
        if let source = live?.source {
            item.live?.source.crop = bound(source.crop, least: 0)
            item.live?.source.fallback = bound(source.fallback, least: 0)
        }
        item.points = points?.map { CGPoint(x: bound($0.x, -10...10, else: 0), y: bound($0.y, -10...10, else: 0)) }
        item.weight = weight.map { bound($0, 0...100, else: EaselItem.weights[0]) }
        return item
    }

    static func text(_ text: String, size: TextSize = .body, at point: CGPoint, width: CGFloat = 260) -> EaselItem {
        var item = EaselItem(kind: Kind.text.rawValue, frame: CGRect(origin: point, size: CGSize(width: width, height: 0)), text: text, size: size)
        item.fitText()
        return item
    }

    /// scalars a link's title keeps
    static let maxTitle = 200

    static func link(_ url: URL, title: String?, at point: CGPoint) -> EaselItem {
        EaselItem(
            kind: Kind.link.rawValue, frame: CGRect(origin: point, size: CGSize(width: 280, height: 72)), url: url,
            title: title.map { plain($0, maxTitle) })
    }

    /// `text` without control characters, line breaks or bidi marks, at most `limit` scalars
    static func plain(_ text: String, _ limit: Int) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
        let marks: [ClosedRange<UInt32>] = [0x061C...0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069]
        return String(String.UnicodeScalarView(text.unicodeScalars.lazy.filter { scalar in
            !hidden.contains(scalar.properties.generalCategory) && !marks.contains { $0.contains(scalar.value) }
        }.prefix(limit)))
    }

    static func image(asset: String, size: CGSize, at point: CGPoint) -> EaselItem {
        let scale = min(1, 360 / max(size.width, size.height, 1))
        return EaselItem(
            kind: Kind.image.rawValue, frame: CGRect(origin: point, size: CGSize(width: size.width * scale, height: size.height * scale)), asset: asset)
    }

    /// a stroke or shape through `points`, in canvas points; a box or oval spans the first and last
    static func drawn(_ kind: Kind, through points: [CGPoint], color: Ink, weight: CGFloat) -> EaselItem? {
        guard let first = points.first else { return nil }
        var frame = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        frame.size = CGSize(width: max(frame.width, 1), height: max(frame.height, 1))
        return EaselItem(
            kind: kind.rawValue, frame: frame,
            points: points.map { CGPoint(x: ($0.x - frame.minX) / frame.width, y: ($0.y - frame.minY) / frame.height) }, color: color.rawValue, weight: weight)
    }

    /// a drawn item is hit within `slop` of its stroke, or anywhere inside when filled; anything else anywhere in its frame
    func contains(_ point: CGPoint, slop: CGFloat) -> Bool {
        guard let points else { return frame.contains(point) }
        // no stroke reaches past its points by more than half its weight, the slop, an arrow head and a point for curve rounding
        let unit = points.reduce(CGRect(x: 0, y: 0, width: 1, height: 1)) { $0.union(CGRect(origin: $1, size: .zero)) }
        let reach = (weight ?? 2) / 2 + slop + 1 + (known == .arrow ? (weight ?? 2) * 3 + 6 : 0)
        let near = CGRect(x: frame.minX + unit.minX * frame.width, y: frame.minY + unit.minY * frame.height, width: unit.width * frame.width, height: unit.height * frame.height)
        guard near.insetBy(dx: -reach, dy: -reach).contains(point) else { return false }
        if filled == true, path.contains(point) { return true }
        return path.cgPath.copy(strokingWithWidth: (weight ?? 2) + 2 * slop, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(point)
    }

    /// a drawn item's outline in canvas points
    var path: NSBezierPath {
        let path = NSBezierPath(), at = (points ?? []).map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
        path.lineWidth = weight ?? 2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch known {
        case .box: path.appendRoundedRect(frame, xRadius: 4, yRadius: 4)
        case .oval: path.appendOval(in: frame)
        default:
            guard let first = at.first, let last = at.last else { return path }
            path.move(to: first)
            for point in at.dropFirst() { path.line(to: point) }
            if at.count == 1 { path.line(to: first) }
            guard known == .arrow, at.count > 1 else { return path }
            let angle = atan2(last.y - at[at.count - 2].y, last.x - at[at.count - 2].x), reach = path.lineWidth * 3 + 6
            for side in [-1.0, 1.0] {
                path.move(to: last)
                path.line(to: CGPoint(x: last.x - reach * cos(angle + side * 0.5), y: last.y - reach * sin(angle + side * 0.5)))
            }
        }
        return path
    }

    var attributed: NSAttributedString {
        NSAttributedString(string: text ?? "", attributes: [.font: (size ?? .body).font, .foregroundColor: NSColor.labelColor])
    }

    /// a text item is as tall as its text at its width
    mutating func fitText() {
        guard known == .text else { return }
        let bounds = attributed.boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        frame.size.height = max(ceil(bounds.height), ceil((size ?? .body).font.boundingRectForFont.height))
    }
}

/// `easel.json`; a file whose `version` is above this build's is left alone
nonisolated struct EaselFile: Codable {
    static let version = 1

    var version = EaselFile.version
    var name: String
    var items: [EaselItem] = []
    /// the Arc easel this was imported from: its id, else its file's hash
    var arc: String?

    init(name: String) { self.name = name }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        name = try values.decode(String.self, forKey: .name)
        items = try (values.decodeIfPresent([EaselItem].self, forKey: .items) ?? []).map(\.bounded)
        arc = try values.decodeIfPresent(String.self, forKey: .arc)
    }
}

/// one open easel, shared by every canvas on it
final class EaselDocument {
    nonisolated static let maxItems = 500
    /// the longest side a stored picture keeps, in pixels
    nonisolated static let maxSide = 16_384
    /// the most pixels a stored picture keeps, whatever its shape
    nonisolated static let maxPixels = 4096 * 4096
    /// a still picture over this many bytes, and over 8 a pixel, is encoded again
    private nonisolated static let maxPlainBytes = 4 << 20
    /// the most bytes a picture brought in may have, and the most pixels it may state before it is decoded
    nonisolated static let maxBytes = 64 << 20
    private nonisolated static let maxDecodedPixels: CGFloat = 250_000_000
    private static var open: [URL: EaselDocument] = [:]

    let id: String
    private let folder: URL
    private(set) var file: EaselFile
    private var isDirty = false
    /// counts edits, so a write that lands after a newer edit leaves the easel dirty
    private var edits = 0
    private var saving: DispatchWorkItem?
    /// every write of every easel, in the order asked
    private nonisolated static let writer = DispatchQueue(label: "artemis.easels.save", qos: .utility)
    /// posted when saves start or stop failing, `userInfo["failure"]` being "disk full" or "other", and absent once all
    /// have landed; the app's `StorageNotice` reads it
    private static let saves = Notification.Name("ArtemisEasels.saves")
    /// posted with nothing in it once an easel is saved or deleted; the Library's open list reads its folder again
    static let changed = Notification.Name("ArtemisEasels.changed")
    /// pictures added while their easel's folder was missing, by the file each belongs in; its next save writes them
    private nonisolated static let unwritten = OSAllocatedUnfairLock<[URL: Data]>(initialState: [:])
    static var retryEvery: TimeInterval = 30
    private static var retry: Timer?
    /// open easels whose last save failed
    private static var failing: Set<URL> = [] {
        didSet {
            guard failing.isEmpty != oldValue.isEmpty else { return }
            retry?.invalidate()
            retry = nil
            guard !failing.isEmpty else { return NotificationCenter.default.post(name: saves, object: nil) }
            retry = .scheduledTimer(withTimeInterval: retryEvery, repeats: true) { _ in
                MainActor.assumeIsolated { for at in failing { open[at]?.saveLater() } }
            }
        }
    }
    /// deleted: nothing more is written or said about it
    private(set) var forgotten = false
    /// pictures a refresh replaced, whose files the easel on disk may still name
    private var replaced: Set<String> = []
    /// how many `storing` calls are under way
    private var storings = 0
    private var undone: [[EaselItem]] = [], redone: [[EaselItem]] = []
    /// when each step in `undone` and `redone` was made or last moved across, in system uptime
    fileprivate var undoneAt: [TimeInterval] = [], redoneAt: [TimeInterval] = []
    private(set) lazy var steps = EaselSteps(self)
    private var merging: String?
    private var refreshing: Task<Void, Never>?
    /// a full refresh waiting behind the running one; more asks join it
    private var queued: (canvas: ObjectIdentifier, task: Task<Void, Never>)?
    /// last refresh attempt per live item this session, so a failing page waits a full interval
    private var attempted: [UUID: Date] = [:]
    /// called after every change, keyed by canvas
    var watchers: [ObjectIdentifier: () -> Void] = [:] {
        didSet { if watchers.isEmpty { clearUnused() } }
    }

    init(id: String, folder: URL, file: EaselFile) {
        self.id = id
        self.folder = folder
        self.file = file
    }

    /// replaced by a self-test; shown once the click or drop that asked is over
    static var sayFull: () -> Void = {
        Task {
            let alert = NSAlert()
            alert.messageText = "This easel is full."
            alert.informativeText = "An easel holds up to \(maxItems) items, so nothing was added."
            alert.runModal()
        }
    }

    /// says that `lost` of the `asked` pictures weren't stored; replaced by a self-test, shown once the click or drop that asked is over
    static var sayLost: (_ lost: Int, _ asked: Int) -> Void = { lost, asked in
        Task {
            let alert = NSAlert()
            alert.messageText = asked == 1 ? "The picture couldn't be added." : "\(lost) of \(asked) pictures couldn't be added."
            alert.informativeText = "A picture can be damaged or too large, or your disk can be full."
            alert.runModal()
        }
    }

    var items: [EaselItem] { file.items }
    var canUndo: Bool { !undone.isEmpty }
    var canRedo: Bool { !redone.isEmpty }
    private var directory: URL { Self.directory(id, in: folder) }
    var assets: URL { directory.appendingPathComponent("assets", isDirectory: true) }

    private static func directory(_ id: String, in folder: URL) -> URL { folder.appendingPathComponent(id, isDirectory: true) }

    private static func read(_ id: String, in folder: URL) -> EaselFile? {
        guard let data = try? Data(contentsOf: directory(id, in: folder).appendingPathComponent("easel.json")),
            let file = try? JSONDecoder().decode(EaselFile.self, from: data), file.version <= EaselFile.version
        else { return nil }
        return file
    }

    private struct Head: Decodable { let version: Int, name: String }
    struct Stamp: Equatable { let edited: Date, size: off_t, number: ino_t }
    /// names as last read, by folder and id; a file whose stamp differs is read again
    private(set) static var names: [String: [String: (stamp: Stamp, name: String)]] = [:]

    /// reads only the easel's name, so one with damaged items has an info and still doesn't open
    static func info(_ id: String, in folder: URL) -> EaselInfo? {
        let at = directory(id, in: folder), json = at.appendingPathComponent("easel.json")
        var file = stat()
        let exists = stat(json.path, &file) == 0
        let time = file.st_mtimespec, edited = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
        if let live = open[at] { return EaselInfo(id: id, name: live.file.name, edited: exists ? edited : .distantPast) }
        guard exists else { return nil }
        let stamp = Stamp(edited: edited, size: file.st_size, number: file.st_ino)
        if let known = names[folder.path]?[id], known.stamp == stamp { return EaselInfo(id: id, name: known.name, edited: edited) }
        guard let data = try? Data(contentsOf: json), let head = try? JSONDecoder().decode(Head.self, from: data), head.version <= EaselFile.version
        else { return nil }
        names[folder.path, default: [:]][id] = (stamp, head.name)
        return EaselInfo(id: id, name: head.name, edited: edited)
    }

    /// drops the names of easels `folder` no longer has
    static func keepNames(of ids: Set<String>, in folder: URL) {
        names[folder.path] = names[folder.path]?.filter { ids.contains($0.key) }
    }

    static func open(_ id: String, in folder: URL) -> EaselDocument? {
        let at = directory(id, in: folder)
        if let live = open[at] { return live }
        guard let file = read(id, in: folder) else { return nil }
        let easel = EaselDocument(id: id, folder: folder, file: file)
        open[at] = easel
        return easel
    }

    /// the open copy of `id` is dropped and never saves again
    static func forget(_ id: String, in folder: URL) {
        guard let easel = open.removeValue(forKey: directory(id, in: folder)) else { return }
        easel.saving?.cancel()
        easel.forgotten = true
        failing.remove(easel.directory)
        dropUnwritten(in: easel.assets)
        writer.sync {}
    }

    /// every unsaved edit written before it returns, waited on for at most 0.5 s: a stalled volume can't hold a quit
    static func flushAll() {
        let dirty = open.values.filter(\.isDirty)
        guard !dirty.isEmpty else { return }
        for easel in dirty { easel.saving?.cancel() }
        let files = dirty.map { ($0.file, $0.directory) }, done = DispatchSemaphore(value: 0)
        let errors = OSAllocatedUnfairLock<[(any Error)?]>(initialState: files.map { _ in CocoaError(.fileWriteUnknown) })
        writer.async {
            let written = files.map { write($0, to: $1) }
            errors.withLock { $0 = written }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 0.5)
        for (easel, error) in zip(dirty, errors.withLock { $0 }) { easel.wrote(error) }
    }

    /// one undo step per call; consecutive calls with the same `key` share a step until `endStep`
    func change(merging key: String? = nil, _ edit: (inout [EaselItem]) -> Void) {
        let before = file.items
        edit(&file.items)
        if file.items.count > Self.maxItems {
            file.items = before
            Self.sayFull()
        }
        guard file.items != before else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if key == nil || key != merging {
            undone.append(before)
            undoneAt.append(now)
            if undone.count > 200 {
                undone.removeFirst()
                undoneAt.removeFirst()
            }
        } else if !undoneAt.isEmpty {
            undoneAt[undoneAt.count - 1] = now
        }
        merging = key
        redone = []
        redoneAt = []
        touch()
    }

    func endStep() { merging = nil }

    func undo() {
        guard let last = undone.popLast() else { return }
        undoneAt.removeLast()
        redone.append(file.items)
        redoneAt.append(ProcessInfo.processInfo.systemUptime)
        file.items = last
        merging = nil
        touch()
    }

    func redo() {
        guard let next = redone.popLast() else { return }
        redoneAt.removeLast()
        undone.append(file.items)
        undoneAt.append(ProcessInfo.processInfo.systemUptime)
        file.items = next
        merging = nil
        touch()
    }

    /// changes an item outside undo; the steps holding it take the same picture and refresh state
    func refreshed(_ id: UUID, _ edit: (inout EaselItem) -> Void) {
        guard let index = file.items.firstIndex(where: { $0.id == id }) else { return }
        let old = file.items[index].asset
        edit(&file.items[index])
        let item = file.items[index], aspect = item.frame.height / max(item.frame.width, 1)
        func patch(_ steps: inout [[EaselItem]]) {
            for step in steps.indices {
                for at in steps[step].indices where steps[step][at].id == id {
                    steps[step][at].asset = item.asset
                    steps[step][at].frame.size.height = steps[step][at].frame.width * aspect
                    if let live = item.live {
                        steps[step][at].live?.refreshed = live.refreshed
                        steps[step][at].live?.failure = live.failure
                    }
                }
            }
        }
        patch(&undone)
        patch(&redone)
        if let old, old != item.asset { replaced.insert(old) }
        touch()
    }

    /// runs `store` off the main thread, then `land` with what it stored; no picture is cleared until both are done
    func storing<Stored: Sendable>(_ store: @escaping @Sendable () -> Stored, land: (Stored) -> Void) async {
        storings += 1
        let stored = await Task.detached(priority: .userInitiated, operation: store).value
        land(stored)
        storings -= 1
        if forgotten { Self.dropUnwritten(in: assets) }
        clearUnused()
    }

    /// once the easel on disk is this one, removes pictures neither it nor its steps name: those a refresh replaced, and
    /// every one `store` named when no canvas is open. An item of an unknown kind keeps them all
    private func clearUnused() {
        guard !isDirty, !forgotten, storings == 0 else { return }
        let items = file.items + undone.joined() + redone.joined()
        guard items.allSatisfy({ $0.known != nil }) else { return }
        let closed = watchers.isEmpty ? (try? FileManager.default.contentsOfDirectory(atPath: assets.path)) ?? [] : []
        let stored = closed.filter { $0.wholeMatch(of: #/[0-9a-f]{64}\.(png|jpg|gif|heic|webp)/#) != nil }
        for file in replaced.union(stored).subtracting(items.compactMap(\.asset)).compactMap(pictureFile) { try? FileManager.default.removeItem(at: file) }
        replaced = []
    }

    /// takes the first `maxLive` live pictures again one at a time, or only `only`; stops when `canvas` leaves
    /// its window or the host says to wait
    func refreshLive(from canvas: EaselCanvas, staleOnly: Bool, only: UUID? = nil) async {
        if staleOnly, let refreshing { return await refreshing.value }
        if !staleOnly, only == nil, let queued, queued.canvas == ObjectIdentifier(canvas) { return await queued.task.value }
        let before = refreshing
        let run = Task {
            await before?.value
            if !staleOnly, only == nil, queued?.canvas == ObjectIdentifier(canvas) { queued = nil }
            for id in items.filter({ $0.live != nil }).prefix(Self.maxLive).map(\.id) where only == nil || only == id {
                guard canvas.window != nil, !forgotten, FileManager.default.fileExists(atPath: directory.path) else { return }
                let now = Date()
                guard let item = items.first(where: { $0.id == id }), let live = item.live, let url = item.url,
                    !staleOnly || (live.isStale(now) && (attempted[id].map { now.timeIntervalSince($0) >= live.every } ?? true))
                else { continue }
                let shot = await Easels.host.easels.snapshot(live.source, at: url, for: canvas)
                if case .waiting = shot { return }
                attempted[id] = now
                guard case .picture(let data) = shot else {
                    refreshed(id) { $0.live?.failure = shot == .signIn ? .signIn : .failed }
                    continue
                }
                let assets = assets
                await storing { EaselDocument.store(data, in: assets) } land: { stored in
                    refreshed(id) { item in
                        guard item.live != nil else { return }
                        guard let stored else {
                            item.live?.failure = .failed
                            return
                        }
                        item.asset = stored.asset
                        item.frame.size.height = item.frame.width * stored.size.height / max(stored.size.width, 1)
                        item.live?.refreshed = Date()
                        item.live?.failure = nil
                    }
                }
            }
        }
        refreshing = run
        if before != nil, !staleOnly, only == nil { queued = (ObjectIdentifier(canvas), run) }
        await run.value
        if refreshing == run { refreshing = nil }
    }

    func rename(_ name: String) {
        guard name != file.name, !name.isEmpty else { return }
        file.name = name
        touch()
        Easels.host.easels.renamed(id, to: name)
    }

    private func touch() {
        isDirty = true
        edits += 1
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveLater() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        for watcher in watchers.values { watcher() }
        NotificationCenter.default.post(name: .NSUndoManagerDidCloseUndoGroup, object: steps)
    }

    /// writes a new easel and makes its folder; `save` only fills a folder that is still there
    func create() -> Bool {
        (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil && save()
    }

    /// written before it returns, after any write already on its way
    @discardableResult func save() -> Bool {
        saving?.cancel()
        guard !forgotten else { return false }
        let file = file, directory = directory
        let error = Self.writer.sync { Self.write(file, to: directory) }
        wrote(error)
        return error == nil
    }

    /// after a write of the easel as it is now
    private func wrote(_ error: (any Error)?) {
        guard let error else {
            isDirty = false
            Self.failing.remove(directory)
            NotificationCenter.default.post(name: Self.changed, object: nil)
            return clearUnused()
        }
        // a new easel that can't be written is never opened, so nothing is left to save
        guard Self.open[directory] === self else { return }
        Self.failing.insert(directory)
        let isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
        NotificationCenter.default.post(name: Self.saves, object: nil, userInfo: ["failure": isFull ? "disk full" : "other"])
    }

    /// the main thread only copies the file; encoding and writing happen on `writer`
    private func saveLater() {
        guard !forgotten else { return }
        let file = file, directory = directory, made = edits
        Self.writer.async {
            let error = Self.write(file, to: directory)
            Task { @MainActor [weak self] in
                guard let self, edits == made else { return }
                wrote(error)
            }
        }
    }

    #if ARTEMIS_LAB
    /// every write waits until the returned closure runs, so a record can edit while a write is on its way
    static func holdWrites() -> @Sendable () -> Void {
        let gate = DispatchSemaphore(value: 0)
        writer.async { gate.wait() }
        return { gate.signal() }
    }
    #endif

    /// nil once written, with the pictures it lacked; an error when the easel's folder is missing
    private nonisolated static func write(_ file: EaselFile, to directory: URL) -> (any Error)? {
        do {
            for (picture, bytes) in unwritten.withLock({ $0 }) where picture.path.hasPrefix(directory.path + "/") {
                try write(picture: bytes, to: picture)
                unwritten.withLock { $0[picture] = nil }
            }
            try JSONEncoder().encode(file).write(to: directory.appendingPathComponent("easel.json"), options: .atomic)
            return nil
        } catch { return error }
    }

    // MARK: - Pictures

    private nonisolated static func write(picture: Data, to file: URL) throws {
        let assets = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: assets.path) {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
        }
        try picture.write(to: file, options: .atomic)
    }

    /// a picture that waits for its easel's folder to come back
    nonisolated static func unwritten(_ file: URL) -> Data? { unwritten.withLock { $0[file] } }

    private static func dropUnwritten(in assets: URL) {
        unwritten.withLock { $0 = $0.filter { $0.key.deletingLastPathComponent().path != assets.path } }
    }

    /// stores a picture upright, scaled to `maxSide` and `maxPixels`, under its hash; the asset's name and its size in points.
    /// while the easel's own folder is missing the picture is held for the next save
    nonisolated static func store(_ data: Data, in assets: URL) -> (asset: String, size: CGSize)? {
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
            width >= 1, height >= 1, width * height <= maxDecodedPixels
        else { return nil }
        let kept = ["public.png": "png", "public.jpeg": "jpg", "com.compuserve.gif": "gif", "public.heic": "heic", "org.webmproject.webp": "webp"]
        var bytes = data, size = CGSize(width: width, height: height)
        var ext = (CGImageSourceGetType(source) as String?).flatMap { kept[$0] }
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) != 1
        let padded = CGImageSourceGetCount(source) <= 1 && CGFloat(data.count) > max(CGFloat(maxPlainBytes), 8 * width * height)
        let long = min(CGFloat(maxSide), max(width, height) * min(1, (CGFloat(maxPixels) / (width * height)).squareRoot())).rounded(.down)
        if ext == nil || turned || padded || long < max(width, height) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(long),
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                let png = NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
            else { return nil }
            (bytes, ext, size) = (png, "png", CGSize(width: scaled.width, height: scaled.height))
        }
        let name = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() + "." + ext!
        let file = assets.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path) {
            if !FileManager.default.fileExists(atPath: assets.deletingLastPathComponent().path) {
                unwritten.withLock { [bytes] in $0[file] = bytes }
            } else if (try? write(picture: bytes, to: file)) == nil { return nil }
        }
        return (name, size)
    }

    /// an asset is a bare file name, never a path out of the folder
    func pictureFile(_ asset: String) -> URL? {
        asset == (asset as NSString).lastPathComponent ? assets.appendingPathComponent(asset) : nil
    }
}

/// an easel's steps as an undo stack, for the window's Undo and Redo
final class EaselSteps: UndoManager, TimedSteps {
    private unowned let easel: EaselDocument

    init(_ easel: EaselDocument) {
        self.easel = easel
        super.init()
    }

    override var canUndo: Bool { easel.canUndo }
    override var canRedo: Bool { easel.canRedo }
    override func undo() { easel.undo() }
    override func redo() { easel.redo() }
    var undoAt: TimeInterval? { easel.undoneAt.last }
    var redoAt: TimeInterval? { easel.redoneAt.last }
}
