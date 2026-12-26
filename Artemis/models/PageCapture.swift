// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// how the page's CSS pixels lie in its web view
struct PageGeometry {
    /// points per CSS pixel
    let scale: CGFloat
    /// the document's top-left corner in the web view's points
    let origin: CGPoint
    /// the document's size in CSS pixels
    let size: CGSize

    func viewRect(css: CGRect) -> CGRect {
        CGRect(x: css.minX * scale, y: css.minY * scale, width: css.width * scale, height: css.height * scale)
    }
}

extension BrowserTab {
    static let captureWorld = WKContentWorld.world(name: "artemis-capture")
    /// the most pixels one capture holds; a longer page is drawn at a lower scale
    static let capturePixelCap: CGFloat = 60_000_000
    /// the tallest piece of a page asked for as one PDF, in points: a PDF page ends at 14,400
    static let captureStrip: CGFloat = 14_000

    func pageGeometry() async -> PageGeometry? {
        let read = try? await webView.evaluateJavaScript(
            """
            (() => { const d = document.documentElement, b = document.body, v = visualViewport
              return [innerWidth, v.scale, scrollX + v.offsetLeft, scrollY + v.offsetTop,
                Math.max(d.scrollWidth, b ? b.scrollWidth : 0, innerWidth),
                Math.max(d.scrollHeight, b ? b.scrollHeight : 0, innerHeight)] })()
            """, in: nil, contentWorld: Self.captureWorld)
        guard let n = read as? [Double], n.count == 6, n[0] > 0 else { return nil }
        let scale = webView.bounds.width / n[0] * n[1]
        return PageGeometry(
            scale: scale, origin: CGPoint(x: -n[2] * scale, y: -n[3] * scale), size: CGSize(width: n[4], height: n[5]))
    }

    /// the element `levels` ancestors above the deepest one at `point` (web view points), as a
    /// rect in web view points; shadow roots are entered, frames are not
    func elementRect(at point: CGPoint, levels: Int) async -> CGRect? {
        guard let geometry = await pageGeometry() else { return nil }
        let read = try? await webView.callAsyncJavaScript(
            """
            let e = document.elementFromPoint(x, y)
            while (e && e.shadowRoot) { const inner = e.shadowRoot.elementFromPoint(x, y); if (!inner || inner === e) break; e = inner }
            for (let i = 0; i < up && e; i++) { const p = e.parentElement || (e.getRootNode().host ?? null); if (!p) break; e = p }
            if (!e) return null
            const r = e.getBoundingClientRect()
            return [r.left, r.top, r.width, r.height]
            """,
            arguments: ["x": point.x / geometry.scale, "y": point.y / geometry.scale, "up": levels], in: nil,
            contentWorld: Self.captureWorld)
        guard let n = read as? [Double], n.count == 4, n[2] >= 1, n[3] >= 1 else { return nil }
        return geometry.viewRect(css: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
    }

    /// `area` of the page as a bitmap, at the screen's scale unless that passes `capturePixelCap`.
    /// A snapshot holds only what WebKit has tiles for, around the viewport, so an area reaching
    /// outside the view is drawn from the page's PDF instead
    func capture(_ area: CaptureArea) async -> CGImage? {
        let bounds = webView.bounds
        guard !bounds.isEmpty else { return nil }
        let screen = webView.window?.backingScaleFactor ?? 2
        var rect = bounds
        if case .rect(let chosen) = area { rect = chosen.integral }
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        if area != .fullPage, bounds.contains(rect) {
            let configuration = WKSnapshotConfiguration()
            configuration.rect = rect
            configuration.afterScreenUpdates = true
            return try? await webView.takeSnapshot(configuration: configuration).cgImage(
                forProposedRect: nil, context: nil, hints: nil)
        }
        guard let geometry = await pageGeometry() else { return nil }
        // in the document's points
        let whole = area == .fullPage
            ? CGRect(x: 0, y: 0, width: geometry.size.width * geometry.scale, height: geometry.size.height * geometry.scale)
            : rect.offsetBy(dx: -geometry.origin.x, dy: -geometry.origin.y)
        var strips: [Data] = []
        for top in stride(from: whole.minY, to: whole.maxY, by: Self.captureStrip) {
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: whole.minX, y: top, width: whole.width, height: min(Self.captureStrip, whole.maxY - top))
            guard let data = try? await webView.pdf(configuration: configuration) else { return nil }
            strips.append(data)
        }
        return await Self.rasterised(strips, size: whole.size, screen: screen)
    }

