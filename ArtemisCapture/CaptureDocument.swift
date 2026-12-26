// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit
import CoreImage
import CoreText
import Observation

/// one mark drawn over a capture; points are in the base image's pixels, top-left origin
struct CaptureMark: Equatable, Identifiable {
    enum Kind: Equatable {
        case arrow, line, box, oval, highlight, blur, pixelate, solid, erase, spotlight, counter, measure
        case pen([CGPoint])
        /// a highlighter's stroke: broad, and multiplied onto the capture as the highlight box is
        case marker([CGPoint])
        case text(String)

        /// replaces the capture's own pixels, so it is drawn under the spotlight and every ink mark
        var isPatch: Bool { self == .blur || self == .pixelate || self == .solid || self == .erase }
        /// drawn from a drag's rect, not along its line
        var isArea: Bool { isPatch || self == .box || self == .oval || self == .highlight || self == .spotlight }
    }

    var id = UUID()
    var kind: Kind
    var isHighlight: Bool {
        if case .marker = kind { return true }
        return kind == .highlight
    }
    /// a text mark's top-left corner and a counter's centre; else where the drag began
    var from: CGPoint
    var to: CGPoint
    /// an arrow's points between its ends, in order; its line curves through them
    var bends: [CGPoint] = []
    /// an area mark's shape within `rect`, each point 0…1 across and down it; empty is all of `rect`
    var outline: [CGPoint] = []
    var style: CaptureStyle
    /// the scan hit this covers
    var hit: Int?

    init(kind: Kind, from: CGPoint, to: CGPoint, color: CaptureInk = .red, weight: Double = 1, style: CaptureStyle? = nil, hit: Int? = nil) {
        (self.kind, self.from, self.to, self.hit) = (kind, from, to, hit)
        self.style = style ?? CaptureStyle(color: color, weight: weight)
    }

