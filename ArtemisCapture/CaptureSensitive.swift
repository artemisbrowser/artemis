// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

/// sensitive text, faces and codes found in a capture, all on this Mac
nonisolated enum CaptureSensitive {
    enum Kind: String, CaseIterable, Sendable {
        case email, phone, card, iban, key, address, password, name, link, file, face, code

        /// covered by Scan and warned about unasked; the rest are only listed
        var isSecret: Bool { Self.allCases.firstIndex(of: self)! <= Self.allCases.firstIndex(of: .password)! }

        /// its category's name in Scan
        var heading: String {
            switch self {
            case .email: "Email Addresses"
            case .phone: "Phone Numbers"
            case .card: "Card Numbers"
            case .iban: "IBANs"
            case .key: "Keys"
            case .address: "Addresses"
            case .password: "Passwords"
            case .name: "Names"
            case .link: "Web Addresses"
            case .file: "File Names"
            case .face: "Faces"
            case .code: "QR and Barcodes"
            }
        }

        var phrase: String {
            switch self {
            case .email: "an email address"
            case .phone: "a phone number"
            case .card: "a card number"
            case .iban: "an IBAN"
            case .key: "an API key"
            case .address: "an address"
            case .password: "a password"
            case .name: "a name"
            case .link: "a web address"
            case .file: "a file name"
            case .face: "a face"
            case .code: "a code"
            }
        }

        /// "Email", "Phone", "Card", "IBAN", "Key", "Address", "Password", …
        var title: String { self == .iban ? "IBAN" : rawValue.capitalized }
    }

    /// one recognised line
    struct Line: Sendable, Equatable {
        let text: String
        let rect: CGRect
    }

    struct Hit: Sendable, Equatable, Identifiable {
        /// stable index within one scan
        let id: Int
        let kind: Kind
        let text: String
        /// the matched characters only, padded 2 px
        let rect: CGRect
        /// a face's shape within `rect`, each point 0…1 across and down it; empty is all of `rect`
        var outline: [CGPoint] = []
    }

    /// text the patterns can't settle: long random-looking tokens, values after labels like "secret", "PIN", "code"
    struct Unsure: Sendable, Equatable {
        let text: String
        let line: String
        let rect: CGRect
    }

    struct Scan: Sendable, Equatable {
        /// reading order: top to bottom, then left to right
        let lines: [Line]
        let hits: [Hit]
        let unsure: [Unsure]
        /// QR and barcode payloads
        let codes: [String]
        /// Vision's error for a part of the image it could not read, which may then hold more than was found
        var failure: String?

        /// `hits`, and each of the first `asked` of `unsure` that `verdicts` calls a secret; verdicts of
        /// another count are ignored
        func hits(adding verdicts: [Bool]?, asked: Int) -> [Hit] {
            let judged = unsure.prefix(asked)
            guard let verdicts, verdicts.count == judged.count else { return hits }
            let first = (hits.map(\.id).max() ?? -1) + 1
            return hits + zip(judged, verdicts).filter(\.1).enumerated().map {
                Hit(id: first + $0.offset, kind: .key, text: $0.element.0.text, rect: $0.element.0.rect)
            }
        }

        /// the recognised text whose line centres fall inside `rect`, lines joined by "\n"; nil rect = everything
        func text(in rect: CGRect?) -> String {
            lines.filter { rect?.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) ?? true }.map(\.text)
                .joined(separator: "\n")
        }
    }

    /// e.g. [.email, .card] -> "an email address and a card number"; three or more use commas and a final "and"
    static func phrase(_ kinds: [Kind]) -> String {
        let phrases = Kind.allCases.filter(kinds.contains).map(\.phrase)
        guard let last = phrases.last, phrases.count > 1 else { return phrases.first ?? "" }
        return phrases.dropLast().joined(separator: ", ") + " and " + last
    }

    // MARK: scanning

    /// a band's height and its overlap with the next, in pixels; a line up to `overlap` tall is whole in the band owning its centre
    private static let band = 3000, overlap = 160
    /// barcodes are sought this far past each band edge, so one up to `2 * reach + overlap` px tall is whole in some crop
    private static let reach = 400
    /// bands read at once, over every open capture; nine concurrent text requests never return from the Neural Engine
    private static let lanes = 2
    /// a self-test's stand-in for a failing recogniser: every Vision request throws it
    nonisolated(unsafe) static var readFailure: (any Error)?
    /// Vision blocks its thread and waits on the shared pool: reads never run on that pool
    private static let vision = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = lanes
        return queue
    }()

    private struct Read: Sendable {
        let line: Line
        var hits: [Hit]
        var unsure: [Unsure]
    }

    /// all rects are in `image` pixels with a TOP-LEFT origin (Vision's are normalised bottom-left: convert)
    @concurrent static func scan(_ image: CGImage) async -> Scan {
        let tops = Array(stride(from: 0, to: max(image.height - overlap, 1), by: band - overlap))
        let bands = await withTaskGroup(of: ([Read], [String], [Hit], String?).self) { group in
            var bands: [([Read], [String], [Hit], String?)] = []
            for (index, top) in tops.enumerated() {
                if index >= lanes, let done = await group.next() { bands.append(done) }
                group.addTask {
                    let bottom = min(top + band, image.height)
                    let owned = (index == 0 ? 0 : top + overlap / 2)..<(index == tops.count - 1 ? image.height : bottom - overlap / 2)
                    return await withCheckedContinuation { done in
                        vision.addOperation { done.resume(returning: read(image, top: top, bottom: bottom, owned: owned)) }
                    }
                }
            }
            for await done in group { bands.append(done) }
            return bands
        }

        var rows: [[Read]] = []
        for read in bands.flatMap(\.0).sorted(by: { $0.line.rect.midY < $1.line.rect.midY }) {
            if let first = rows.last?.first, read.line.rect.midY - first.line.rect.midY < first.line.rect.height / 2 {
                rows[rows.count - 1].append(read)
            } else {
                rows.append([read])
            }
        }
        var reads = rows.flatMap { $0.sorted { $0.line.rect.minX < $1.line.rect.minX } }

        // a PEM body's lines carry no key shape of their own
        var inKey = false
        for index in reads.indices {
            let text = reads[index].line.text
            if text.contains("-----END") {
                inKey = false
            } else if inKey {
                let rect = reads[index].line.rect.insetBy(dx: -2, dy: -2)
                reads[index].hits = [Hit(id: 0, kind: .key, text: text, rect: rect)]
                reads[index].unsure = []
            }
            if text.contains("-----BEGIN"), text.contains("PRIVATE KEY") { inKey = true }
        }

        // neighbouring bands look at the same rows: one face or code seen twice is one
        var sights: [Hit] = []
        for sight in bands.flatMap(\.2).sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            let twin = sights.contains { other in
                let shared = other.rect.intersection(sight.rect)
                return other.kind == sight.kind && !shared.isNull
                    && shared.width * shared.height * 2 > min(other.rect.width * other.rect.height, sight.rect.width * sight.rect.height)
            }
            if !twin { sights.append(sight) }
        }
        var seen = Set<String>(), faces = 0
        let found = reads.flatMap(\.hits) + sights.map { sight in
            guard sight.kind == .face else { return sight }
            faces += 1
            return Hit(id: 0, kind: .face, text: "Face \(faces)", rect: sight.rect, outline: sight.outline)
        }
        return Scan(
            lines: reads.map(\.line),
            hits: found.enumerated().map {
                Hit(id: $0, kind: $1.kind, text: $1.text, rect: $1.kind == .face || $1.kind == .code ? $1.rect : fitted($1.rect, of: image), outline: $1.outline)
            },
            unsure: Array(reads.flatMap(\.unsure).prefix(24)),
            codes: bands.flatMap(\.1).filter { seen.insert($0).inserted },
            failure: bands.lazy.compactMap(\.3).first)
    }

    /// the lines whose centres fall in `owned` rows of the band `top..<bottom`, the barcode payloads, codes and faces around it,
    /// and Vision's error if a request failed
    private static func read(_ image: CGImage, top: Int, bottom: Int, owned: Range<Int>) -> ([Read], [String], [Hit], String?) {
        var failure: String?
        func perform(_ requests: [VNRequest], on picture: CGImage) {
            do {
                if let readFailure { throw readFailure }
                try VNImageRequestHandler(cgImage: picture).perform(requests)
            } catch {
                failure = failure ?? "\(error)"
            }
        }
        let codes = VNDetectBarcodesRequest(), faces = VNDetectFaceLandmarksRequest()
        let around = max(0, top - reach)..<min(image.height, bottom + reach)
        if let crop = image.cropping(to: CGRect(x: 0, y: around.lowerBound, width: image.width, height: around.count)) {
            perform([codes, faces], on: crop)
        }
        let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        func sight(_ kind: Kind, _ text: String, _ box: CGRect, grown: CGFloat) -> Hit {
            let rect = CGRect(
                x: box.minX * whole.width, y: CGFloat(around.lowerBound) + (1 - box.maxY) * CGFloat(around.count), width: box.width * whole.width,
                height: box.height * CGFloat(around.count))
            return Hit(id: 0, kind: kind, text: text, rect: rect.insetBy(dx: -rect.width * grown, dy: -rect.height * grown).intersection(whole))
        }
        // a face is its jaw line, closed over the top by half an ellipse a third of the face higher than the brow, along the
        // head's own tilt. Without a jaw line it is the landmarks' box with the same third above
        func face(_ seen: VNFaceObservation) -> Hit {
            let box = seen.boundingBox
            func placed(_ point: CGPoint) -> CGPoint { CGPoint(x: box.minX + point.x * box.width, y: box.minY + point.y * box.height) }
            guard let points = seen.landmarks?.allPoints?.normalizedPoints.map(placed), let low = points.map(\.y).min(), let high = points.map(\.y).max(),
                let left = points.map(\.x).min(), let right = points.map(\.x).max(), high > low, right > left
            else { return sight(.face, "", box, grown: 0.04) }
            let rise = (high - low) * 1.33
            let plain = CGRect(x: left, y: low, width: right - left, height: rise)
            guard let jaw = seen.landmarks?.faceContour?.normalizedPoints.map(placed), jaw.count > 4, let from = jaw.first, let to = jaw.last else {
                return sight(.face, "", plain, grown: 0.04)
            }
            let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), chin = jaw[jaw.count / 2]
            let across = CGPoint(x: to.x - middle.x, y: to.y - middle.y), span = max(hypot(across.x, across.y), 1e-6)
            let down = hypot(chin.x - middle.x, chin.y - middle.y)
            var up = CGPoint(x: -across.y / span, y: across.x / span)
            if up.x * (chin.x - middle.x) + up.y * (chin.y - middle.y) > 0 { up = CGPoint(x: -up.x, y: -up.y) }
            let crown = max(rise - down, down * 0.5)
            let over = (1..<24).map { step -> CGPoint in
                let turn = CGFloat(step) / 24 * .pi
                return CGPoint(x: middle.x + cos(turn) * across.x + sin(turn) * crown * up.x, y: middle.y + cos(turn) * across.y + sin(turn) * crown * up.y)
            }
            let shape = jaw + over
            let bounds = shape.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            guard bounds.width > 0, bounds.height > 0 else { return sight(.face, "", plain, grown: 0.04) }
            var hit = sight(.face, "", bounds, grown: 0.04)
            hit.outline = shape.map { CGPoint(x: ($0.x - bounds.minX) / bounds.width, y: 1 - ($0.y - bounds.minY) / bounds.height) }
            return hit
        }
        let sights = (codes.results ?? []).map { sight(.code, $0.payloadStringValue ?? "Code", $0.boundingBox, grown: 0.04) }
            + (faces.results ?? []).map(face)
        guard let band = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: bottom - top)) else { return ([], payloads, sights, failure) }
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        text.automaticallyDetectsLanguage = true
        perform([text], on: band)

        let width = CGFloat(band.width), height = CGFloat(band.height)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        func pixels(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX * width, y: CGFloat(top) + (1 - r.maxY) * height, width: r.width * width, height: r.height * height)
        }
        // Vision boxes whole words: a range inside one gets its share of the word box by estimated glyph widths
        func box(_ text: VNRecognizedText, _ range: Range<String.Index>, line: CGRect) -> CGRect {
            let s = text.string
            let start = s[..<range.lowerBound].lastIndex(where: \.isWhitespace).map(s.index(after:)) ?? s.startIndex
            let end = s[range.upperBound...].firstIndex(where: \.isWhitespace) ?? s.endIndex
            guard let word = (try? text.boundingBox(for: start..<end)).map({ pixels($0.boundingBox) }) else {
                return line.insetBy(dx: -2, dy: -2).intersection(bounds)
            }
            func advance(_ part: Substring) -> CGFloat { part.reduce(0) { $0 + glyph($1) } }
            let lead = advance(s[start..<range.lowerBound]), trail = advance(s[range.upperBound..<end])
            let unit = word.width / advance(s[start..<end]), slack = unit / 3
            let minX = word.minX + lead * unit - (lead > 0 ? slack : 0), maxX = word.maxX - trail * unit + (trail > 0 ? slack : 0)
            return CGRect(x: minX, y: word.minY, width: maxX - minX, height: word.height).insetBy(dx: -2, dy: -2).intersection(bounds)
        }

        let reads = (text.results ?? []).compactMap { observation -> Read? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let rect = pixels(observation.boundingBox), string = candidate.string
            guard owned.contains(Int(rect.midY)) else { return nil }
            let found = matches(in: string)
            return Read(
                line: Line(text: string, rect: rect),
                hits: found.map { Hit(id: 0, kind: $0.kind, text: String(string[$0.range]), rect: box(candidate, $0.range, line: rect)) },
                unsure: unsure(in: string, claimed: found.map(\.range)).map {
                    Unsure(text: String(string[$0]), line: string, rect: box(candidate, $0, line: rect))
                })
        }
        return (reads, payloads, sights, failure)
    }

    /// a hit's `rect` fitted to its ink a pixel clear, no further along its line than a quarter of its height
    private static func fitted(_ rect: CGRect, of image: CGImage) -> CGRect {
        inked(rect, of: image).intersection(rect.insetBy(dx: -rect.height / 4, dy: -rect.height)).insetBy(dx: -1, dy: -1)
    }

    /// `rect`, a Vision line box in top-left pixels, fitted to its line's ink: searched half its height beyond, cut at blank rows
    /// and columns so neighbouring lines, borders and rules stay out; where no plain ground shows, `rect` grown a fifth of its height
    static func inked(_ rect: CGRect, of image: CGImage) -> CGRect {
        let tall = rect.height, grow = max(3, (tall / 2).rounded(.up))
        let safe = rect.insetBy(dx: -(tall * 0.2).rounded(.up), dy: -(tall * 0.2).rounded(.up))
        let area = rect.insetBy(dx: -2 * grow, dy: -grow).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let w = Int(area.width), h = Int(area.height)
        let r = rect.integral.intersection(area).offsetBy(dx: -area.minX, dy: -area.minY)
        let x0 = Int(r.minX), x1 = Int(r.maxX), y0 = Int(r.minY), y1 = Int(r.maxY)
        guard x1 - x0 > 2, y1 - y0 > 2, let crop = image.cropping(to: area),
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data
        else { return safe }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        // the buffer's row 0 is the top of `area`
        let px = data.assumingMemoryBound(to: UInt8.self)
        func at(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * w + x) * 4; return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) }

        // ground: the mean of the most common colour (4 bits a channel) inside `rect`
        var bins = [Int](repeating: 0, count: 4096 * 4)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let c = at(x, y), b = ((c.0 >> 4) << 8 | (c.1 >> 4) << 4 | c.2 >> 4) * 4
                bins[b] += 1; bins[b + 1] += c.0; bins[b + 2] += c.1; bins[b + 3] += c.2
            }
        }
        let common = stride(from: 0, to: bins.count, by: 4).max { bins[$0] < bins[$1] }!, n = bins[common]
        let ground = (bins[common + 1] / n, bins[common + 2] / n, bins[common + 3] / n)
        func distance(_ x: Int, _ y: Int) -> Int { let c = at(x, y); return max(abs(c.0 - ground.0), abs(c.1 - ground.1), abs(c.2 - ground.2)) }

        // ink colour: the strongest pixel in the middle rows with ground on both sides within a stroke's width
        let stroke = max(2, Int(tall * 0.3)), middle = (y0 + (y1 - y0) / 4)..<(y1 - (y1 - y0) / 4)
        func flanked(_ x: Int, _ y: Int, _ d: Int) -> Bool {
            [-1, 1].allSatisfy { step in stride(from: x + step, through: x + step * stroke, by: step).contains { $0 >= 0 && $0 < w && distance($0, y) * 4 < d } }
        }
        var strongest = 0, axis = (0, 0, 0)
        for y in middle {
            for x in x0..<x1 {
                let d = distance(x, y)
                guard d > max(strongest, 40), flanked(x, y, d) else { continue }
                let c = at(x, y)
                (strongest, axis) = (d, (c.0 - ground.0, c.1 - ground.1, c.2 - ground.2))
            }
        }
        guard strongest > 0 else { return safe }
        // whether a pixel is at least `thirtieths` of the way from the ground to the ink colour
        let full = axis.0 * axis.0 + axis.1 * axis.1 + axis.2 * axis.2
        func past(_ x: Int, _ y: Int, _ thirtieths: Int) -> Bool {
            let c = at(x, y)
            return 30 * ((c.0 - ground.0) * axis.0 + (c.1 - ground.1) * axis.1 + (c.2 - ground.2) * axis.2) >= thirtieths * full
        }
        func isInk(_ x: Int, _ y: Int) -> Bool { past(x, y, 5) }

        var rows = [Int](repeating: 0, count: h), runs = rows
        for y in 0..<h {
            var was = false
            for x in x0..<x1 { let ink = isInk(x, y); if ink { rows[y] += 1; if !was { runs[y] += 1 } }; was = ink }
        }
        let reach = max(2, Int(tall * 0.2)), mark = Int(tall * 0.25)
        // a rule spans the line and is faint or runs on past it both ways; an underline is the ink's own colour and stops with it
        func rule(_ y: Int) -> Bool {
            rows[y] * 10 >= (x1 - x0) * 9 && (!(x0..<x1).contains { past($0, y, 16) } || isInk(max(0, x0 - reach - 1), y) && isInk(min(w - 1, x1 + reach), y))
        }
        let body = middle.max { runs[$0] < runs[$1] }!
        var top = body, bottom = body
        while top > 0, rows[top - 1] > 0 { top -= 1 }
        while bottom < h - 1, rows[bottom + 1] > 0 { bottom += 1 }
        // ink in every row, a quarter as dense as the line's: no plain ground
        if top == 0, bottom == h - 1, rows.min()! * 4 > rows[body] { return safe }
        // ink off a grown edge, or far past Vision's, is a touching neighbour: stop at its thinnest row or Vision's edge, the further out
        let over = max(2, Int(tall / 4))
        if top == 0 && area.minY > 0 || top < y0 - over { top = min(y0, body, (top...body).min { rows[$0] < rows[$1] }!) }
        if bottom == h - 1 && Int(area.maxY) < image.height || bottom > y1 - 1 + over {
            bottom = max(y1 - 1, body, (body...bottom).reversed().min { rows[$0] < rows[$1] }!)
        }
        while top < body, rule(top) { top += 1 }
        while bottom > body, rule(bottom) { bottom -= 1 }
        // detached marks (dots, accents, underscores): short runs a short gap off, not running off the window short of the
        // image's edge, nor holding a rule; below only inside `rect`
        for step in [-1, 1] {
            var edge = step < 0 ? top : bottom
            while true {
                var y = edge + step
                while y >= 0, y < h, rows[y] == 0, abs(y - edge) <= reach + 1 { y += step }
                guard y >= 0, y < h, rows[y] > 0, abs(y - edge) <= reach + 1 else { break }
                var end = y
                while end + step >= 0, end + step < h, rows[end + step] > 0 { end += step }
                let open = end + step < 0 ? area.minY == 0 : end + step >= h ? Int(area.maxY) == image.height : true
                guard open, abs(end - y) < mark, step < 0 || end <= y1, !stride(from: y, through: end, by: step).contains(where: rule) else { break }
                edge = end
            }
            if step < 0 { top = edge } else { bottom = edge }
        }

        // columns: Vision's inked ones, then any ink a short gap beyond, short of an icon or bar that runs past the line's rows
        func column(_ x: Int) -> Bool { (top...bottom).contains { isInk(x, $0) } }
        func beside(_ x: Int) -> Bool { top > 0 && isInk(x, top - 1) || bottom < h - 1 && isInk(x, bottom + 1) }
        guard var left = (x0..<x1).first(where: column), var right = (x0..<x1).last(where: column) else { return safe }
        var x = left - 1
        while x >= 0, left - x <= reach + 1, !beside(x) { if column(x) { left = x }; x -= 1 }
        x = right + 1
        while x < w, x - right <= reach + 1, !beside(x) { if column(x) { right = x }; x += 1 }
        // ink running on far past Vision's ends is the ground's
        guard x0 - left <= Int(grow), right - x1 < Int(grow) else { return safe }
        // strokes the ink colour missed (lighter and darker ink on one line)
        for y in middle {
            for x in x0..<x1 where (x < left || x > right) && distance(x, y) * 2 > strongest && flanked(x, y, strongest) { (left, right) = (min(left, x), max(right, x)) }
        }
        // soft edges: up to two rows or columns of pixels a tenth of the way to the ink
        func faint(_ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> Bool { ys.contains { y in xs.contains { past($0, y, 3) } } }
        for _ in 0..<2 {
            if top > 0, faint(left...right, top - 1...top - 1) { top -= 1 }
            if bottom < h - 1, faint(left...right, bottom + 1...bottom + 1) { bottom += 1 }
            if left > 0, faint(left - 1...left - 1, top...bottom) { left -= 1 }
            if right < w - 1, faint(right + 1...right + 1, top...bottom) { right += 1 }
        }
        return CGRect(x: area.minX + CGFloat(left), y: area.minY + CGFloat(top), width: CGFloat(right - left + 1), height: CGFloat(bottom - top + 1))
    }

    /// a character's rough advance relative to a lowercase letter
    private static func glyph(_ c: Character) -> CGFloat {
        "il1.,:;|!'`fjtrI-/ ".contains(c) ? 0.55 : "mwMW@%".contains(c) ? 1.6 : c.isUppercase ? 1.3 : c.isNumber ? 1.1 : 1
    }

    // MARK: matching

    private static func pattern(_ source: String) -> NSRegularExpression { try! NSRegularExpression(pattern: source) }

    /// the value is each pattern's last capture group, else the whole match
    private static let keys = [
        #"\bsk-[A-Za-z0-9_\-]{20,}"#,
        #"\b[spr]k_(?:live|test)_[A-Za-z0-9]{16,}"#,
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{40,}"#,
        #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#,
        #"\bxox[baprs]-[A-Za-z0-9\-]{10,}"#,
        #"\bAIza[A-Za-z0-9_\-]{35}"#,
        #"\bglpat-[A-Za-z0-9_\-]{20,}"#,
        #"\bnpm_[A-Za-z0-9]{36}"#,
        #"\bhf_[A-Za-z0-9]{30,}"#,
        #"\beyJ[A-Za-z0-9_\-]{5,}\.eyJ[A-Za-z0-9_\-]{5,}\.[A-Za-z0-9_\-]*"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"(?i:\bbearer)\s+([A-Za-z0-9._~+/\-]{16,}=*)"#,
    ].map(pattern)
    private static let labelledKey = pattern(
        #"(?i:\b(?:api|key|token|secret|auth|access)\w*)[\w ]{0,16}?[:=\s]\s*["'`]?([A-Za-z0-9+/_\-]{32,}={0,2})"#)
    private static let email = pattern(#"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b"#)
    private static let digitRun = pattern(#"(?<![\d+])\d(?:[ \-]?\d){12,}(?!\d)"#)
    private static let digitGroup = pattern(#"\d+"#)
    private static let ibanRun = pattern(#"(?<![A-Za-z0-9])[A-Z]{2}[0-9O]{2}(?: ?[A-Z0-9]){11,32}"#)
    private static let password = pattern(
        #"(?i:\b(?:password|passwd|pwd|passcode|passphrase)s?\b)(\s*[:=]\s*|\s+)(\S+)"#)
    private static let nonPhone = pattern(
        #"^(?:\d{1,4}[\-/.]\d{1,2}[\-/.]\d{1,4}|\d{1,3}(?:\.\d{1,3}){3}|(?:19|20)\d\d\s*[\-–]\s*(?:19|20)\d\d)$"#)
    private static let detector = try! NSDataDetector(
        types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue | NSTextCheckingResult.CheckingType.address.rawValue
            | NSTextCheckingResult.CheckingType.link.rawValue)
    private static let file = pattern(
        #"(?i)(?<![\w/.@])[\w\-()\[\]+~.]{1,80}\.(?:pdf|docx?|xlsx?|pptx?|pages|numbers|key|csv|txt|rtf|zip|rar|7z|tar|gz|dmg|pkg|exe|msi|iso|apk|ipa"#
            + #"|png|jpe?g|gif|heic|webp|psd|mp4|mov|mkv|avi|mp3|wav|flac|epub|torrent|sql|pem|p12)\b(?![/@])"#)
    private static let unsureLabel = pattern(
        #"(?i:\b(?:secret|pin|code|otp|ssn|cvv|cvc|security answer|recovery (?:code|key|phrase)|backup codes?)\b)(?:\s*[:=]\s*|\s+is\s+)(\S{3,})"#)
    private static let token = pattern(#"[A-Za-z0-9_+/=\-]{20,}"#)

    /// words that follow "password" in page chrome rather than a password
    private static let passwordWords: Set<String> = [
        "required", "forgot", "reset", "strength", "confirm", "show", "hide", "must", "again", "change", "changed",
        "field", "hint", "manager", "protected", "should", "cannot", "incorrect", "invalid", "length", "policy",
        "recovery", "settings", "updated", "optional", "here", "login", "will",
    ]
    private static let masks: Set<Character> = ["•", "●", "*", "·", "∙", "◦", "⦁"]
    /// highest precedence first, for overlapping matches
    private static let precedence: [Kind] = [.key, .email, .card, .iban, .password, .phone, .address, .file, .link, .name]
    /// IBAN length by country
    private static let ibanLengths: [String: Int] = Dictionary(uniqueKeysWithValues: """
        AD24 AE23 AL28 AT20 AZ28 BA20 BE16 BG22 BH22 BI27 BR29 BY28 CH21 CR22 CY28 CZ24 DE22 DJ27 DK18 DO28 EE20 EG29
        ES24 FI18 FK18 FO18 FR27 GB22 GE22 GI23 GL18 GR27 GT28 HN28 HR21 HU28 IE22 IL23 IQ23 IS26 IT27 JO30 KW30 KZ20
        LB28 LC32 LI21 LT20 LU20 LV21 LY25 MC27 MD24 ME22 MK19 MN20 MR27 MT31 MU30 NI28 NL18 NO15 OM23 PK24 PL28 PS29
        PT25 QA29 RO24 RS22 RU33 SA24 SC31 SD18 SE24 SI19 SK24 SM27 SO23 ST25 SV28 TL23 TN24 TR26 UA29 VA22 VG24 XK20 YE30
        """.split(whereSeparator: \.isWhitespace).map { (String($0.prefix(2)), Int($0.dropFirst(2))!) })

    /// the sensitive spans in one line of text, in order, none overlapping
    static func matches(in text: String) -> [(kind: Kind, range: Range<String.Index>)] {
        let ns = text as NSString
        func all(_ regex: NSRegularExpression) -> [NSTextCheckingResult] {
            regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        }
        var found: [(kind: Kind, range: NSRange)] = []
        for regex in keys { found += all(regex).map { (.key, $0.range(at: $0.numberOfRanges - 1)) } }
        for match in all(labelledKey) {
            let value = ns.substring(with: match.range(at: 1))
            if value.count >= 32 && value.allSatisfy(\.isHexDigit) || value.count >= 40 && isMixed(value) {
                found.append((.key, match.range(at: 1)))
            }
        }
        found += all(email).map { (.email, $0.range) }
        found += all(digitRun).compactMap { card(in: ns, $0.range).map { (.card, $0) } }
        found += all(ibanRun).compactMap { iban(in: ns, $0.range).map { (.iban, $0) } }
        for match in all(password) {
            let value = ns.substring(with: match.range(at: 2))
            let labelled = ns.substring(with: match.range(at: 1)).contains { $0 == ":" || $0 == "=" }
            if value.count >= 4, !value.allSatisfy(masks.contains),
                !passwordWords.contains(value.lowercased().trimmingCharacters(in: .punctuationCharacters)),
                labelled || !value.allSatisfy(\.isLetter) {
                found.append((.password, match.range(at: 2)))
            }
        }
        for match in all(detector) {
            if match.resultType == .address { found.append((.address, match.range)) }
            if match.resultType == .phoneNumber, isPhone(in: ns, match.range) { found.append((.phone, match.range)) }
            if match.resultType == .link, match.url?.scheme != "mailto" { found.append((.link, match.range)) }
        }
        found += all(file).map { (.file, $0.range) }
        // a lone capitalised word is too often not a name: two words or more.
        // a line is too short for the tagger to tell its language, and unsure it tags nothing
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if tag == .personalName, text[range].contains(" ") { found.append((.name, NSRange(range, in: text))) }
            return true
        }

        var kept: [(kind: Kind, range: NSRange)] = []
        let ranked = found.sorted {
            (precedence.firstIndex(of: $0.kind)!, -$0.range.length) < (precedence.firstIndex(of: $1.kind)!, -$1.range.length)
        }
        for match in ranked where match.range.length > 0 && !kept.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) {
            kept.append(match)
        }
        return kept.sorted { $0.range.location < $1.range.location }.compactMap { match in
            Range(match.range, in: text).map { (match.kind, $0) }
        }
    }

    private static func isMixed(_ s: String) -> Bool {
        s.contains(where: \.isUppercase) && s.contains(where: \.isLowercase) && s.contains(where: \.isNumber)
    }

    /// the longest Luhn-valid 13–19 digit span of whole digit groups in `run`, averaging 3+ digits a group
    private static func card(in ns: NSString, _ run: NSRange) -> NSRange? {
        let groups = digitGroup.matches(in: ns as String, range: run).map(\.range)
        var best: NSRange?
        for start in groups.indices {
            var digits = ""
            for end in start..<groups.count {
                digits += ns.substring(with: groups[end])
                guard digits.count <= 19 else { break }
                let span = NSUnionRange(groups[start], groups[end])
                if digits.count >= 13, (end - start + 1) * 3 <= digits.count, Set(digits).count > 1, luhn(digits),
                    span.length > best?.length ?? 0 {
                    best = span
                }
            }
        }
        return best
    }

    private static func luhn(_ digits: String) -> Bool {
        let sum = digits.reversed().enumerated().reduce(0) { sum, pair in
            let d = pair.element.wholeNumberValue! * (pair.offset.isMultiple(of: 2) ? 1 : 2)
            return sum + (d > 9 ? d - 9 : d)
        }
        return sum.isMultiple(of: 10)
    }

    /// the country's IBAN length from the start of `run`, if it passes mod-97 as read or with O taken as 0
    private static func iban(in ns: NSString, _ run: NSRange) -> NSRange? {
        let s = ns.substring(with: run)
        guard let length = ibanLengths[String(s.prefix(2))] else { return nil }
        let chars = s.enumerated().filter { $0.element != " " }
        guard chars.count >= length else { return nil }
        let read = String(chars.prefix(length).map(\.element))
        let zeroed = read.prefix(2) + read.dropFirst(2).replacingOccurrences(of: "O", with: "0")
        guard mod97(read) || mod97(String(zeroed)) else { return nil }
        return NSRange(location: run.location, length: chars[length - 1].offset + 1)
    }

    private static func mod97(_ iban: String) -> Bool {
        var remainder = 0
        for c in iban.dropFirst(4) + iban.prefix(4) {
            guard let v = Int(String(c), radix: 36) else { return false }
            remainder = (remainder * (v < 10 ? 10 : 100) + v) % 97
        }
        return remainder == 1
    }

    /// whether a detected phone number is not a date, price, version, address or bare integer
    private static func isPhone(in ns: NSString, _ range: NSRange) -> Bool {
        let s = ns.substring(with: range)
        let digits = s.filter(\.isWholeNumber)
        let before = ns.substring(to: range.location).trimmingCharacters(in: .whitespaces).last
        guard (7...15).contains(digits.count), !s.contains(where: { $0.isLetter || ",:%".contains($0) }),
            !"$€£¥#".contains(before ?? " "), nonPhone.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) == nil
        else { return false }
        let parts = s.split(whereSeparator: { !$0.isWholeNumber })
        let groups = parts.compactMap { Int($0) }
        let international = s.hasPrefix("+") || digits.hasPrefix("00")
        guard groups.count <= 6, international || digits.count <= 12,
            groups.count < 3 || zip(groups, groups.dropFirst()).contains(where: { $1 != $0 + 1 })
        else { return false }
        if s.contains(".") {
            return digits.count >= 10 && parts.allSatisfy { $0.count >= 2 }
        }
        return international || s.contains(where: { " -()".contains($0) }) || (10...11).contains(digits.count) && digits.hasPrefix("0")
    }

    /// random-looking tokens and labelled values outside `claimed`
    private static func unsure(in text: String, claimed: [Range<String.Index>]) -> [Range<String.Index>] {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        let labelled = unsureLabel.matches(in: text, range: all).map { $0.range(at: 1) }
            + ibanRun.matches(in: text, range: all).map(\.range).filter { ibanLengths[String(ns.substring(with: $0).prefix(2))] != nil }
        let random = token.matches(in: text, range: all).map(\.range).filter { range in
            let s = ns.substring(with: range)
            let classes = s.map { $0.isUppercase ? 0 : $0.isLowercase ? 1 : $0.isNumber ? 2 : 3 }
            // a capital starting a word (upper then lower) is camelCase, not noise
            return isMixed(s) && zip(classes, classes.dropFirst()).count(where: { $0 != $1 && ($0, $1) != (0, 1) }) * 4 >= s.count
        }
        return (labelled + random).compactMap { Range($0, in: text) }.reduce(into: []) { kept, range in
            if !(claimed + kept).contains(where: { $0.overlaps(range) }) { kept.append(range) }
        }
    }
}
