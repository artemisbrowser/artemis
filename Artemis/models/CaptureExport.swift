// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// how a capture is written out: its format, and the limits it is fitted to
nonisolated struct CaptureExport: Equatable, Codable, Sendable {
    enum Format: String, Codable, CaseIterable, Identifiable, Sendable {
        case png = "PNG", jpeg = "JPEG", heic = "HEIC", avif = "AVIF", webp = "WebP", pdf = "PDF"

        var id: Self { self }

        var type: UTType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            case .heic: .heic
            case .avif: UTType("public.avif") ?? .heic
            case .webp: .webP
            case .pdf: .pdf
            }
        }

        /// takes a quality, so a size limit is met by lowering it before the capture is shrunk
        var isLossy: Bool { self == .jpeg || self == .heic || self == .avif || self == .webp }

        /// the formats this Mac can write
        static let writable: [Format] = {
            let known = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
            return allCases.filter { $0 == .pdf || known.contains($0.type.identifier) }
        }()
    }

    struct Result: Sendable {
        let data: Data
        let width: Int
        let height: Int
        /// the quality it was written at, where the format takes one
        let quality: Double
    }

    var format = Format.png
    /// 0…1; the most a size limit may start from
    var quality = 0.85
    /// one pixel a point, not the screen's two
    var isHalved = false
    /// the longer side's most pixels; 0 for no limit
    var maxSide = 0
    /// the file's most bytes; 0 for no limit
    var maxBytes = 0

    /// the least quality a size limit settles for before it shrinks the capture instead
    static let floor = 0.35

    private static func sized(_ image: CGImage, by factor: CGFloat) -> CGImage? {
        guard factor < 0.999 else { return image }
        let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `image` as one file's bytes; `density` is its pixels a point
    private func encoded(_ image: CGImage, density: CGFloat, quality: Double) -> Data? {
        guard format == .pdf else {
            return CaptureLibrary.encoded(image, scale: density, as: format.type, quality: format.isLossy ? quality : nil)
        }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) / density, height: CGFloat(image.height) / density)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// writes `image`, taken at `scale` pixels a point, within the limits: quality gives way first, down to
    /// `floor`, then the dimensions
    @concurrent func data(for image: CGImage, scale: CGFloat) async -> Result? {
        let longest = CGFloat(max(image.width, image.height))
        var factor = min(isHalved ? 1 / scale : 1, maxSide > 0 ? CGFloat(maxSide) / longest : 1, 1)
        var quality = quality
        // ends: each pass shrinks by at least 5% until a side reaches 16
        while true {
            guard let sized = Self.sized(image, by: factor) else { return nil }
            let density = scale * CGFloat(sized.width) / CGFloat(image.width)
            guard var data = encoded(sized, density: density, quality: quality) else { return nil }
            if maxBytes > 0, data.count > maxBytes, format.isLossy, quality > Self.floor {
                // the best quality that fits, to within 1/64 of the range
                var low = Self.floor, high = quality
                guard let least = encoded(sized, density: density, quality: low) else { return nil }
                (data, quality) = (least, low)
                if least.count <= maxBytes {
                    for _ in 0..<6 {
                        let middle = (low + high) / 2
                        guard let attempt = encoded(sized, density: density, quality: middle) else { break }
                        if attempt.count <= maxBytes { (data, quality, low) = (attempt, middle, middle) } else { high = middle }
                    }
                }
            }
            if maxBytes <= 0 || data.count <= maxBytes || sized.width <= 16 || sized.height <= 16 {
                return Result(data: data, width: sized.width, height: sized.height, quality: quality)
            }
            factor *= max(0.5, (Double(maxBytes) / Double(data.count)).squareRoot() * 0.95)
        }
    }
}

/// a named recipe for a capture: how it is dressed, redacted and written
nonisolated struct CapturePreset: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name: String
    var look = CaptureLook()
    var export = CaptureExport()
    /// covers every piece of sensitive text found
    var redacts = false

    static let key = "capturePresets"
    static let standingKey = "capturePresetDefault"

    /// fixed ids, so one can be the standing preset before the list is ever saved
    private static let starters = [
        CapturePreset(
            id: UUID(uuidString: "C0A7F001-0000-4000-8000-000000000001")!, name: "Framed",
            look: CaptureLook(padding: 40, backdrop: .sky, corner: 10, shadow: 0.6)),
        CapturePreset(
            id: UUID(uuidString: "C0A7F001-0000-4000-8000-000000000002")!, name: "Small JPEG",
            export: CaptureExport(format: .jpeg, quality: 0.8, isHalved: true, maxBytes: 500_000)),
        CapturePreset(id: UUID(uuidString: "C0A7F001-0000-4000-8000-000000000003")!, name: "Redacted", redacts: true),
    ]

    /// the presets in what is saved under `key`; the starters until any is
    static func decoded(_ data: Data?) -> [CapturePreset] {
        data.flatMap { try? JSONDecoder().decode([CapturePreset].self, from: $0) } ?? starters
    }

    /// what the preset does, in a line
    var summary: String {
        let steps: [String?] = [
            look.solid != nil ? "Colour" : look.backdrop == .none ? nil : look.backdrop.rawValue,
            look.padding > 0 ? "\(Int(look.padding.rounded())) pt padding" : nil,
            look.corner > 0 ? "Rounded" : nil,
            look.shadow > 0 ? "Shadow" : nil,
            look.brightness != 0 || look.contrast != 0 ? "Adjusted" : nil,
            export.format.rawValue + (export.format.isLossy ? " \(Int((export.quality * 100).rounded()))%" : ""),
            export.isHalved ? "1×" : nil,
            export.maxSide > 0 ? "≤ \(export.maxSide) px" : nil,
            export.maxBytes > 0 ? "≤ \(export.maxBytes / 1000) KB" : nil,
            redacts ? "Covers sensitive text" : nil,
        ]
        return steps.compactMap { $0 }.joined(separator: " · ")
    }

    static var all: [CapturePreset] {
        get { decoded(UserDefaults.standard.data(forKey: key)) }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key)
            if let standing, !newValue.contains(where: { $0.id == standing.id }) { self.standing = nil }
        }
    }

    /// the one applied to every capture as it is taken
    static var standing: CapturePreset? {
        get {
            let id = UserDefaults.standard.string(forKey: standingKey)
            return all.first { $0.id.uuidString == id }
        }
        set { UserDefaults.standard.set(newValue?.id.uuidString, forKey: standingKey) }
    }
}