    var rect: CGRect { CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)) }

    /// `outline` closed within `rect`; nil when it is all of `rect`
    static func path(_ outline: [CGPoint], in rect: CGRect) -> CGPath? {
        guard outline.count > 2 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: outline.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        path.closeSubpath()
        return path
    }

    func moved(by d: CGSize) -> CaptureMark {
        var copy = self
        copy.from = CGPoint(x: from.x + d.width, y: from.y + d.height)
        copy.to = CGPoint(x: to.x + d.width, y: to.y + d.height)
        copy.bends = bends.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
        if case .pen(let points) = kind { copy.kind = .pen(points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }) }
        if case .marker(let points) = kind { copy.kind = .marker(points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }) }
        return copy
    }

    /// `from`, `bends` and `to`, in order
    var knots: [CGPoint] {
        get { [from] + bends + [to] }
        set {
            guard newValue.count >= 2 else { return }
            (from, to, bends) = (newValue[0], newValue[newValue.count - 1], Array(newValue.dropFirst().dropLast()))
        }
    }

    /// how many points of `spine` each stretch between two knots has
    static let steps = 48

    /// the line through `knots` as points, `steps` to a stretch; straight with no bends
    var spine: [CGPoint] {
        typealias Vector = SIMD2<Double>
        let knots = knots
        guard knots.count > 2 else { return knots }
        let p = knots.map { Vector(Double($0.x), Double($0.y)) }, last = p.count - 1, round = min(max(style.bend, 0), 1)
        func cross(_ a: Vector, _ b: Vector) -> Double { a.x * b.y - a.y * b.x }
        func dot(_ a: Vector, _ b: Vector) -> Double { a.x * b.x + a.y * b.y }
        /// Yuksel's hybrid curve through knot `j` and its neighbours, q + u cos φ + v sin φ: the knot at φ 0, the one before
        /// at `back` and the one after at `on`. Their circle, or an ellipse when an arc of it would pass a quarter turn
        func curve(through j: Int) -> (q: Vector, u: Vector, v: Vector, back: Double, on: Double)? {
            let w1 = p[j - 1] - p[j], w2 = p[j + 1] - p[j], l1 = dot(w1, w1).squareRoot(), l2 = dot(w2, w2).squareRoot(), turn = cross(w1, w2)
            guard abs(turn) > 1e-9 * l1 * l2 else { return nil }
            let centre = Vector(w2.y * l1 * l1 - w1.y * l2 * l2, w1.x * l2 * l2 - w2.x * l1 * l1) / (2 * turn)
            let q = p[j] + centre, u = -centre
            var v = Vector(-u.y, u.x)
            func angle(_ point: Vector) -> Double { atan2(dot(v, point - q), dot(u, point - q)) }
            var back = angle(p[j - 1]), on = angle(p[j + 1])
            if back * on > 0 {
                if abs(back) < abs(on) { on += on > 0 ? -2 * .pi : 2 * .pi } else { back += back > 0 ? -2 * .pi : 2 * .pi }
            }
            if on < 0 { (v, back, on) = (-v, -back, -on) }
            if max(abs(back), abs(on)) <= .pi / 2 + 1e-12 { return (q, u, v, back, on) }
            let whole = acos(max(-1, min(1, dot(w1, w2) / (l1 * l2)))), long = max(l1, l2), short = min(l1, l2)
            var split = whole / 2, step = whole / 4, a = 0.0, b = 0.0, c = 0.0
            for _ in 0..<32 {
                (a, b, c) = (long * sin(split / 2), long * cos(split / 2), short * sin(whole - split / 2))
                let d = short * cos(whole - split / 2)
                split += a <= 0 || (1 - d / b) * (1 - d / b) + c * c / (a * a) > 1 ? step : -step
                step /= 2
            }
            let nextIsFar = l1 < l2, along = (nextIsFar ? w2 : w1) / long
            var across = Vector(-along.y, along.x)
            if nextIsFar == (turn > 0) { across = -across }
            let axis = -(b * b / long) * along - (a * b / long) * across, middle = p[j] - axis
            let other = p[nextIsFar ? j + 1 : j - 1] - middle, reach = asin(min(c / a, 1))
            return nextIsFar ? (middle, axis, other, -reach, .pi / 2) : (middle, axis, -other, -.pi / 2, reach)
        }
        let curves = p.indices.map { $0 > 0 && $0 < last ? curve(through: $0) : nil }
        /// `t` of the way from knot `j` to the next one, or the one before, along the curve through `j`
        func leave(_ j: Int, forward: Bool, _ t: Double) -> Vector {
            guard let curve = curves[j] else { return p[j] + t * (p[forward ? j + 1 : j - 1] - p[j]) }
            let angle = t * (forward ? curve.on : curve.back)
            return curve.q + cos(angle) * curve.u + sin(angle) * curve.v
        }
        var points = [knots[0]]
        // each stretch blends the curves through its two knots, and `bend` blends that with the chord run at no speed
        // through a bend, so the line leaves every bend along the curve's tangent however little of the curve there is
        for index in 0..<last {
            for step in 1...Self.steps {
                let t = Double(step) / Double(Self.steps)
                let from = index > 0 ? leave(index, forward: true, t) : leave(1, forward: false, 1 - t)
                let to = index + 1 < last ? leave(index + 1, forward: false, 1 - t) : from
                let weight = sin(t * .pi / 2) * sin(t * .pi / 2)
                let eased = index == 0 ? 1 - (1 - t) * (1 - t) * (1 - t) : index == last - 1 ? t * t * t : t - sin(2 * .pi * t) / (2 * .pi)
                let point = (1 - round) * (p[index] + eased * (p[index + 1] - p[index])) + round * ((1 - weight) * from + weight * to)
                points.append(CGPoint(x: point.x, y: point.y))
            }
        }
        return points
    }

    /// everything the mark paints, in base pixels
    func bounds(unit: CGFloat) -> CGRect {
        let weight = CGFloat(style.weight), stroke = self.stroke(unit: unit)
        switch kind {
        case .text(let text):
            let size = CTLineGetBoundsWithOptions(CaptureDocument.line(text, color: style.color.cgColor, size: unit * 8 * weight, style: style), [])
            return CGRect(x: from.x, y: from.y, width: size.width, height: unit * 10 * weight).insetBy(dx: -unit, dy: -unit)
        case .counter: return CGRect(x: from.x, y: from.y, width: 0, height: 0).insetBy(dx: -unit * 7.5 * weight, dy: -unit * 7.5 * weight)
        case .pen(let points), .marker(let points):
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
                .insetBy(dx: -stroke, dy: -stroke)
        case .arrow:
            let spine = spine, xs = spine.map(\.x), ys = spine.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
                .insetBy(dx: -unit * 12 * weight, dy: -unit * 12 * weight)
        case .measure: return rect.insetBy(dx: -unit * 12 * weight, dy: -unit * 12 * weight)
        default: return rect.insetBy(dx: -stroke, dy: -stroke)
        }
    }

    /// the width of its line, in base pixels
    func stroke(unit: CGFloat) -> CGFloat {
        if case .marker = kind { return unit * 8 * style.weight }
        return unit * 1.5 * style.weight
    }

    /// whether a click at `point` lands on the mark
    func contains(_ point: CGPoint, unit: CGFloat) -> Bool {
        let reach = max(unit * 3, stroke(unit: unit) / 2)
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let d = CGPoint(x: b.x - a.x, y: b.y - a.y), length = d.x * d.x + d.y * d.y
            let t = length == 0 ? 0 : max(0, min(1, ((point.x - a.x) * d.x + (point.y - a.y) * d.y) / length))
            return hypot(point.x - (a.x + t * d.x), point.y - (a.y + t * d.y)) <= reach
        }
        switch kind {
        case .arrow:
            let spine = spine
            return zip(spine, spine.dropFirst()).contains { near($0, $1) }
        case .line, .measure: return near(from, to)
        case .pen(let points), .marker(let points): return zip(points, points.dropFirst()).contains { near($0, $1) }
        case .box, .oval:
            return rect.insetBy(dx: -reach, dy: -reach).contains(point) && (style.fill != nil || !rect.insetBy(dx: reach, dy: reach).contains(point))
        default: return bounds(unit: unit).contains(point)
        }
    }
}

/// a mark's colour, sRGB, with its opacity
nonisolated struct CaptureInk: Equatable, Codable, Sendable {
    var r: CGFloat, g: CGFloat, b: CGFloat
    var a = 1.0

    static let red = CaptureInk(r: 1, g: 0.23, b: 0.19), yellow = CaptureInk(r: 1, g: 0.8, b: 0), green = CaptureInk(r: 0.2, g: 0.78, b: 0.35)
    static let blue = CaptureInk(r: 0.04, g: 0.52, b: 1), white = CaptureInk(r: 1, g: 1, b: 1), black = CaptureInk(r: 0, g: 0, b: 0)
    /// the quick picks, in key order
    static let picks: [(name: String, ink: CaptureInk)] = [
        ("Red", .red), ("Yellow", .yellow), ("Green", .green), ("Blue", .blue), ("White", .white), ("Black", .black),
    ]

    /// opaque: a mark's opacity is laid over the whole mark, not each stroke of it
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    /// what reads on top of it
    var contrast: CGColor { CGColor(gray: 0.299 * r + 0.587 * g + 0.114 * b > 0.6 ? 0 : 1, alpha: 1) }

    func faded(_ a: Double) -> CaptureInk { CaptureInk(r: r, g: g, b: b, a: a) }
}

