// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit

@_cdecl("artemisAddon") public func artemisAddon() -> AnyClass { Easels.self }

final class Easels: ArtemisAddon, EaselService {
    static var host: AddonHost!

    override func start(_ host: AddonHost) { Self.host = host }

    override func stop() { flushAll() }

    func create(in folder: URL) -> EaselInfo? {
        let taken = Set(easels(in: folder).map(\.name))
        let name = taken.contains("Untitled Easel") ? (2...).lazy.map { "Untitled Easel \($0)" }.first { !taken.contains($0) }! : "Untitled Easel"
        let easel = EaselDocument(id: UUID().uuidString.lowercased(), folder: folder, file: EaselFile(name: name))
        return easel.create() ? EaselInfo(id: easel.id, name: name, edited: Date()) : nil
    }

    func easels(in folder: URL) -> [EaselInfo] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        EaselDocument.keepNames(of: Set(folders.map(\.lastPathComponent)), in: folder)
        return folders.compactMap { EaselDocument.info($0.lastPathComponent, in: folder) }.sorted { $0.edited > $1.edited }
    }

    func canvas(_ id: String, in folder: URL) -> NSView? {
        EaselDocument.open(id, in: folder).map(EaselCanvas.init)
    }

    func addLink(_ url: URL, to id: String, in folder: URL) -> Bool {
        guard let easel = EaselDocument.open(id, in: folder) else { return false }
        guard easel.items.count < EaselDocument.maxItems else {
            EaselDocument.sayFull()
            return false
        }
        let at = below(easel)
        easel.change { $0.append(EaselCanvas.fitted(.link(url, title: nil, at: at))) }
        easel.endStep()
        return true
    }

    func addCapture(_ png: Data, from url: URL, title: String, live: EaselLiveSource?, every: TimeInterval, to id: String, in folder: URL) -> Bool {
        guard let easel = EaselDocument.open(id, in: folder), easel.items.count < EaselDocument.maxItems,
            live == nil || easel.liveCount < EaselDocument.maxLive, let stored = EaselDocument.store(png, in: easel.assets)
        else { return false }
        var item = EaselItem.image(asset: stored.asset, size: stored.size, at: below(easel))
        item.url = url
        item.title = title
        item.live = live.map { EaselLive(source: $0, every: every, refreshed: Date()) }
        easel.change { $0.append(item) }
        easel.endStep()
        return true
    }

    func refresh(_ canvas: NSView) async {
        guard let canvas = canvas as? EaselCanvas else { return }
        await canvas.easel.refreshLive(from: canvas, staleOnly: false)
    }

    func steps(of canvas: NSView) -> UndoManager? { (canvas as? EaselCanvas)?.easel.steps }

    /// under what the easel holds, or where a new canvas lands its first item
    private func below(_ easel: EaselDocument) -> CGPoint {
        let content = easel.items.map(\.frame).reduce(nil) { $0?.union($1) ?? $1 } as CGRect?
        return content.map { CGPoint(x: $0.minX, y: $0.maxY + 24) } ?? CGPoint(x: 60, y: 60)
    }

    func delete(_ id: String, in folder: URL) {
        EaselDocument.forget(id, in: folder)
        try? FileManager.default.trashItem(at: folder.appendingPathComponent(id, isDirectory: true), resultingItemURL: nil)
        NotificationCenter.default.post(name: EaselDocument.changed, object: nil)
    }

    func flushAll() { EaselDocument.flushAll() }

    func importArc(_ export: URL, into folder: URL) async -> EaselImport? {
        let (found, videos) = await withCheckedContinuation { done in
            ArcImport.queue.async {
                var videos: [URL] = []
                let found = ArcImport.run(export, into: folder) { videos.append($0) }
                done.resume(returning: (found, videos))
            }
        }
        guard var found else { return nil }
        let unplayed = videos.filter { !Easels.host.easels.isVideo($0) }.count
        if unplayed > 0 { found.skipped["videos from players Artemis doesn't play, which came in as links", default: 0] += unplayed }
        return found
    }
}
