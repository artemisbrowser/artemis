// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// a link from another app opens a Scout that draws no bitmap near its own size: each
    /// stays open, so one costs its UI-process memory once per link
    static func testScoutBitmaps() async {
        func bytes(_ layer: CALayer) -> Int {
            guard let contents = layer.contents else { return 0 }
            let ref = contents as CFTypeRef
            if CFGetTypeID(ref) == CGImage.typeID {
                let image = contents as! CGImage
                return image.bytesPerRow * image.height
            }
            if CFGetTypeID(ref) == IOSurfaceGetTypeID() { return IOSurfaceGetAllocSize(contents as! IOSurfaceRef) }
            return Int(layer.bounds.width * layer.bounds.height * layer.contentsScale * layer.contentsScale) * 4
        }
        // the page's own tiles are WebKit's, sized by the page
        func walk(_ layer: CALayer, _ out: inout [(Int, String)]) {
            if layer.delegate is WKWebView { return }
            let size = bytes(layer)
            if size > 0 {
                let owner = (layer.delegate as AnyObject?).map { String(describing: type(of: $0)).prefix(40) } ?? "-"
                out.append((size, "\(type(of: layer)) of \(owner)"))
            }
            for sub in layer.sublayers ?? [] { walk(sub, &out) }
        }
        let known = Set(NSApp.windows.map(ObjectIdentifier.init))
        AppDelegate.shared?.openScoutWindow(URL(string: "https://example.com/")!)
        guard let scout = await scoutArrival(after: known), let root = scout.contentView?.superview?.layer else {
            return record("scout bitmaps: a link from another app opens a Scout", false)
        }
        try? await Task.sleep(for: .seconds(2))
        var layers: [(Int, String)] = []
        walk(root, &layers)
        let window = Int(scout.frame.width * scout.frame.height * scout.backingScaleFactor * scout.backingScaleFactor) * 4
        let top = layers.sorted { $0.0 > $1.0 }.prefix(3)
        record("scout bitmaps: no layer of a Scout holds a bitmap a quarter of its window's",
            (top.first?.0 ?? 0) < window / 4,
            "window \(window / 1024) KB, all \(layers.map(\.0).reduce(0, +) / 1024) KB; "
                + top.map { "\($0.1) \($0.0 / 1024) KB" }.joined(separator: ", "))
        scout.performClose(nil)
        for _ in 0..<40 where scout.isVisible { try? await Task.sleep(for: .milliseconds(50)) }
    }

    static func scoutArrival(after known: Set<ObjectIdentifier>) async -> NSWindow? {
        for _ in 0..<100 {
            if let window = NSApp.windows.first(where: {
                $0.isVisible && !known.contains(ObjectIdentifier($0)) && BrowserWindows.shared.manager(for: $0)?.kind == .scout
            }) { return window }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}
#endif
