// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import UniformTypeIdentifiers

/// what comes in by paste or drop, and what goes out as a picture or a PDF
extension EaselCanvas {
    static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, .tiff, .string]
    static let exportBorder: CGFloat = 24

    /// picture files, else a picture, else links, else a link for an address, else text; false when `board` has none
    @discardableResult func take(_ board: NSPasteboard, at point: CGPoint) -> Bool {
        let urls = board.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        let pictures = urls.filter { $0.isFileURL && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        if !pictures.isEmpty { return addPictures(from: pictures, at: point) }
        if let data = [NSPasteboard.PasteboardType.png, .tiff].lazy.compactMap { board.data(forType: $0) }.first {
            let assets = easel.assets
            land(1, at: point) { EaselDocument.store(data, in: assets).map { [$0] } ?? [] }
            return true
        }
        let links = urls.filter { Self.address($0.absoluteString) != nil }
        if !links.isEmpty {
            let title = links.count == 1 ? board.string(forType: NSPasteboard.PasteboardType("public.url-name")) : nil
            add(links.enumerated().map { .link($1, title: title, at: CGPoint(x: point.x, y: point.y + CGFloat($0) * 84)) })
            return true
        }
        guard let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return false }
        add([Self.address(text).map { .link($0, title: nil, at: point) } ?? .text(text, at: point)])
        return true
    }

    @discardableResult func addPictures(from files: [URL], at point: CGPoint) -> Bool {
        let assets = easel.assets
        land(files.count, at: point) {
            files.compactMap { file in
                // a regular file within the cap, wherever a link to it points
                let values = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true, values?.fileSize ?? .max <= EaselDocument.maxBytes else { return nil }
                return autoreleasepool { (try? Data(contentsOf: file)).flatMap { EaselDocument.store($0, in: assets) } }
            }
        }
        return !files.isEmpty
    }

    /// `store` runs off the main thread; what it stored of the `asked` pictures lands in a column from `point` as one undo step
    private func land(_ asked: Int, at point: CGPoint, _ store: @escaping @Sendable () -> [(asset: String, size: CGSize)]) {
        Task {
            await easel.storing(store) { stored in
                // an easel with no room for them says so itself
                if stored.count < asked, easel.items.count + stored.count <= EaselDocument.maxItems, !easel.forgotten {
                    EaselDocument.sayLost(asked - stored.count, asked)
                }
                var at = point
                add(stored.map { stored in
                    let item = EaselItem.image(asset: stored.asset, size: stored.size, at: at)
                    at.y = item.frame.maxY + 24
                    return item
                })
            }
        }
    }

    /// nothing lands from an incognito window, or from this canvas itself
    func drop(_ board: NSPasteboard, at point: CGPoint, from source: Any?) -> Bool {
        guard source as AnyObject? !== self, !Easels.host.easels.isPrivate(source) else { return false }
        return take(board, at: point)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource as AnyObject? === self || Easels.host.easels.isPrivate(sender.draggingSource) ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        drop(sender.draggingPasteboard, at: toCanvas(convert(sender.draggingLocation, from: nil)), from: sender.draggingSource)
    }

    // MARK: - Export

    /// the selected items, or all of them
    var exported: [EaselItem] {
        let picked = easel.items.filter { selection.contains($0.id) }
        return picked.isEmpty ? easel.items : picked
    }

    /// nil when there is nothing finite to export
    private static func area(of items: [EaselItem]) -> CGRect? {
        guard let area = items.map(\.frame).reduce(nil, { $0?.union($1) ?? $1 })?.insetBy(dx: -exportBorder, dy: -exportBorder).integral,
            [area.minX, area.minY, area.width, area.height].allSatisfy(\.isFinite), !area.isEmpty
        else { return nil }
        return area
    }

    /// `items` on white in the light look, into a context whose origin is bottom-left
    private func paint(_ items: [EaselItem], area: CGRect, in context: CGContext) {
        exporting = true
        defer { exporting = false }
        context.translateBy(x: 0, y: area.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -area.minX, y: -area.minY)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            NSColor.white.setFill()
            area.fill()
            for item in items { draw(item, in: context) }
        }
        NSGraphicsContext.current = previous
    }

    /// one page the size of the content and its border
    func pdf() -> Data? {
        let items = exported, data = NSMutableData()
        guard let area = Self.area(of: items), let consumer = CGDataConsumer(data: data) else { return nil }
        var box = CGRect(origin: .zero, size: area.size)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        paint(items, area: area, in: context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// at 2x, less when a side would pass 8192 px
    func png() -> Data? {
        let items = exported
        guard let area = Self.area(of: items) else { return nil }
        let scale = min(2, 8192 / max(area.width, area.height))
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: max(1, Int(area.width * scale)), pixelsHigh: max(1, Int(area.height * scale)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        paint(items, area: area, in: context)
        rep.size = area.size
        return rep.representation(using: .png, properties: [:])
    }

    func copyPicture() {
        guard let png = png() else { return }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    /// writes an export; a sheet says so when it can't
    func export(_ data: Data, to url: URL) {
        do { try data.write(to: url, options: .atomic) } catch {
            let alert = NSAlert()
            alert.messageText = "The easel couldn't be exported."
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            if let window { alert.beginSheetModal(for: window) }
        }
    }

    func save(as type: UTType) {
        guard let window, let data = type == .pdf ? pdf() : png() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = easel.file.name
        panel.beginSheetModal(for: window) { [weak self] answer in
            panel.orderOut(nil)
            if answer == .OK, let url = panel.url { self?.export(data, to: url) }
        }
    }

    /// the picture as a file to share, in place of the one shared before it
    func shareFile() -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shared Easel", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let file = folder.appendingPathComponent(easel.file.name.replacingOccurrences(of: "/", with: "-") + ".png")
        guard let png = png(), (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
            (try? png.write(to: file)) != nil
        else { return nil }
        return file
    }

    func share(from anchor: NSView) {
        guard let file = shareFile() else { return }
        NSSharingServicePicker(items: [file]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    func showExportMenu(from anchor: NSView) {
        let menu = NSMenu()
        for (title, symbol, action) in [
            ("Copy as Picture", "doc.on.doc", #selector(copyPictureChosen)), ("Export as PNG…", "photo", #selector(exportPNGChosen)),
            ("Export as PDF…", "doc.richtext", #selector(exportPDFChosen)), ("Share…", "square.and.arrow.up", #selector(shareChosen)),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: anchor.bounds.minX + 12, y: anchor.bounds.maxY - 8), in: anchor)
    }

    @objc private func copyPictureChosen() { copyPicture() }
    @objc private func exportPNGChosen() { save(as: .png) }
    @objc private func exportPDFChosen() { save(as: .pdf) }
    @objc private func shareChosen() { share(from: sharer) }
}
