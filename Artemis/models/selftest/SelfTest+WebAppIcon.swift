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
    /// a site installed as an app: its launcher opens a window with no sidebar, whose off-site
    /// link lands in the browser, and removing it takes the window and the launcher
    /// an app's Dock tile wears the macOS icon shape, and a favicon with its own background isn't framed in white
    static func testWebAppIcon() {
        func alpha(_ image: NSImage) -> [UInt8] {
            let context = CGContext(
                data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
            if let cg = image.rendered(pixels: 1024) { context.draw(cg, in: CGRect(x: 0, y: 0, width: 1024, height: 1024)) }
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 1024 * 1024))
        }
        let system = alpha(NSWorkspace.shared.icon(forFile: "/System/Applications/Messages.app"))
        let plate = alpha(WebApps.plate(.black) { _ in })
        let differing = zip(system, plate).filter { abs(Int($0) - Int($1)) > 128 }.count
        record("apps: the Dock plate has the shape of a macOS app icon", differing < 1024, "\(differing) px differ")

        func favicon(_ fill: NSColor, square: Bool) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
                fill.setFill()
                if square { rect.fill() } else { NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill() }
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 11, dy: 11)).fill()
                return true
            }
        }
        let app = WebApp(name: "Probe", url: URL(string: "https://example.com")!, spaceID: UUID(), profileID: UUID())
        func rim(_ image: NSImage) -> NSColor? {
            image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
                .flatMap { $0.colorAt(x: $0.pixelsWide * 150 / 1024, y: $0.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
        }
        let squareRim = WebApps.shared.dockIcon(of: app, favicon: favicon(.systemRed, square: true)).flatMap(rim)
        let roundRim = WebApps.shared.dockIcon(of: app, favicon: favicon(.systemRed, square: false)).flatMap(rim)
        record(
            "apps: a square favicon's background runs to the plate's edge; a round logo keeps its plain plate",
            (squareRim?.redComponent ?? 0) > 0.8 && (squareRim?.greenComponent ?? 1) < 0.5
                && (roundRim?.greenComponent ?? 0) > 0.9,
            "\(String(describing: squareRim)) / \(String(describing: roundRim))")
    }
}
#endif
