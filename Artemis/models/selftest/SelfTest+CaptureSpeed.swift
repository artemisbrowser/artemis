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
    /// a 4k page of text and one noisy picture, dressed and marked: what each step of an export costs
    static func testCaptureSpeed() async {
        let (w, h) = (3840, 2160)
        guard let page = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = page.data
        else { return record("capture speed: a test image", false) }
        page.setFillColor(CGColor(gray: 1, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "The quick brown fox jumps over the lazy dog, 0123456789, and keeps on running past the fold.",
            attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]))
        for row in 0..<48 {
            page.textPosition = CGPoint(x: 80, y: h - 60 - row * 44)
            CTLineDraw(line, page)
        }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 7
        for y in 400..<1600 {
            for x in 2000..<3600 {
                for c in 0..<3 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    bytes[y * page.bytesPerRow + x * 4 + c] = UInt8(seed >> 24)
                }
            }
        }
        guard let image = page.makeImage() else { return record("capture speed: a test image", false) }
        let document = CaptureDocument(base: image, scale: 2)
        document.setLook(CaptureLook(padding: 40, backdrop: .sky, corner: 10, shadow: 0.6))
        document.add(CaptureMark(kind: .arrow, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 900, y: 600), color: .red))
        document.add(CaptureMark(kind: .blur, from: CGPoint(x: 40, y: 20), to: CGPoint(x: 700, y: 60), color: .red))
        document.add(CaptureMark(kind: .text("Here"), from: CGPoint(x: 400, y: 400), to: CGPoint(x: 400, y: 400), color: .blue))
        let clock = ContinuousClock()
        func ms(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }
        var rendered: CGImage?
        let first = ms(clock.measure { rendered = document.render() })
        let again = ms(clock.measure { rendered = document.render() })
        guard let rendered else { return record("capture speed: the capture renders", false) }
        var costs = ["render \(first) then \(again) ms"]
        for format in [CaptureExport.Format.png, .jpeg, .heic, .pdf] {
            let start = clock.now
            let result = await CaptureExport(format: format, quality: 0.8).data(for: rendered, scale: 2)
            costs.append("\(format.rawValue) \(ms(clock.now - start)) ms \((result?.data.count ?? 0) / 1000) kB")
        }
        let start = clock.now
        let capped = await CaptureExport(format: .jpeg, quality: 0.8, maxBytes: 500_000).data(for: rendered, scale: 2)
        costs.append("JPEG under 500 kB \(ms(clock.now - start)) ms \((capped?.data.count ?? 0) / 1000) kB q \(capped?.quality ?? 0)")
        record("capture speed: a dressed, marked 4k capture renders in under 300 ms", max(first, again) < 300, costs.joined(separator: ", "))
    }
}
#endif
