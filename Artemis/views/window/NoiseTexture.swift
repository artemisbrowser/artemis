// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// tiling film-grain: one random grey per point, drawn unsmoothed at every backing scale
struct NoiseTexture: View {
    var body: some View {
        Image(nsImage: Self.tile)
            .resizable(resizingMode: .tile)
    }

    static let tile = grain()

    static func grain() -> NSImage {
        let size = 128
        let grain = Data((0..<size * size).map { _ in UInt8.random(in: 0...255) })
        guard let provider = CGDataProvider(data: grain as CFData),
            let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
            let pixels = CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        else { return NSImage(size: NSSize(width: size, height: size)) }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .none
            context.draw(pixels, in: rect)
            return true
        }
    }
}
