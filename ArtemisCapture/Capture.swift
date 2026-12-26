// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import os
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@_cdecl("artemisAddon") public func artemisAddon() -> AnyClass { Capture.self }

final class Capture: ArtemisAddon, CaptureService {
    /// set for as long as the add-on runs
    static var host: AddonHost!

    private var quit: (any NSObjectProtocol)?

    override func start(_ host: AddonHost) {
        Self.host = host
        quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { CaptureEditor.dropExports() }
        }
    }

    override func stop() {
        quit.map(NotificationCenter.default.removeObserver)
        CaptureEditor.flushAllNow()
        CaptureEditor.dropExports()
    }

    func pick(on page: WKWebView) { PageCaptureFlow.pick(on: CapturePage(webView: page)) }

    func take(_ area: CaptureArea, of page: WKWebView) async { await PageCaptureFlow.take(area, of: CapturePage(webView: page)) }

    func flushAll() { CaptureEditor.flushAllNow() }

    func show(_ file: URL, source: URL?, isScreenshot: Bool) { Task { await CaptureEditor.show(file, source: source, isScreenshot: isScreenshot) } }

    func presetRows() -> AnyView { AnyView(CapturePresetRows()) }

    func presets(in stored: Data?) -> [(id: String, name: String)] { CapturePreset.decoded(stored).map { ($0.id.uuidString, $0.name) } }
}

/// a page being captured, as the app tells of it
struct CapturePage {
    let webView: WKWebView

    var isPrivate: Bool { Capture.host.capture.isPrivate(webView) }
    var displayTitle: String { Capture.host.capture.title(of: webView) }
    var url: URL? { webView.url }

    func capture(_ area: CaptureArea) async -> CGImage? { await Capture.host.capture.image(area, of: webView) }

    func elementRect(at point: CGPoint, levels: Int) async -> CGRect? {
        await Capture.host.capture.elementRect(at: point, levels: levels, of: webView)
    }
}

/// encoding, filing and copying a capture
nonisolated enum CaptureLibrary {
    @MainActor static var folder: URL { Capture.host.capture.capturesFolder }

    private static let whereFroms = "com.apple.metadata:kMDItemWhereFroms"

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

    private static let quitWrites = DispatchQueue(label: "app.artemis.capture.quit", qos: .userInitiated)

    /// `write` for a quit, after which no task runs: one not done by `deadline` counts as failed, and goes on
    static func writeNow(_ image: CGImage, scale: CGFloat, to file: URL, source: URL?, by deadline: DispatchTime) -> (any Error)? {
        let done = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<(any Error)?>(initialState: CocoaError(.fileWriteUnknown))
        quitWrites.async {
            let result = Result {
                guard let data = encoded(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
                try writeNow(data, to: file, source: source)
            }
            failure.withLock { if case .failure(let error) = result { $0 = error } else { $0 = nil } }
            done.signal()
        }
        _ = done.wait(timeout: deadline)
        return failure.withLock { $0 }
    }

    private static func writeNow(_ data: Data, to file: URL, source: URL?) throws {
        try data.write(to: file, options: .atomic)
        if let source, let list = try? PropertyListSerialization.data(
            fromPropertyList: [source.absoluteString], format: .binary, options: 0) {
            _ = list.withUnsafeBytes { setxattr(file.path, whereFroms, $0.baseAddress, list.count, 0, 0) }
        }
    }

    /// posted with a `freshFile` URL as its object once nothing more is written under it
    static let released = Notification.Name("ArtemisCapture.released")

    /// an unused PNG path named after `title`, in the Captures folder unless `directory` is given
    @MainActor static func freshFile(named title: String, in directory: URL? = nil) -> URL {
        Capture.host.capture.freshFile(named: title, in: directory ?? folder)
    }

    nonisolated(unsafe) static var pasteboard = NSPasteboard.general

    static func copy(_ png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    static func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

extension View {
    func tooltip(_ text: String, keys: [String] = []) -> some View { Capture.host.design.tooltip(AnyView(self), text, keys: keys) }
}

struct GlassSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    var width: CGFloat? = 220

    var body: some View {
        Capture.host.design.segments(
            title, selection: Binding { options.firstIndex { $0.value == selection } ?? -1 } set: { selection = options[$0].value },
            labels: options.map(\.label), width: width)
    }
}