    /// `strips`, one-page PDFs each `captureStrip` points tall but the last, stacked on white into `size`
    /// points, at `screen` pixels a point or as many as `capturePixelCap` allows
    @concurrent nonisolated static func rasterised(_ strips: [Data], size: CGSize, screen: CGFloat) async -> CGImage? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        // a strip is a whole number of pixels, so no seam is blended
        let scale = (min(screen, (capturePixelCap / (size.width * size.height)).squareRoot()) * captureStrip).rounded(.down) / captureStrip
        guard let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        for (index, strip) in strips.enumerated() {
            guard let provider = CGDataProvider(data: strip as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(context.height) - (CGFloat(index) * captureStrip + box.height) * scale)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// `image` as a PNG, scaled down to at most `side` pixels a side and `pixels` in all
    @concurrent nonisolated static func png(_ image: CGImage, side: Int, pixels: Int) async -> Data? {
        let scale = min(1, CGFloat(side) / CGFloat(max(image.width, image.height)), (CGFloat(pixels) / CGFloat(image.width * image.height)).squareRoot())
        var image = image
        if scale < 1, let context = CGContext(
            data: nil, width: max(1, Int(CGFloat(image.width) * scale)), height: max(1, Int(CGFloat(image.height) * scale)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            image = context.makeImage() ?? image
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// an image in the Library's Captures list
nonisolated struct CaptureFile: Identifiable, Equatable {
    let url: URL
    let date: Date
    /// the page it was taken from
    let source: URL?
    /// taken by macOS, not by Artemis
    let isScreenshot: Bool

    var id: URL { url }
}

/// captures on disk: Artemis's own folder, and the macOS screenshot folder read beside it
nonisolated enum CaptureLibrary {
    static let showsScreenshotsKey = CaptureKeys.showsScreenshots
    static var showsScreenshots: Bool { UserDefaults.standard.object(forKey: showsScreenshotsKey) as? Bool ?? true }

    static let folder: URL = {
        let folder = AppStorageLocation.file("Captures")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// where macOS saves screenshots; a test run has none unless it sets one, as ~/Desktop can ask on screen
    nonisolated(unsafe) static var screenshotsFolder: URL? = {
        guard !AppStorageLocation.isTestRun else { return nil }
        let set = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        return set.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }()

    /// the folders the Captures list reads
    static var watched: [URL] { [folder] + (showsScreenshots ? [screenshotsFolder].compactMap { $0 } : []) }

    private static let whereFroms = "com.apple.metadata:kMDItemWhereFroms"
    private static let screenCapture = "com.apple.metadata:kMDItemIsScreenCapture"

    /// an unused PNG path in `directory` named after `title`, and none of `taken`
    static func freshFile(named title: String, in directory: URL = folder, besides taken: Set<URL> = []) -> URL {
        var units = 0
        let name = String(
            title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". ")).prefix { units += $0.utf16.count; return units <= 120 })
        return DownloadItem.uniqueURL(for: directory.appendingPathComponent("\(name.isEmpty ? "Capture" : name).png"), besides: taken)
    }

    /// the clipboard captures are copied to; a test run swaps in its own
    nonisolated(unsafe) static var pasteboard = NSPasteboard.general

    static func copy(_ png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    private static func attribute(_ name: String, of url: URL) -> Data? {
        let length = getxattr(url.path, name, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, length, 0, 0) }
        return read == length ? data : nil
    }

    private static func source(of url: URL) -> URL? {
        guard let data = attribute(whereFroms, of: url),
            let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
        else { return nil }
        return list.first.flatMap(URL.init(string:))
    }

    /// Artemis's captures and, from the screenshot folder, only images macOS marked as screenshots; newest first
    @concurrent static func load() async -> [CaptureFile] {
        let keys: [URLResourceKey] = [.contentTypeKey, .creationDateKey, .isRegularFileKey]
        return watched.enumerated().flatMap { index, folder -> [CaptureFile] in
            let urls = try? FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            return (urls ?? []).compactMap { url in
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                    values.contentType?.conforms(to: .image) == true,
                    index == 0 || attribute(screenCapture, of: url) != nil
                else { return nil }
                return CaptureFile(
                    url: url, date: values.creationDate ?? .distantPast, source: index == 0 ? source(of: url) : nil,
                    isScreenshot: index > 0)
            }
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.url.path < $1.url.path }
    }

    /// yields whenever a file arrives in, leaves or is renamed in `folders`, until the consumer stops
    static func changes(in folders: [URL]) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let sources = folders.compactMap { folder -> DispatchSourceFileSystemObject? in
                let descriptor = open(folder.resolvingSymlinksInPath().path, O_EVTONLY)
                guard descriptor >= 0 else { return nil }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .global(qos: .utility))
                source.setEventHandler { continuation.yield() }
                source.setCancelHandler { close(descriptor) }
                source.resume()
                return source
            }
            continuation.onTermination = { _ in sources.forEach { $0.cancel() } }
        }
    }

    /// a thumbnail at most `side` pixels on its longer edge
    @concurrent static func thumbnail(of url: URL, side: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
    }
}

/// the space each capture was taken in, by file name, in a file beside the Captures folder
@MainActor enum CaptureSpaces {
    /// names whose file has gone are dropped as it is first read, before this run names a capture
    private static var spaces = (AppStorageLocation.loadRows([String: UUID].self, from: file) ?? [:]).filter {
        FileManager.default.fileExists(atPath: CaptureLibrary.folder.appendingPathComponent($0.key).path)
    }
    private static let file = AppStorageLocation.file("capture-spaces.json")

    /// nil drops what the name stood for before
    static func note(_ capture: URL, in space: UUID?) {
        guard spaces[capture.lastPathComponent] != space else { return }
        spaces[capture.lastPathComponent] = space
        AppStorageLocation.writeDurable(encoding: spaces, to: file)
    }

    /// deleting `space` takes the lock off a capture that is still on disk
    static func hides(with space: Space) -> Bool {
        space.requiresUnlock
            && spaces.contains { $0.value == space.id && FileManager.default.fileExists(atPath: CaptureLibrary.folder.appendingPathComponent($0.key).path) }
    }

    /// `captures` less those taken in a space that is locked right now
    static func unlocked(_ captures: [CaptureFile]) -> [CaptureFile] {
        let locked = SpaceLock.shared.lockedIDs
        return captures.filter { capture in
            capture.isScreenshot || spaces[capture.url.lastPathComponent].map(locked.contains) != true
        }
    }
}