/// how a mark is drawn; each tool keeps its own
nonisolated struct CaptureStyle: Equatable, Codable, Sendable {
    enum Head: String, Codable, CaseIterable, Identifiable, Sendable {
        case none = "None", solid = "Solid", open = "Open", dot = "Dot"

        var id: Self { self }
    }

    enum Face: String, Codable, CaseIterable, Identifiable, Sendable {
        case system = "System", serif = "Serif", rounded = "Rounded", mono = "Mono"

        var id: Self { self }
    }

    enum Dash: String, Codable, CaseIterable, Identifiable, Sendable {
        case solid = "Solid", dashed = "Dashed", dotted = "Dotted"

        var id: Self { self }
    }

    var color = CaptureInk.red
    /// stroke width and type size, as a multiple of the regular one
    var weight = 1.0
    /// a rectangle's or ellipse's inside
    var fill: CaptureInk?
    /// what an arrow ends in
    var head = Head.solid
    /// what it starts in
    var tail = Head.none
    /// an arrow's line
    var dash = Dash.solid
    /// how round an arrow's line is through its bends: 0 straight between them, 1 the circle through three of them
    var bend = 0.8
    /// text's typeface and its styles
    var face = Face.system
    var bold = true
    var italic = false
    var underline = false
    var strike = false
    /// how dark a spotlight leaves the rest, 0...1
    var dim = 0.55
    /// a spotlight that lights an ellipse
    var round = false
    /// a spotlight rectangle's corner radius, in units
    var corner = 2.0

    static let weights = 0.4...4.0, strengths = 0.3...4.0
    static let corners = 0.0...40.0
    static let bends = 0.0...1.0

    /// text's font at `size`
    func font(size: CGFloat) -> NSFont {
        let design: NSFontDescriptor.SystemDesign = [.system: .default, .serif: .serif, .rounded: .rounded, .mono: .monospaced][face] ?? .default
        let plain = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular).fontDescriptor
        let designed = plain.withDesign(design) ?? plain
        return NSFont(descriptor: italic ? designed.withSymbolicTraits(.italic) : designed, size: size) ?? .systemFont(ofSize: size)
    }

    init(color: CaptureInk = .red, weight: Double = 1, fill: CaptureInk? = nil) {
        (self.color, self.weight, self.fill) = (color, weight, fill)
    }

    /// a style kept by a build that knew fewer of these still reads
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        color = try values.decodeIfPresent(CaptureInk.self, forKey: .color) ?? color
        weight = try values.decodeIfPresent(Double.self, forKey: .weight) ?? weight
        fill = try values.decodeIfPresent(CaptureInk.self, forKey: .fill)
        head = try values.decodeIfPresent(Head.self, forKey: .head) ?? head
        tail = try values.decodeIfPresent(Head.self, forKey: .tail) ?? tail
        dash = try values.decodeIfPresent(Dash.self, forKey: .dash) ?? dash
        bend = try values.decodeIfPresent(Double.self, forKey: .bend) ?? bend
        face = try values.decodeIfPresent(Face.self, forKey: .face) ?? face
        bold = try values.decodeIfPresent(Bool.self, forKey: .bold) ?? bold
        italic = try values.decodeIfPresent(Bool.self, forKey: .italic) ?? italic
        underline = try values.decodeIfPresent(Bool.self, forKey: .underline) ?? underline
        strike = try values.decodeIfPresent(Bool.self, forKey: .strike) ?? strike
        dim = try values.decodeIfPresent(Double.self, forKey: .dim) ?? dim
        round = try values.decodeIfPresent(Bool.self, forKey: .round) ?? round
        corner = try values.decodeIfPresent(Double.self, forKey: .corner) ?? corner
    }
}

/// a ruler along one row or column of a capture, its ends on the capture's edges; base pixels
nonisolated struct CaptureRuler: Equatable {
    /// where the pointer was when it was fitted
    let at: CGPoint
    /// along a column, not a row
    let down: Bool
    /// every place an end can jump to, ascending
    let edges: [Int]
    private(set) var low: Int
    private(set) var high: Int
    /// the end the arrows move: true the high one
    var end: Bool?

    /// between the edges either side of `point`
    init?(at point: CGPoint, down: Bool, edges: [Int]) {
        let along = Int(floor(down ? point.y : point.x))
        guard let low = edges.last(where: { $0 <= along }), let high = edges.first(where: { $0 > along }) else { return nil }
        (at, self.down, self.edges, self.low, self.high) = (point, down, edges, low, high)
    }

    var from: CGPoint { point(low) }
    var to: CGPoint { point(high) }

    private func point(_ along: Int) -> CGPoint {
        down ? CGPoint(x: floor(at.x) + 0.5, y: CGFloat(along)) : CGPoint(x: CGFloat(along), y: floor(at.y) + 0.5)
    }

    /// moves the picked end `count` edges on, or with `fine` that many pixels; never onto or past the other end
    mutating func move(_ count: Int, fine: Bool) {
        guard let end, let first = edges.first, let last = edges.last else { return }
        var value = end ? high : low
        if fine {
            value = min(max(value + count, first), last)
        } else {
            for _ in 0..<abs(count) {
                guard let next = count > 0 ? edges.first(where: { $0 > value }) : edges.last(where: { $0 < value }) else { break }
                value = next
            }
            guard end ? value > low : value < high else { return }
        }
        if end { high = max(value, low + 1) } else { low = min(value, high - 1) }
    }
}

