// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// what a capture takes of a page
enum CaptureArea: Equatable {
    /// in the web view's points, top-left origin; may reach past the viewport
    case rect(CGRect)
    case visible
    case fullPage
}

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
    @concurrent private nonisolated static func rasterised(_ strips: [Data], size: CGSize, screen: CGFloat) async -> CGImage? {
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
    static let showsScreenshotsKey = "capturesShowScreenshots"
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

    /// `scale` pixels a point is written as the file's resolution, so it opens at its point size; `quality` is 0…1, for lossy types
    static func encoded(_ image: CGImage, scale: CGFloat, as type: UTType = .png, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// PNG-encodes `image` over `file`
    @concurrent static func write(_ image: CGImage, scale: CGFloat, to file: URL, source: URL?) async throws {
        guard let data = encoded(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try await write(data, to: file, source: source)
    }

    /// writes an encoded capture over `file`, remembering `source` as Finder's "Where from"
    @concurrent static func write(_ data: Data, to file: URL, source: URL?) async throws {
        try writeNow(data, to: file, source: source)
    }

    /// `write` on the calling thread, for a quit, after which no task runs
    static func writeNow(_ data: Data, to file: URL, source: URL?) throws {
        try data.write(to: file, options: .atomic)
        if let source, let list = try? PropertyListSerialization.data(
            fromPropertyList: [source.absoluteString], format: .binary, options: 0) {
            _ = list.withUnsafeBytes { setxattr(file.path, whereFroms, $0.baseAddress, list.count, 0, 0) }
        }
    }

    /// an unused PNG path in `directory` named after `title`
    static func freshFile(named title: String, in directory: URL = folder) -> URL {
        var units = 0
        let name = String(
            title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". ")).prefix { units += $0.utf16.count; return units <= 120 })
        return DownloadItem.uniqueURL(for: directory.appendingPathComponent("\(name.isEmpty ? "Capture" : name).png"))
    }

    /// the clipboard captures are copied to; a test run swaps in its own
    nonisolated(unsafe) static var pasteboard = NSPasteboard.general

    static func copy(_ png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    static func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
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
