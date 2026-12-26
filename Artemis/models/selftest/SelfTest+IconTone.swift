// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// the tone and accent of 50 decoded 128 px icons, each read once as a cold host's first row reads it
    static func testIconTone() async {
        // greys and colours either side of the 0.75 brightness and 0.25 saturation cuts, some half clear
        let fills: [NSColor] = (0..<50).map { i in
            let step = CGFloat(i % 10) / 9
            switch i / 10 {
            case 0: return NSColor(srgbRed: 0.7 + 0.1 * step, green: 0.7 + 0.1 * step, blue: 0.7 + 0.1 * step, alpha: 1)
            case 1: return NSColor(hue: CGFloat(i % 10) / 10, saturation: 0.2 + 0.1 * step, brightness: 0.95, alpha: 1)
            case 2: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.4 + 0.2 * step)
            case 3: return NSColor(hue: CGFloat(i % 10) / 10, saturation: 0.9, brightness: 0.3 + 0.7 * step, alpha: 1)
            default: return NSColor(srgbRed: step, green: 1 - step, blue: 0.5, alpha: 1)
            }
        }
        let icons: [NSImage] = fills.enumerated().compactMap { i, fill in
            let drawn = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
                fill.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: CGFloat(i % 4) * 8, dy: CGFloat(i % 4) * 8)).fill()
                if i % 3 == 0 {
                    NSColor.black.setFill()
                    NSBezierPath(rect: NSRect(x: 40, y: 40, width: 48, height: CGFloat(4 + i % 5 * 4))).fill()
                }
                return true
            }
            let png = drawn.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
                .representation(using: .png, properties: [:])
            return png.flatMap(NSImage.init(data:))
        }
        let start = ContinuousClock.now
        let tones = icons.map { FaviconStore.isLight($0) ? "L" : "d" }.joined()
        let each = (ContinuousClock.now - start) / .milliseconds(1) / Double(max(icons.count, 1))
        record(
            "perf: reading a favicon's tone takes under 0.5 ms",
            icons.count == 50 && each < 0.5,
            "\(String(format: "%.3f", each)) ms each over \(icons.count); tones \(tones)")

        let accentStart = ContinuousClock.now
        let accents = icons.map { FaviconStore.dominantColor(of: $0) }
        let accentEach = (ContinuousClock.now - accentStart) / .milliseconds(1) / Double(max(icons.count, 1))
        // icons 30-39: one hue at saturation 0.9 whatever black covers it, which the clamp leaves alone
        let off = zip(accents, fills).enumerated().filter { 30..<40 ~= $0.offset }.compactMap { _, pair -> CGFloat? in
            guard let got = NSColor(pair.0).usingColorSpace(.sRGB), let fill = pair.1.usingColorSpace(.sRGB) else { return nil }
            let hue = abs(got.hueComponent - fill.hueComponent)
            return max(min(hue, 1 - hue), abs(got.saturationComponent - 0.9))
        }
        record(
            "perf: reading a favicon's accent takes under 0.5 ms and keeps its hue",
            icons.count == 50 && accentEach < 0.5 && off.count == 10 && off.allSatisfy { $0 < 0.02 },
            "\(String(format: "%.3f", accentEach)) ms each; most off \(String(format: "%.4f", off.max() ?? 1))")

        // a disc of each colour over a square of a rival hue too faint to count, kept in the colour's own space
        let edge: [(name: String, fill: NSColor)] = [
            ("half clear", NSColor(srgbRed: 0.9, green: 0.4, blue: 0.2, alpha: 0.6)),
            ("P3", NSColor(displayP3Red: 0.25, green: 0.5, blue: 0.9, alpha: 1)),
            ("P3 beyond sRGB", NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 1)),
            ("P3 half clear", NSColor(displayP3Red: 0.9, green: 0.3, blue: 0.7, alpha: 0.7)),
        ]
        let strayed = edge.compactMap { name, fill -> String? in
            guard let space = fill.colorSpace.cgColorSpace,
                let context = CGContext(
                    data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return "\(name): not drawn" }
            context.setFillColor(NSColor.magenta.withAlphaComponent(0.4).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 32))
            context.setFillColor(fill.cgColor)
            context.fillEllipse(in: CGRect(x: 16, y: 36, width: 88, height: 88))
            guard let drawn = context.makeImage(), let want = fill.usingColorSpace(.sRGB),
                let got = NSColor(FaviconStore.dominantColor(of: NSImage(cgImage: drawn, size: .zero))).usingColorSpace(.sRGB)
            else { return "\(name): not read" }
            // the accent's own legibility clamp
            let target = [want.hueComponent, min(max(want.saturationComponent, 0.55), 0.9), max(want.brightnessComponent, 0.85)]
            let off = zip([got.hueComponent, got.saturationComponent, got.brightnessComponent], target).map { abs($0 - $1) }.max() ?? 1
            return off < 0.02 ? nil : "\(name): \(got) for \(want)"
        }
        record("a half-clear or wide-gamut favicon's accent is its own colour, whatever fainter colour is beside it", strayed.isEmpty, "\(strayed)")
    }
}
#endif