/// how a capture is dressed on its way out; lengths are in points
nonisolated struct CaptureLook: Equatable, Codable, Sendable {
    enum Backdrop: String, Codable, CaseIterable, Identifiable, Sendable {
        case none = "None", white = "White", black = "Black", sky = "Sky", sand = "Sand", moss = "Moss", slate = "Slate"

        var id: Self { self }

        /// top-left and bottom-right, sRGB; nil leaves the padding transparent
        var colors: [[CGFloat]]? {
            switch self {
            case .none: nil
            case .white: [[1, 1, 1], [1, 1, 1]]
            case .black: [[0, 0, 0], [0, 0, 0]]
            case .sky: [[0.56, 0.78, 0.98], [0.2, 0.45, 0.86]]
            case .sand: [[0.98, 0.9, 0.76], [0.93, 0.62, 0.42]]
            case .moss: [[0.72, 0.88, 0.72], [0.2, 0.52, 0.42]]
            case .slate: [[0.62, 0.66, 0.72], [0.2, 0.23, 0.29]]
            }
        }
    }

    /// −1…1; 0 leaves the capture as taken
    var brightness = 0.0
    var contrast = 0.0
    var padding = 0.0
    var backdrop = Backdrop.none
    /// sRGB red, green, blue of a plain backdrop; it stands in for `backdrop`
    var solid: [Double]?
    var corner = 0.0
    /// 0…1; drawn into the padding, so it needs some
    var shadow = 0.0

    /// the backdrop's gradient, top-left to bottom-right; nil is clear
    var fill: [[CGFloat]]? { solid.map { [$0.map { CGFloat($0) }, $0.map { CGFloat($0) }] } ?? backdrop.colors }
}

/// a capture being marked up: the untouched bitmap, the marks over it, the crop and the look
@MainActor @Observable
final class CaptureDocument {
    private struct State: Equatable {
        var marks: [CaptureMark] = []
        var crop: CGRect?
        var look = CaptureLook()
    }

    let base: CGImage
    /// pixels per point
    let scale: CGFloat
    /// `base` with the look's brightness and contrast; what is shown and what patches sample
    private(set) var source: CGImage
    /// moves on every change, undo and redo
    private(set) var revision = 0
    private var state = State() {
        didSet {
            revision += 1
            guard state.look.brightness != oldValue.look.brightness || state.look.contrast != oldValue.look.contrast else { return }
            source = Self.toned(base, state.look)
            (patches, matched) = ([:], nil)
        }
    }
    /// measurements read in pixels, not points
    var inPixels = false { didSet { revision += 1 } }
    private var undone: [State] = []
    private var history: [State] = []
    /// the tag of the change on top of `history`: a run of changes with one tag is one undo step
    @ObservationIgnored private var merging: String?
    @ObservationIgnored private var patches: [String: CGImage] = [:]
    /// `source` in a screen's colour space, so drawing it to that screen converts nothing; dropped when `source` changes
    @ObservationIgnored var matched: CGImage?

    init(base: CGImage, scale: CGFloat = 2) {
        self.base = base
        self.scale = scale
        source = base
    }

    var marks: [CaptureMark] { state.marks }
    /// in base pixels; nil shows the whole image
    var crop: CGRect? { state.crop }
    var look: CaptureLook { state.look }
    var size: CGSize { CGSize(width: base.width, height: base.height) }
    /// the part of the capture that leaves, in base pixels
    var frame: CGRect { crop ?? CGRect(origin: .zero, size: size) }
    /// the rendered capture in pixels: the frame and the look's padding
    var outputSize: CGSize {
        let pad = (look.padding * scale).rounded() * 2
        return CGSize(width: frame.width + pad, height: frame.height + pad)
    }
    /// where base pixel (0, 0) lies in the rendered capture
    var origin: CGPoint {
        let pad = (look.padding * scale).rounded()
        return CGPoint(x: pad - frame.minX, y: pad - frame.minY)
    }
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    /// what every mark's size is a multiple of, in base pixels: 1/500 of the image's mean side, so
    /// marks look alike on any capture, and never under 2.5
    var unit: CGFloat { max(2.5, (size.width * size.height).squareRoot() / 500) }

    private func change(merging tag: String? = nil, _ edit: (inout State) -> Void) {
        var next = state
        edit(&next)
        guard next != state else { return }
        if tag == nil || tag != merging || history.isEmpty { history.append(state) }
        merging = tag
        undone = []
        state = next
    }

    func add(_ mark: CaptureMark) { change { $0.marks.append(mark) } }
    func add(_ marks: [CaptureMark]) { change { $0.marks += marks } }
    func remove(_ ids: Set<CaptureMark.ID>) { change { $0.marks.removeAll { ids.contains($0.id) } } }
    /// puts `marks` in place of the ones with `ids`; a run of these with one `tag` is one undo step
    func swap(_ ids: Set<CaptureMark.ID>, for marks: [CaptureMark], merging tag: String) {
        change(merging: tag) { state in
            state.marks.removeAll { ids.contains($0.id) }
            state.marks += marks
        }
    }

    /// swaps in `mark` for the one with its id; `merging` folds a run of nudges into one undo step
    func replace(_ mark: CaptureMark, merging tag: String? = nil) {
        change(merging: tag) { state in
            if let index = state.marks.firstIndex(where: { $0.id == mark.id }) { state.marks[index] = mark }
        }
    }

    /// a run of changes with one tag, a slider's, is one undo step
    func setLook(_ look: CaptureLook, merging tag: String? = nil) { change(merging: tag) { $0.look = look } }

    /// crops to `rect` clamped to the image; a sliver under 8 pixels clears the crop
    func setCrop(_ rect: CGRect?) {
        let clamped = rect?.intersection(CGRect(origin: .zero, size: size)).integral
        change { $0.crop = clamped.flatMap { $0.width >= 8 && $0.height >= 8 ? $0 : nil } }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        undone.append(state)
        merging = nil
        state = last
    }

    func redo() {
        guard let next = undone.popLast() else { return }
        history.append(state)
        merging = nil
        state = next
    }

    /// the topmost mark under `point`, in the order they are drawn
    func mark(at point: CGPoint, where wanted: (CaptureMark) -> Bool = { _ in true }) -> CaptureMark? {
        let drawn = (marks.filter(\.kind.isPatch) + marks.filter { !$0.kind.isPatch }).filter(wanted)
        return drawn.last { $0.kind != .spotlight && $0.contains(point, unit: unit) }
            ?? drawn.last { $0.kind == .spotlight && $0.rect.contains(point) }
    }

    /// the shown pixel at `point` as "#RRGGBB"
    func hex(at point: CGPoint) -> String? {
        guard let pixel = source.cropping(to: CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)),
            let rgb = Self.pixels(of: pixel, across: 1, down: 1)
        else { return nil }
        return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    }

    /// where the shown pixels step along the row or column through `point`, and the frame's two ends; base pixels
    func edges(through point: CGPoint, down: Bool) -> [Int] {
        let frame = frame.integral
        let strip = down
            ? CGRect(x: floor(point.x), y: frame.minY, width: 1, height: frame.height)
            : CGRect(x: frame.minX, y: floor(point.y), width: frame.width, height: 1)
        let count = Int(down ? frame.height : frame.width), start = Int(down ? frame.minY : frame.minX)
        guard frame.contains(point), let piece = source.cropping(to: strip),
            let rgba = Self.pixels(of: piece, across: down ? 1 : count, down: down ? count : 1)
        else { return [] }
        // the widest channel's change into each pixel, signed
        let steps: [Int] = (1..<count).map { (i: Int) -> Int in
            let changes: [Int] = (0..<3).map { Int(rgba[i * 4 + $0]) - Int(rgba[i * 4 - 4 + $0]) }
            return changes.max { abs($0) < abs($1) } ?? 0
        }
        var edges = [start], i = 0
        while i < steps.count {
            guard abs(steps[i]) >= 14 else {
                i += 1
                continue
            }
            // a ramp one way is one edge, at its steepest
            var steepest = i
            while i < steps.count, abs(steps[i]) >= 14, (steps[i] > 0) == (steps[steepest] > 0) {
                if abs(steps[i]) > abs(steps[steepest]) { steepest = i }
                i += 1
            }
            edges.append(start + steepest + 1)
        }
        return edges + [start + count]
    }

    // MARK: - Drawing

    nonisolated private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let filters = CIContext(options: [.workingColorSpace: sRGB])

    private static func toned(_ image: CGImage, _ look: CaptureLook) -> CGImage {
        guard look.brightness != 0 || look.contrast != 0 else { return image }
        let input = CIImage(cgImage: image)
        let output = input.applyingFilter(
            "CIColorControls", parameters: [kCIInputBrightnessKey: look.brightness * 0.4, kCIInputContrastKey: 1 + look.contrast * 0.6])
        return filters.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: sRGB) ?? image
    }

    nonisolated private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// `image` squeezed to `across` × `down` as RGBA bytes, top row first
    private static func pixels(of image: CGImage, across: Int, down: Int) -> [UInt8]? {
        guard let context = bitmap(across, down), let data = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: across, height: down))
        let row = context.bytesPerRow, bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<down).flatMap { y in (0..<across * 4).map { bytes[y * row + $0] } }
    }

    /// draws `image` upright in a context whose y runs down
    private static func place(_ image: CGImage, in rect: CGRect, of context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    fileprivate static func line(_ text: String, color: CGColor, size: CGFloat, halo: CGColor? = nil, style: CaptureStyle? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): style.map { $0.font(size: size) as CTFont } ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        if style?.underline == true { attributes[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue }
        if let halo {
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = halo
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = 14
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func write(_ line: CTLine, at baseline: CGPoint, in context: CGContext) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baseline
        CTLineDraw(line, context)
    }

    /// what a patch mark puts over `area`: unreadable at any zoom, as nothing finer than a block of the source survives
    /// `strength` scales how coarse a blur or a pixelate is
    private func patch(_ kind: CaptureMark.Kind, strength: Double, over area: CGRect, cached: Bool) -> CGImage? {
        let key = "\(kind) \(strength) \(area)"
        if let made = patches[key] { return made }
        guard let piece = source.cropping(to: area) else { return nil }
        let made: CGImage?
        switch kind {
        case .erase:
            // a Coons patch of the pixels just outside each edge
            let across = min(64, Int(area.width)), down = min(64, Int(area.height))
            let outer = area.insetBy(dx: -2, dy: -2).intersection(CGRect(origin: .zero, size: size))
            func edge(_ strip: CGRect, _ count: Int, tall: Bool) -> [UInt8]? {
                source.cropping(to: strip).flatMap { Self.pixels(of: $0, across: tall ? 1 : count, down: tall ? count : 1) }
            }
            guard let context = Self.bitmap(across, down), let data = context.data,
                let top = edge(CGRect(x: area.minX, y: outer.minY, width: area.width, height: 1), across, tall: false),
                let bottom = edge(CGRect(x: area.minX, y: outer.maxY - 1, width: area.width, height: 1), across, tall: false),
                let left = edge(CGRect(x: outer.minX, y: area.minY, width: 1, height: area.height), down, tall: true),
                let right = edge(CGRect(x: outer.maxX - 1, y: area.minY, width: 1, height: area.height), down, tall: true)
            else { return nil }
            let bytes = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
            for y in 0..<down {
                for x in 0..<across {
                    let u = (Double(x) + 0.5) / Double(across), v = (Double(y) + 0.5) / Double(down)
                    for c in 0..<3 {
                        func at(_ edge: [UInt8], _ i: Int) -> Double { Double(edge[i * 4 + c]) }
                        let ruled = (1 - u) * at(left, y) + u * at(right, y) + (1 - v) * at(top, x) + v * at(bottom, x)
                        let corners =
                            (1 - u) * (1 - v) * at(top, 0) + u * (1 - v) * at(top, across - 1) + (1 - u) * v * at(bottom, 0)
                            + u * v * at(bottom, across - 1)
                        bytes[y * row + x * 4 + c] = UInt8(max(0, min(255, ruled - corners)))
                    }
                    bytes[y * row + x * 4 + 3] = 255
                }
            }
            made = context.makeImage()
        default:
            let block = unit * (kind == .blur ? 3 : 5) * strength
            let across = max(1, Int(area.width / block)), down = max(1, Int(area.height / block))
            guard let small = Self.bitmap(across, down) else { return nil }
            small.interpolationQuality = .medium
            small.draw(piece, in: CGRect(x: 0, y: 0, width: across, height: down))
            made = small.makeImage()
        }
        if cached, let made {
            if patches.count > 256 { patches = [:] }
            patches[key] = made
        }
        return made
    }

    /// `image` converted to `space`: the very pixels a draw of it into `space` makes
    @concurrent static func matched(_ image: CGImage, to space: CGColorSpace?) async -> CGImage? {
        guard let space, image.colorSpace != space,
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// the look's backdrop and the card's shadow around a frame of `frame` pixels, into a context laid out as `draw`'s
    nonisolated private static func dress(_ context: CGContext, look: CaptureLook, frame: CGSize, scale: CGFloat) {
        let pad = (look.padding * scale).rounded()
        let out = CGRect(x: 0, y: 0, width: frame.width + pad * 2, height: frame.height + pad * 2)
        let card = CGRect(x: pad, y: pad, width: frame.width, height: frame.height)
        let radius = min(look.corner * scale, card.width / 2, card.height / 2)
        if let colors = look.fill?.map({ CGColor(srgbRed: $0[0], green: $0[1], blue: $0[2], alpha: 1) }),
            let gradient = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)
        {
            context.saveGState()
            context.clip(to: out)
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: out.maxX, y: out.maxY), options: [])
            context.restoreGState()
        }
        if look.shadow > 0, pad > 0 {
            // drawn as rings so it is the same at any zoom; each ring leaves out the middle the capture covers
            let spread = min(pad, 20 * scale), rings = 14, covered = card.insetBy(dx: radius, dy: radius)
            context.setFillColor(CGColor(gray: 0, alpha: 0.5 * look.shadow / Double(rings)))
            for ring in 0..<rings {
                let grow = spread * CGFloat(ring) / CGFloat(rings)
                let rect = card.insetBy(dx: -grow, dy: -grow).offsetBy(dx: 0, dy: spread * 0.35)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius + grow, cornerHeight: radius + grow, transform: nil))
                context.addRect(covered)
                context.fillPath(using: .evenOdd)
            }
        }
    }

    /// `dress` alone, laid out as `render` lays out a whole capture
    @concurrent private static func backdrop(_ look: CaptureLook, frame: CGSize, scale: CGFloat) async -> CGImage? {
        let pad = (look.padding * scale).rounded()
        guard let context = bitmap(Int(frame.width + pad * 2), Int(frame.height + pad * 2)) else { return nil }
        context.translateBy(x: 0, y: frame.height + pad * 2)
        context.scaleBy(x: 1, y: -1)
        dress(context, look: look, frame: frame, scale: scale)
        return context.makeImage()
    }

    /// draws the capture as it leaves, origin at the output's top-left, y down, one output pixel a unit; `dirty` (output
    /// pixels) skips what lies outside it; `marks` stand in while one is dragged; `dressed` false leaves out the look,
    /// `bare` only its backdrop and shadow; `screen`, the colour space drawn to, picks `matched` when it is in it
    func draw(
        in context: CGContext, dirty: CGRect? = nil, marks shown: [CaptureMark]? = nil, dressed: Bool = true, bare: Bool = false,
        screen: CGColorSpace? = nil
    ) {
        let marks = shown ?? self.marks, unit = unit, frame = frame
        let pad = (look.padding * scale).rounded()
        let card = CGRect(x: pad, y: pad, width: frame.width, height: frame.height)
        let radius = dressed ? min(look.corner * scale, card.width / 2, card.height / 2) : 0
        if dressed, !bare { Self.dress(context, look: look, frame: frame.size, scale: scale) }
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.translateBy(x: origin.x, y: origin.y)
        let seen = (dirty?.offsetBy(dx: -origin.x, dy: -origin.y).intersection(frame) ?? frame).integral.intersection(frame)
        guard !seen.isEmpty else { return }
        let base = matched.flatMap { $0.colorSpace == screen ? $0 : nil } ?? source
        if let piece = base.cropping(to: seen) { Self.place(piece, in: seen, of: context) }

        let whole = CGRect(origin: .zero, size: size)
        for mark in marks where mark.kind.isPatch {
            let area = mark.rect.integral.intersection(whole)
            guard area.intersects(seen), area.width >= 1, area.height >= 1 else { continue }
            context.saveGState()
            defer { context.restoreGState() }
            if let cut = CaptureMark.path(mark.outline, in: mark.rect) {
                context.addPath(cut)
                context.clip()
            }
            if mark.kind == .solid {
                context.setFillColor(mark.style.color.cgColor)
                context.fill(mark.rect)
            } else if let patch = patch(mark.kind, strength: mark.style.weight, over: area, cached: shown == nil) {
                context.interpolationQuality = mark.kind == .pixelate ? .none : .high
                Self.place(patch, in: area, of: context)
            }
        }
        let lit = marks.filter { $0.kind == .spotlight }
        if !lit.isEmpty {
            // one sheet of dark, so the newest spotlight's dimness is every spotlight's; each spotlight clears its part
            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(CGColor(gray: 0, alpha: lit.last?.style.dim ?? 0))
            context.fill(frame)
            context.setBlendMode(.clear)
            for mark in lit {
                let corner = min(unit * mark.style.corner, mark.rect.width / 2, mark.rect.height / 2)
                context.addPath(
                    CaptureMark.path(mark.outline, in: mark.rect)
                        ?? (mark.style.round
                            ? CGPath(ellipseIn: mark.rect, transform: nil)
                            : CGPath(roundedRect: mark.rect, cornerWidth: corner, cornerHeight: corner, transform: nil)))
            }
            context.fillPath()
            context.endTransparencyLayer()
            context.restoreGState()
        }
        var count = 0
        for mark in marks where !mark.kind.isPatch && mark.kind != .spotlight {
            if mark.kind == .counter { count += 1 }
            guard mark.bounds(unit: unit).intersects(seen) else { continue }
            context.saveGState()
            defer { context.restoreGState() }
            let style = mark.style, weight = CGFloat(style.weight), color = style.color.cgColor, stroke = mark.stroke(unit: unit)
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setLineWidth(stroke)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            if mark.isHighlight { context.setBlendMode(.multiply) }
            context.setAlpha(style.color.a)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer() }
            switch mark.kind {
            case .box, .oval:
                let corner = min(unit * 2, mark.rect.width / 2, mark.rect.height / 2)
                let path =
                    mark.kind == .oval
                    ? CGPath(ellipseIn: mark.rect, transform: nil)
                    : CGPath(roundedRect: mark.rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
                if let fill = style.fill {
                    context.setFillColor(fill.cgColor)
                    context.addPath(path)
                    context.fillPath()
                    context.setFillColor(color)
                }
                context.addPath(path)
                context.strokePath()
            case .line: context.strokeLineSegments(between: [mark.from, mark.to])
            case .pen(let points):
                context.addLines(between: points)
                context.strokePath()
            case .marker(let points):
                // a square-ended stroke grown by `corner` all round, which rounds its ends' corners by that much
                let corner = stroke * 0.2, line = CGMutablePath()
                // points a good part of the width apart, so a jitter at either end cannot turn that end
                var spaced = Array(points.prefix(1))
                for point in points.dropFirst() where hypot(point.x - spaced[spaced.count - 1].x, point.y - spaced[spaced.count - 1].y) >= stroke * 0.4 {
                    spaced.append(point)
                }
                if let end = points.last, spaced.count > 1, end != spaced[spaced.count - 1] { spaced[spaced.count - 1] = end }
                line.addLines(between: spaced)
                context.addPath(line.copy(strokingWithWidth: stroke - corner * 2, lineCap: .butt, lineJoin: .round, miterLimit: 10))
                context.setLineWidth(corner * 2)
                context.drawPath(using: .fillStroke)
            case .highlight:
                context.addPath(CaptureMark.path(mark.outline, in: mark.rect) ?? CGPath(rect: mark.rect, transform: nil))
                context.fillPath()
            case .arrow:
                let spine = mark.spine
                // how far along the spine each of its points is
                let run = zip(spine, spine.dropFirst()).reduce(into: [CGFloat(0)]) { $0.append($0[$0.count - 1] + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
                guard let length = run.last, length > 0 else { continue }
                func point(at distance: CGFloat) -> CGPoint {
                    let next = run.firstIndex { $0 >= distance } ?? run.count - 1
                    guard next > 0, run[next] > run[next - 1] else { return spine[next] }
                    let t = (distance - run[next - 1]) / (run[next] - run[next - 1]), a = spine[next - 1], b = spine[next]
                    return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                }
                let head = min(unit * 7 * weight, length * (style.tail == .none ? 0.6 : 0.3))
                // a solid head hides the shaft's end, so the shaft stops inside it
                let start = style.tail == .solid ? head * 0.6 : 0, end = length - (style.head == .solid ? head * 0.6 : 0)
                context.saveGState()
                switch style.dash {
                case .solid: break
                case .dashed: context.setLineDash(phase: 0, lengths: [unit * 4 * weight, unit * 3.5 * weight])
                case .dotted: context.setLineDash(phase: 0, lengths: [0, unit * 3 * weight])
                }
                context.addLines(between: [point(at: start)] + zip(spine, run).filter { $0.1 > start && $0.1 < end }.map(\.0) + [point(at: end)])
                context.strokePath()
                context.restoreGState()
                func toward(_ tip: CGPoint, from tail: CGPoint, back: CGFloat, turn: CGFloat) -> CGPoint {
                    let angle = atan2(tip.y - tail.y, tip.x - tail.x) + turn
                    return CGPoint(x: tip.x - back * cos(angle), y: tip.y - back * sin(angle))
                }
                // each head points along the line as it arrives
                for (shape, tip, tail) in [(style.head, mark.to, point(at: length - head)), (style.tail, mark.from, point(at: head))] {
                    switch shape {
                    case .none: break
                    case .dot:
                        let radius = head * 0.35
                        context.fillEllipse(in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
                    case .solid, .open:
                        context.move(to: toward(tip, from: tail, back: head, turn: 0.45))
                        context.addLine(to: tip)
                        context.addLine(to: toward(tip, from: tail, back: head, turn: -0.45))
                        if shape == .solid { context.closePath() }
                        context.drawPath(using: shape == .solid ? .fillStroke : .stroke)
                    }
                }
            case .measure:
                let dx = mark.to.x - mark.from.x, dy = mark.to.y - mark.from.y, length = hypot(dx, dy)
                guard length > 0 else { continue }
                let tick = CGPoint(x: -dy / length * unit * 3, y: dx / length * unit * 3)
                // each tick lies inside the span, its outer side on the end it marks
                let half = min(unit * weight, length) / 2, inset = CGPoint(x: dx / length * half, y: dy / length * half)
                let first = CGPoint(x: mark.from.x + inset.x, y: mark.from.y + inset.y), last = CGPoint(x: mark.to.x - inset.x, y: mark.to.y - inset.y)
                context.setLineWidth(unit * weight)
                context.setLineCap(.butt)
                context.strokeLineSegments(between: [
                    mark.from, mark.to,
                    CGPoint(x: first.x - tick.x, y: first.y - tick.y), CGPoint(x: first.x + tick.x, y: first.y + tick.y),
                    CGPoint(x: last.x - tick.x, y: last.y - tick.y), CGPoint(x: last.x + tick.x, y: last.y + tick.y),
                ])
                let size = unit * 8 * weight
                let label = Self.line(
                    "\(Int((length / (inPixels ? 1 : scale)).rounded())) \(inPixels ? "px" : "pt")", color: style.color.contrast, size: size)
                let width = CTLineGetBoundsWithOptions(label, []).width
                let pill = CGRect(x: (mark.from.x + mark.to.x - width) / 2, y: (mark.from.y + mark.to.y - size * 1.3) / 2, width: width, height: size * 1.3)
                    .insetBy(dx: -size * 0.45, dy: 0)
                context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
                context.fillPath()
                Self.write(label, at: CGPoint(x: pill.minX + size * 0.45, y: pill.minY + size * 1.02), in: context)
            case .counter:
                let radius = unit * 7 * weight
                context.fillEllipse(in: CGRect(x: mark.from.x - radius, y: mark.from.y - radius, width: radius * 2, height: radius * 2))
                let label = Self.line("\(count)", color: style.color.contrast, size: radius * 1.15)
                let width = CTLineGetBoundsWithOptions(label, []).width
                Self.write(label, at: CGPoint(x: mark.from.x - width / 2, y: mark.from.y + radius * 0.41), in: context)
            case .text(let text):
                let size = unit * 8 * weight
                let baseline = CGPoint(x: mark.from.x, y: mark.from.y + size * 0.95)
                Self.write(
                    Self.line(text, color: color, size: size, halo: style.color.contrast.copy(alpha: 0.4), style: style), at: baseline, in: context)
                let line = Self.line(text, color: color, size: size, style: style)
                Self.write(line, at: baseline, in: context)
                if style.strike {
                    let width = CTLineGetBoundsWithOptions(line, []).width
                    context.fill(CGRect(x: baseline.x, y: baseline.y - size * 0.3, width: width, height: max(1, size * 0.07)))
                }
            default: break
            }
        }
    }

    /// the capture as it will be copied and saved: marks flattened in, cut to the crop, dressed in the look.
    /// `region` (base pixels) renders only that part, undressed, and of it only what is inside `outline`;
    /// `backdrop`, for a whole capture, is the look's backdrop and shadow, drawn already
    func render(region: CGRect? = nil, outline: [CGPoint] = [], backdrop: CGImage? = nil) -> CGImage? {
        let part = region.map { $0.integral.intersection(frame).offsetBy(dx: origin.x, dy: origin.y) } ?? CGRect(origin: .zero, size: outputSize)
        guard part.width >= 1, part.height >= 1, let context = Self.bitmap(Int(part.width), Int(part.height)) else { return nil }
        if let backdrop { context.draw(backdrop, in: CGRect(origin: .zero, size: part.size)) }
        context.translateBy(x: 0, y: part.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -part.minX, y: -part.minY)
        if let region, let cut = CaptureMark.path(outline, in: region.offsetBy(dx: origin.x, dy: origin.y)) {
            context.addPath(cut)
            context.clip()
        }
        draw(in: context, dirty: part, dressed: region == nil, bare: backdrop != nil)
        return context.makeImage()
    }

    /// `render`, with a whole capture's backdrop and shadow drawn off the main thread
    func rendered(region: CGRect? = nil, outline: [CGPoint] = []) async -> CGImage? {
        let (look, size) = (look, frame.size)
        guard region == nil, look.fill != nil || look.shadow > 0 else { return render(region: region, outline: outline) }
        let backdrop = await Self.backdrop(look, frame: size, scale: scale)
        return render(backdrop: look == self.look && size == frame.size ? backdrop : nil)
    }
}
