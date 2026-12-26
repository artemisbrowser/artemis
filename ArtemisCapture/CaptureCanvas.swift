// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit

/// lets the document roam as far as the clip's edges, or until an edge of it is at the clip's middle if that is further
final class CaptureClipView: NSClipView {
    /// the nearest allowed start to `origin` for a clip `size` long over a document `length` long, in one unit
    nonisolated static func roam(_ origin: CGFloat, size: CGFloat, length: CGFloat) -> CGFloat {
        min(max(origin, min(length - size, -size / 2)), max(0, length - size / 2))
    }

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        guard let document = documentView else { return proposed }
        var rect = proposed
        rect.origin.x = Self.roam(rect.origin.x, size: rect.width, length: document.frame.width)
        rect.origin.y = Self.roam(rect.origin.y, size: rect.height, length: document.frame.height)
        return rect
    }

    /// a press beside the document is the document's
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? documentView : hit
    }

    /// the whole document in the middle of the room inside the insets
    func center() {
        guard let document = documentView, frame.width > 0 else { return }
        // insets are in the clip's frame points, the bounds in magnified document points
        let unit = bounds.width / frame.width, insets = contentInsets
        let room = CGSize(width: bounds.width - (insets.left + insets.right) * unit, height: bounds.height - (insets.top + insets.bottom) * unit)
        setBoundsOrigin(CGPoint(
            x: -insets.left * unit - (room.width - document.frame.width) / 2,
            y: -insets.top * unit - (room.height - document.frame.height) / 2))
    }
}

/// pans by the wheel's own deltas, so a document that fits moves too and nothing springs back
private final class PanningScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let step = (event.hasPreciseScrollingDeltas ? 1 : 10) / magnification
        let seen = contentView.bounds
        let wanted = seen.offsetBy(dx: -event.scrollingDeltaX * step, dy: -event.scrollingDeltaY * step)
        contentView.setBoundsOrigin(contentView.constrainBoundsRect(wanted).origin)
        (documentView as? CaptureCanvas)?.isFitted = false
    }
}

/// the box being dragged out, faint where it passes the capture's edges
private final class CaptureGhost: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        NSColor.white.withAlphaComponent(0.45).setStroke()
        path.stroke()
        path.setLineDash([4, 4], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.45).setStroke()
        path.stroke()
    }
}

/// the pixels round a point, enlarged: round a pixel with its colour, or round a ruler's end with the edge marked
@MainActor
final class CaptureLoupe: NSView {
    /// pixels across
    private var span: CGFloat { edge == nil ? 11 : 21 }
    private(set) var image: CGImage?
    /// the image point in the middle
    private var middle = CGPoint.zero
    private var label = ""
    /// when it is a ruler's end that is shown: which way the ruler runs, which end, its colour and its width in pixels
    private var edge: (down: Bool, high: Bool, color: CGColor, width: CGFloat)?

    /// the label's font is looked up once, not at every pointer move
    private static let inked = NSFont.attribute(.monospacedSystemFont(ofSize: 10, weight: .semibold))
        .merging([.foregroundColor: NSColor.white]) { font, _ in font }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// shows `image` round `pixel` beside `point` of `host`, keeping inside it
    func show(_ image: CGImage, at pixel: CGPoint, label: String, beside point: CGPoint, in host: NSView) {
        (self.image, middle, self.label, edge) = (image, CGPoint(x: floor(pixel.x) + 0.5, y: floor(pixel.y) + 0.5), label, nil)
        if superview !== host { host.addSubview(self) }
        let side: CGFloat = 132
        let x = point.x + 20 + side > host.bounds.maxX ? point.x - 20 - side : point.x + 20
        let y = point.y + 20 + side > host.bounds.maxY ? point.y - 20 - side : point.y + 20
        frame = CGRect(x: x, y: y, width: side, height: side)
        needsDisplay = true
    }

    /// shows `image` round `end`, the `high` or low end of a ruler running `down` or across, over `point` of `host`
    func show(_ image: CGImage, end: CGPoint, down: Bool, high: Bool, color: CGColor, width: CGFloat, over point: CGPoint, in host: NSView) {
        (self.image, middle, label, edge) = (image, end, "", (down, high, color, width))
        if superview !== host { host.addSubview(self) }
        frame = CGRect(x: point.x, y: point.y, width: 0, height: 0).insetBy(dx: -84, dy: -84)
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let cell = bounds.width / span
        context.addEllipse(in: bounds.insetBy(dx: 1, dy: 1))
        context.clip()
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(bounds)
        let wanted = CGRect(x: middle.x - span / 2, y: middle.y - span / 2, width: span, height: span)
        let held = wanted.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let piece = image.cropping(to: held) {
            let target = CGRect(
                x: (held.minX - wanted.minX) * cell, y: (held.minY - wanted.minY) * cell, width: held.width * cell, height: held.height * cell)
            context.saveGState()
            context.interpolationQuality = .none
            context.translateBy(x: 0, y: target.minY + target.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(piece, in: target)
            context.restoreGState()
        }
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.18))
        context.setLineWidth(0.5)
        for line in 0...Int(span) {
            let x = (wanted.minX.rounded(.up) + CGFloat(line) - wanted.minX) * cell, y = (wanted.minY.rounded(.up) + CGFloat(line) - wanted.minY) * cell
            context.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: bounds.maxY), CGPoint(x: 0, y: y), CGPoint(x: bounds.maxX, y: y)])
        }
        if let edge {
            // the ruler runs from the middle away from its end; the edge is its last pixel, whose outer side is the end
            let along = bounds.midX, body = CGRect(x: edge.high ? 0 : along, y: along - edge.width * cell / 2, width: along, height: edge.width * cell)
            let past = CGRect(x: edge.high ? along - cell : along, y: 0, width: cell, height: bounds.maxY)
            func turned(_ rect: CGRect) -> CGRect { edge.down ? CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width) : rect }
            context.setFillColor(edge.color)
            context.fill(turned(body))
            context.setFillColor(NSColor.systemYellow.cgColor)
            context.fill(turned(past))
        } else {
            let pixel = CGRect(x: bounds.midX - cell / 2, y: bounds.midY - cell / 2, width: cell, height: cell)
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setLineWidth(2.5)
            context.stroke(pixel)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(1)
            context.stroke(pixel)
            let text = NSAttributedString(string: label, attributes: Self.inked)
            let size = text.size()
            let pill = CGRect(x: bounds.midX - size.width / 2 - 6, y: bounds.maxY - 30, width: size.width + 12, height: 16)
            context.setFillColor(CGColor(gray: 0, alpha: 0.75))
            context.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.fillPath()
            text.draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 1.5))
        }
        context.resetClip()
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        context.setLineWidth(2)
        context.strokeEllipse(in: bounds.insetBy(dx: 1, dy: 1))
    }
}

/// a capture drawn in a magnifying scroll view, taking the pointer and keys for the editor's tools.
/// one view point is `document.scale` output pixels; marks and the selection are in base pixels
@MainActor
final class CaptureCanvas: NSView, NSTextFieldDelegate {
    private enum Drag {
        case mark(CGPoint)
        case select(CGPoint)
        case moveSelection(CGPoint, CGRect)
        /// the selection as it was, and which of its sides follow the pointer: -1 the lesser, 1 the greater
        case stretch(CGRect, x: Int, y: Int)
        case movePicked(CGPoint, CaptureMark)
        /// a knot of the picked arrow as it was; -1 is the middle of a straight one, made a bend once it moves
        case knot(Int, CaptureMark)
        /// sides of the picked area mark as it was, as `stretch` has them
        case resize(CaptureMark, x: Int, y: Int)
    }

    private unowned let editor: CaptureEditor
    let scroll: NSScrollView = PanningScrollView()
    private let loupe = CaptureLoupe()
    /// over a ruler's picked end
    private let lens = CaptureLoupe()
    private let ghost = CaptureGhost()
    private var document: CaptureDocument { editor.document }
    /// the mark being dragged out or moved; drawn in place of the document's
    private var draft: CaptureMark?
    private var drag: Drag?
    private var held: (mark: CaptureMark.ID, knot: Int)?
    /// the picked arrow's knot last clicked, by its place in `knots`
    private var knot: Int? {
        get { held.flatMap { $0.mark == editor.picked ? $0.knot : nil } }
        set { held = newValue.flatMap { knot in editor.picked.map { ($0, knot) } } }
    }
    private var typing: (at: CGPoint, field: NSTextField)?
    /// fitted under the pointer while 1 or 2 is held; a click leaves it as a mark
    private(set) var ruler: CaptureRuler? {
        didSet {
            guard ruler != oldValue else { return }
            redraw(oldValue.map(mark), ruler.map(mark))
            magnify()
        }
    }
    /// the key code holding `ruler` up
    private var holding: UInt16?
    /// the ruler let go of, and when: holding again soon and nearby brings it back
    private var lapsed: (ruler: CaptureRuler, at: TimeInterval)?
    private var repeats = 0
    /// where the pointer last moved to, in the window
    private var pointer: CGPoint?
    /// zoomed to fit, and kept so as the window or the capture changes size
    fileprivate(set) var isFitted = true
    private var drawn: (revision: Int, selection: CGRect?, picked: CaptureMark.ID?) = (-1, nil, nil)
    /// the points of a lasso being drawn, in base pixels; nil when the drag is of a box
    private var lasso: [CGPoint]?
    /// the outline a box being dragged out takes
    private var form: [CGPoint] = []

    init(editor: CaptureEditor) {
        self.editor = editor
        super.init(frame: .zero)
        scroll.contentView = CaptureClipView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = CaptureEditorView.insets
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.02
        scroll.maxMagnification = 32
        scroll.documentView = self
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll)
        center.addObserver(self, selector: #selector(pinched), name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
        center.addObserver(self, selector: #selector(letGo), name: NSWindow.didResignKeyNotification, object: nil)
        scroll.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
        track()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Capture" }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// the sides of the selection a press at `point` takes, -1 the lesser and 1 the greater; none is its inside, nil off it
    private func grip(at point: CGPoint) -> (x: Int, y: Int)? {
        guard editor.tool == .select, let selection = editor.selection else { return nil }
        return grip(at: point, on: selection)
    }

    private func grip(at point: CGPoint, on rect: CGRect) -> (x: Int, y: Int)? {
        let reach = 7 * document.scale / zoom
        guard rect.insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
        func side(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int { abs(value - low) <= reach ? -1 : abs(value - high) <= reach ? 1 : 0 }
        return (side(point.x, rect.minX, rect.maxX), side(point.y, rect.minY, rect.maxY))
    }

    /// the picked mark, or the draft standing in for it
    private var drawnPick: CaptureMark? { draft.flatMap { $0.id == editor.picked ? $0 : nil } ?? editor.pickedMark }

    /// the picked mark as drawn, when a drag on its sides resizes it
    private var sized: CaptureMark? {
        guard editor.selection == nil, let mark = drawnPick, mark.kind.isArea else { return nil }
        return mark
    }

    /// the system's four-arrow cursor, which AppKit has no name for
    private static let move: NSCursor = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors/move/cursor.pdf"
        return NSImage(contentsOfFile: path).map { NSCursor(image: $0, hotSpot: CGPoint(x: 12, y: 12)) } ?? .openHand
    }()

    /// the mark a press at `point` takes: any with Select, else one the tool in hand draws
    private func hit(at point: CGPoint) -> CaptureMark? {
        let tool = editor.tool
        return document.mark(at: point) { tool == .select || CaptureTool($0.kind) == tool }
    }

    /// takes hold of the picked mark's side or knot, else of the mark under `point`
    private func grab(at point: CGPoint, clicks: Int) -> Bool {
        if let sized, let grip = grip(at: point, on: sized.rect), grip != (0, 0) {
            drag = .resize(sized, x: grip.x, y: grip.y)
            return true
        }
        if editor.selection == nil, let arrow {
            if let index = knot(of: arrow, at: point) {
                (knot, drag, needsDisplay) = (index < 0 ? nil : index, .knot(index, arrow), true)
                return true
            }
            if clicks == 2, arrow.contains(point, unit: document.unit) {
                // the new knot goes after every bend the line has passed by the piece of it that was clicked
                let spine = arrow.spine
                func gap(_ index: Int, _ to: CGPoint) -> CGFloat {
                    let a = spine[index], d = CGPoint(x: spine[index + 1].x - a.x, y: spine[index + 1].y - a.y), length = d.x * d.x + d.y * d.y
                    let t = length == 0 ? 0 : max(0, min(1, ((to.x - a.x) * d.x + (to.y - a.y) * d.y) / length))
                    return hypot(to.x - a.x - t * d.x, to.y - a.y - t * d.y)
                }
                func piece(_ to: CGPoint) -> Int { spine.indices.dropLast().min { gap($0, to) < gap($1, to) } ?? 0 }
                let clicked = piece(point), stretch = arrow.bends.count { piece($0) < clicked }
                var bent = arrow
                bent.bends.insert(point, at: stretch)
                document.replace(bent)
                knot = stretch + 1
                return true
            }
        }
        let mark = hit(at: point)
        (editor.selection, editor.picked, knot) = (nil, mark?.id, nil)
        drag = mark.map { .movePicked(point, $0) }
        return mark != nil
    }

    /// what a press at `point` would do, as a cursor
    private func cursor(at point: CGPoint) -> NSCursor {
        if let arrow, knot(of: arrow, at: point) != nil { return .pointingHand }
        guard let grip = grip(at: point) ?? sized.flatMap({ self.grip(at: point, on: $0.rect) }) else {
            return hit(at: point) != nil ? Self.move : editor.tool == .text ? .iBeam : .crosshair
        }
        let position: NSCursor.FrameResizePosition
        switch (grip.x, grip.y) {
        case (0, 0): return Self.move
        case (-1, 0): position = .left
        case (1, 0): position = .right
        case (0, -1): position = .top
        case (0, _): position = .bottom
        case (-1, -1): position = .topLeft
        case (-1, _): position = .bottomLeft
        case (_, -1): position = .topRight
        default: position = .bottomRight
        }
        return .frameResize(position: position, directions: .all)
    }

    /// the cursor for the tool and what is under it, but the arrow over the bars; `location` is in the window
    private func point(at location: CGPoint) {
        let spot = convert(location, from: nil)
        guard let content = window?.contentView, typing?.field.frame.contains(spot) != true else { return }
        // the bars' frames have their origin at the content's top left
        let onBar = editor.bars.values.contains { $0.contains(CGPoint(x: location.x, y: content.bounds.height - location.y)) }
        (onBar ? NSCursor.arrow : cursor(at: base(spot))).set()
    }

    /// `point(at:)` where the pointer rests, for a change under it
    private func repoint() {
        guard let at = window?.mouseLocationOutsideOfEventStream, scroll.bounds.contains(scroll.convert(at, from: nil)) else { return }
        point(at: at)
    }

    override func cursorUpdate(with event: NSEvent) { point(at: event.locationInWindow) }

    private func track() {
        withObservationTracking {
            _ = (document.revision, editor.selection, editor.outline, editor.picked, editor.tool)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.track()
            }
        }
        refresh()
    }

    private func refresh() {
        let size = CGSize(width: document.outputSize.width / document.scale, height: document.outputSize.height / document.scale)
        if frame.size != size {
            setFrameSize(size)
            if isFitted { fit() }
        }
        if drawn.revision != document.revision || drawn.picked != editor.picked {
            needsDisplay = true
        } else {
            for rect in [drawn.selection, editor.selection].compactMap({ $0 }) { setNeedsDisplay(view(rect).insetBy(dx: -8 / zoom, dy: -8 / zoom)) }
        }
        drawn = (document.revision, editor.selection, editor.picked)
        if editor.tool != .picker { loupe.removeFromSuperview() }
        repoint()
        publish()
    }

    // MARK: - Geometry and zoom

    private var zoom: CGFloat { scroll.magnification }

    private func base(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * document.scale - document.origin.x, y: point.y * document.scale - document.origin.y)
    }

    private func base(_ event: NSEvent) -> CGPoint { base(convert(event.locationInWindow, from: nil)) }

    private func view(_ rect: CGRect) -> CGRect {
        let s = document.scale, o = document.origin
        return CGRect(x: (rect.minX + o.x) / s, y: (rect.minY + o.y) / s, width: rect.width / s, height: rect.height / s)
    }

    /// tells the editor the zoom and where the selection sits in the scroll view, for the bars over it
    private func publish() {
        let anchor = editor.selection.map { convert(view($0), to: scroll) }
        if editor.selectionAnchor != anchor { editor.selectionAnchor = anchor }
        if editor.zoom != zoom { editor.zoom = zoom }
    }

    @objc private func scrolled() {
        publish()
        if lens.superview != nil { magnify() }
        repoint()
    }
    @objc private func pinched() { isFitted = false }
    @objc private func resized() { if isFitted { fit() } }

    /// the whole capture in view, never enlarged
    func fit() {
        let insets = scroll.contentInsets
        let room = CGSize(
            width: scroll.contentSize.width - insets.left - insets.right, height: scroll.contentSize.height - insets.top - insets.bottom)
        guard frame.width > 0, frame.height > 0, room.width > 0, room.height > 0 else { return }
        scroll.magnification = max(scroll.minMagnification, min(room.width / frame.width, room.height / frame.height, 1))
        (scroll.contentView as? CaptureClipView)?.center()
        isFitted = true
        publish()
    }

    /// 1 is one capture pixel a screen pixel; about the middle of what is in view, or of the capture where all of it is
    func setZoom(_ zoom: CGFloat) {
        let clip = scroll.contentView, seen = clip.bounds
        let fits = (x: frame.width <= seen.width, y: frame.height <= seen.height)
        let about = CGPoint(x: fits.x ? bounds.midX : seen.midX, y: fits.y ? bounds.midY : seen.midY)
        scroll.setMagnification(min(max(zoom, scroll.minMagnification), scroll.maxMagnification), centeredAt: about)
        let now = clip.bounds
        clip.scroll(to: CGPoint(x: fits.x ? about.x - now.width / 2 : now.minX, y: fits.y ? about.y - now.height / 2 : now.minY))
        isFitted = false
        publish()
    }

    func zoomToSelection() {
        guard let selection = editor.selection else { return }
        scroll.magnify(toFit: view(selection).insetBy(dx: -12 / zoom, dy: -12 / zoom))
        isFitted = false
        publish()
    }

    // MARK: - Drawing

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let s = document.scale
        context.saveGState()
        context.scaleBy(x: 1 / s, y: 1 / s)
        context.interpolationQuality = zoom > 2 ? .none : .medium
        var shown: [CaptureMark]?
        if let draft {
            shown = document.marks
            if let index = shown?.firstIndex(where: { $0.id == draft.id }) { shown?[index] = draft } else { shown?.append(draft) }
        }
        if let ruler { shown = (shown ?? document.marks) + [mark(ruler)] }
        document.draw(
            in: context, dirty: CGRect(x: dirty.minX * s, y: dirty.minY * s, width: dirty.width * s, height: dirty.height * s), marks: shown,
            screen: window?.colorSpace?.cgColorSpace)
        context.restoreGState()

        let hair = 1 / zoom
        if let ruler, let end = ruler.end {
            let at = view(CGRect(origin: end ? ruler.to : ruler.from, size: .zero)).origin
            // the measured span's last capture pixel: its outer side is the end
            let reach = 12 * hair, thick = max(1 / s, hair), near = end ? -thick : 0
            context.setFillColor(NSColor.systemYellow.cgColor)
            context.fill(
                ruler.down
                    ? CGRect(x: at.x - reach, y: at.y + near, width: reach * 2, height: thick)
                    : CGRect(x: at.x + near, y: at.y - reach, width: thick, height: reach * 2))
        }
        func outline(_ rect: CGRect, dash: CGFloat, shape: [CGPoint] = []) {
            let path = CaptureMark.path(shape, in: rect) ?? CGPath(rect: rect, transform: nil)
            context.setLineWidth(hair * 1.5)
            context.setLineDash(phase: 0, lengths: [])
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
            context.addPath(path)
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [dash * hair, dash * hair])
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.85))
            context.addPath(path)
            context.strokePath()
        }
        if let arrow {
            let knots = arrow.knots
            // a straight arrow's middle is a knot not yet made
            let dots = knots.enumerated().map { ($0.offset, $0.element) } + (arrow.bends.isEmpty ? [(-1, middle(of: arrow))] : [])
            context.setLineWidth(hair * 1.5)
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.7))
            for (index, at) in dots {
                let radius = (index < 0 ? 3.5 : 4.5) * hair, spot = view(CGRect(origin: at, size: .zero)).origin
                context.setFillColor(index == knot ? NSColor.controlAccentColor.cgColor : CGColor(gray: 1, alpha: index < 0 ? 0.7 : 1))
                context.addEllipse(in: CGRect(x: spot.x - radius, y: spot.y - radius, width: radius * 2, height: radius * 2))
                context.drawPath(using: .fillStroke)
            }
        } else if let mark = drawnPick {
            outline(view(mark.bounds(unit: document.unit)).insetBy(dx: -2 * hair, dy: -2 * hair), dash: 2)
            if mark.kind.isArea {
                let box = view(mark.rect), side = 6 * hair
                context.setLineDash(phase: 0, lengths: [])
                context.setLineWidth(hair)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.setStrokeColor(CGColor(gray: 0, alpha: 0.7))
                for x in [box.minX, box.midX, box.maxX] {
                    for y in [box.minY, box.midY, box.maxY] where x != box.midX || y != box.midY {
                        context.addRect(CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side))
                    }
                }
                context.drawPath(using: .fillStroke)
            }
        }
        if let selection = editor.selection { outline(view(selection), dash: 5, shape: editor.outline) }
    }

    private func redraw(_ old: CaptureMark?, _ new: CaptureMark?) {
        guard old?.kind != .spotlight, new?.kind != .spotlight else { return needsDisplay = true }
        for mark in [old, new].compactMap({ $0 }) {
            // a measurement's label and a ruler's picked end reach past its bounds
            let past = mark.kind == .measure ? 14 / zoom + 12 * document.unit * CGFloat(mark.style.weight) / document.scale : 8 / zoom
            setNeedsDisplay(view(mark.bounds(unit: document.unit)).insetBy(dx: -past, dy: -past))
        }
    }

    // MARK: - Pointer

    /// `rect`'s least and greatest corners once the sides `x` and `y` name, as `Drag.stretch` has them, follow `point`
    private static func stretched(_ rect: CGRect, x: Int, y: Int, to point: CGPoint) -> (from: CGPoint, to: CGPoint) {
        let across = x == 0 ? [rect.minX, rect.maxX] : [x < 0 ? rect.maxX : rect.minX, point.x]
        let down = y == 0 ? [rect.minY, rect.maxY] : [y < 0 ? rect.maxY : rect.minY, point.y]
        return (CGPoint(x: min(across[0], across[1]), y: min(down[0], down[1])), CGPoint(x: max(across[0], across[1]), y: max(down[0], down[1])))
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint, square: Bool) -> CGRect {
        var size = CGSize(width: b.x - a.x, height: b.y - a.y)
        if square {
            let side = max(abs(size.width), abs(size.height))
            size = CGSize(width: size.width < 0 ? -side : side, height: size.height < 0 ? -side : side)
        }
        return CGRect(x: min(a.x, a.x + size.width), y: min(a.y, a.y + size.height), width: abs(size.width), height: abs(size.height))
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        window?.makeFirstResponder(self)
        if let ruler { return document.add(mark(ruler)) }
        let point = base(event)
        switch editor.tool {
        case .select:
            if let selection = editor.selection, let grip = grip(at: point) {
                switch (grip.x, grip.y) {
                case (0, 0): drag = .moveSelection(point, selection)
                case (0, _), (_, 0): drag = .stretch(selection, x: grip.x, y: grip.y)
                // a lasso's corner stretches it, as its sides do
                case _ where !editor.outline.isEmpty && editor.outline != CaptureSelect.ring: drag = .stretch(selection, x: grip.x, y: grip.y)
                // a corner is dragged from the one opposite it
                default:
                    (lasso, form) = (nil, editor.outline)
                    drag = .select(CGPoint(x: grip.x < 0 ? selection.maxX : selection.minX, y: grip.y < 0 ? selection.maxY : selection.minY))
                }
                return
            }
            if !grab(at: point, clicks: event.clickCount) {
                (lasso, form) = (editor.selects == .lasso ? [] : nil, editor.selects == .ellipse ? CaptureSelect.ring : [])
                drag = .select(point)
            }
        case .picker: editor.copyColor(at: point)
        case _ where grab(at: point, clicks: event.clickCount): break
        case .text: if document.frame.contains(point) { type(at: point) }
        case .counter where !document.frame.contains(point): break
        case .counter: document.add(CaptureMark(kind: .counter, from: point, to: point, style: editor.style))
        default: drag = .mark(point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = base(event), shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .select where lasso != nil:
            let frame = document.frame
            lasso?.append(CGPoint(x: min(max(point.x, frame.minX), frame.maxX), y: min(max(point.y, frame.minY), frame.maxY)))
            let points = lasso ?? [], across = points.map(\.x), down = points.map(\.y)
            let box = CGRect(x: across.min() ?? 0, y: down.min() ?? 0, width: (across.max() ?? 0) - (across.min() ?? 0), height: (down.max() ?? 0) - (down.min() ?? 0))
            guard box.width > 0, box.height > 0 else { return editor.selection = nil }
            editor.selection = box
            editor.outline = points.map { CGPoint(x: ($0.x - box.minX) / box.width, y: ($0.y - box.minY) / box.height) }
        case .select(let start):
            let box = Self.rect(start, point, square: shift)
            select(box)
            if editor.selection != nil, editor.outline != form { editor.outline = form }
            ghost.frame = convert(view(box), to: scroll)
            ghost.isHidden = document.frame.contains(box)
            ghost.needsDisplay = true
            if ghost.superview == nil { scroll.addSubview(ghost) }
        case .stretch(let original, let x, let y):
            let (from, to) = Self.stretched(original, x: x, y: y, to: point)
            select(CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y))
        case .moveSelection(let start, let original):
            let frame = document.frame
            editor.selection = original.offsetBy(
                dx: min(max(point.x - start.x, frame.minX - original.minX), frame.maxX - original.maxX).rounded(),
                dy: min(max(point.y - start.y, frame.minY - original.minY), frame.maxY - original.maxY).rounded())
        case .movePicked(let start, let mark):
            let moved = mark.moved(by: CGSize(width: point.x - start.x, height: point.y - start.y))
            redraw(draft ?? mark, moved)
            draft = moved
        case .resize(let mark, let x, let y):
            var sized = mark
            (sized.from, sized.to) = Self.stretched(mark.rect, x: x, y: y, to: point)
            redraw(draft ?? mark, sized)
            draft = sized
        case .knot(let index, let mark):
            var bent = mark
            if index < 0 {
                bent.bends = [point]
                knot = 1
            } else {
                var knots = bent.knots
                knots[index] = point
                bent.knots = knots
            }
            redraw(draft ?? mark, bent)
            draft = bent
        case .mark(let start):
            guard let kind = editor.kind else { return }
            var mark = draft ?? CaptureMark(kind: kind, from: start, to: point, style: editor.style)
            let old = draft
            if case .pen(let points) = mark.kind {
                (mark.kind, mark.to) = (.pen(points + [point]), point)
            } else if case .marker(let points) = mark.kind {
                (mark.kind, mark.to) = (.marker(points + [point]), point)
            } else if kind.isArea {
                let rect = Self.rect(start, point, square: shift)
                (mark.from, mark.to) = (rect.origin, CGPoint(x: rect.maxX, y: rect.maxY))
            } else if shift {
                // lines snap to the nearest 45°
                let angle = (atan2(point.y - start.y, point.x - start.x) / (.pi / 4)).rounded() * .pi / 4
                let length = hypot(point.x - start.x, point.y - start.y)
                mark.to = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            } else {
                mark.to = point
            }
            draft = mark
            redraw(old, mark)
        case nil: break
        }
    }

    /// selects what of `box` is on the capture
    private func select(_ box: CGRect) {
        let kept = box.intersection(document.frame)
        editor.selection = kept.isNull ? nil : kept
    }

    override func mouseUp(with event: NSEvent) {
        defer { (drag, draft) = (nil, nil) }
        ghost.removeFromSuperview()
        switch drag {
        case .select, .stretch:
            if let selection = editor.selection, selection.width < 3 || selection.height < 3 { editor.selection = nil }
            editor.selection = editor.selection?.integral
        case .movePicked(_, let mark), .knot(_, let mark), .resize(let mark, _, _):
            if let draft, draft != mark { document.replace(draft) }
        case .mark(let start):
            // a click without a drag leaves no speck behind
            guard let draft else { return }
            var extent = draft.rect
            switch draft.kind {
            case .pen(let points), .marker(let points): extent = points.reduce(CGRect(origin: start, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            default: break
            }
            if max(extent.width, extent.height) > document.unit * 2 { document.add(draft) } else { redraw(draft, nil) }
        default: break
        }
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = event.locationInWindow
        self.point(at: event.locationInWindow)
        let point = base(event)
        // a ruler with an end picked stays until the pointer leaves the spot
        if let holding, ruler.map({ $0.end == nil || hypot(point.x - $0.at.x, point.y - $0.at.y) > Self.reach * document.scale / zoom }) ?? true {
            ruler = fitted(at: point, down: holding == 19)
        }
        guard editor.tool == .picker else { return }
        guard document.frame.contains(point), let hex = document.hex(at: point) else { return loupe.removeFromSuperview() }
        loupe.show(document.source, at: point, label: hex, beside: scroll.convert(event.locationInWindow, from: nil), in: scroll)
    }

    override func mouseExited(with event: NSEvent) { loupe.removeFromSuperview() }

    // MARK: - Arrow knots

    /// the picked mark as drawn, when it is an arrow
    private var arrow: CaptureMark? {
        guard let mark = drawnPick, mark.kind == .arrow else { return nil }
        return mark
    }

    private func middle(of arrow: CaptureMark) -> CGPoint { CGPoint(x: (arrow.from.x + arrow.to.x) / 2, y: (arrow.from.y + arrow.to.y) / 2) }

    /// the knot of `arrow` under `point`; -1 is the middle of one with no bends
    private func knot(of arrow: CaptureMark, at point: CGPoint) -> Int? {
        let reach = 7 * document.scale / zoom, knots = arrow.knots
        func gap(_ knot: CGPoint) -> CGFloat { hypot(knot.x - point.x, knot.y - point.y) }
        if let index = knots.indices.min(by: { gap(knots[$0]) < gap(knots[$1]) }), gap(knots[index]) <= reach { return index }
        return arrow.bends.isEmpty && gap(middle(of: arrow)) <= reach ? -1 : nil
    }

    /// drops a knot from the picked arrow, the next one in becoming an end where it was one; never the last bend's ends
    private func removeKnot(_ index: Int?) -> Bool {
        guard let arrow, let index, arrow.knots.indices.contains(index), !arrow.bends.isEmpty else { return false }
        var cut = arrow, knots = arrow.knots
        knots.remove(at: index)
        cut.knots = knots
        document.replace(cut)
        knot = nil
        return true
    }

    private func item(_ title: String, isOn: Bool = false, isEnabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: isEnabled ? #selector(chose(_:)) : nil, keyEquivalent: "")
        (item.target, item.representedObject, item.state) = (self, run, isOn ? .on : .off)
        return item
    }

    @objc private func chose(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }

    /// what a right click on an arrow offers: an end's head, the line's kind, and a knot's removal
    func menu(forArrowAt point: CGPoint) -> NSMenu? {
        if arrow.flatMap({ knot(of: $0, at: point) }) == nil, let hit = hit(at: point), hit.kind == .arrow, hit.id != editor.picked {
            (editor.selection, editor.picked, knot) = (nil, hit.id, nil)
        }
        guard let arrow else { return nil }
        var index = knot(of: arrow, at: point)
        // a head is bigger than its knot
        let head = document.unit * 7 * CGFloat(arrow.style.weight)
        if index == nil, hypot(arrow.to.x - point.x, arrow.to.y - point.y) <= head { index = arrow.knots.count - 1 }
        if index == nil, arrow.style.tail != .none, hypot(arrow.from.x - point.x, arrow.from.y - point.y) <= head { index = 0 }
        guard index != nil || arrow.contains(point, unit: document.unit) else { return nil }
        knot = index.flatMap { $0 < 0 ? nil : $0 }
        needsDisplay = true
        let menu = NSMenu(), style = arrow.style
        if let index, index == 0 || index == arrow.knots.count - 1 {
            for shape in CaptureStyle.Head.allCases {
                menu.addItem(item(shape.rawValue, isOn: (index == 0 ? style.tail : style.head) == shape) { [editor] in
                    if index == 0 { editor.style.tail = shape } else { editor.style.head = shape }
                })
            }
        } else {
            for dash in CaptureStyle.Dash.allCases { menu.addItem(item(dash.rawValue, isOn: style.dash == dash) { [editor] in editor.style.dash = dash }) }
        }
        if let index, index >= 0 {
            menu.addItem(.separator())
            menu.addItem(item("Delete Point", isEnabled: !arrow.bends.isEmpty) { [weak self] in _ = self?.removeKnot(index) })
        }
        return menu
    }

    /// a right click on a spotlight's rectangle offers its corners
    func menu(forSpotlightAt point: CGPoint) -> NSMenu? {
        // the picked spotlight answers for itself where another mark lies over it
        let held = editor.pickedMark.flatMap { $0.kind == .spotlight && $0.rect.contains(point) ? $0 : nil }
        guard let hit = held ?? hit(at: point), hit.kind == .spotlight, !hit.style.round else { return nil }
        (editor.selection, editor.picked) = (nil, hit.id)
        let menu = NSMenu()
        for (title, corner) in [("Square Corners", 0.0), ("Small Corners", 2), ("Medium Corners", 6), ("Large Corners", 14)] {
            menu.addItem(item(title, isOn: hit.style.corner == corner) { [editor] in editor.style.corner = corner })
        }
        return menu
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(forArrowAt: base(event)) ?? menu(forSpotlightAt: base(event)) else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: - Ruler

    /// view points the pointer may stray and still be at the same spot
    private static let reach: CGFloat = 6

    private func mark(_ ruler: CaptureRuler) -> CaptureMark {
        CaptureMark(kind: .measure, from: ruler.from, to: ruler.to, style: editor.style(of: .measure))
    }

    private func fitted(at point: CGPoint, down: Bool) -> CaptureRuler? {
        CaptureRuler(at: point, down: down, edges: document.edges(through: point, down: down))
    }

    /// a lens over the ruler's picked end, brought into view
    private func magnify() {
        guard let ruler, let end = ruler.end, UserDefaults.standard.object(forKey: CaptureEditor.rulerZoomsKey) as? Bool ?? true else {
            return lens.removeFromSuperview()
        }
        let at = end ? ruler.to : ruler.from, spot = view(CGRect(origin: at, size: .zero)).origin
        if !visibleRect.contains(spot) {
            let seen = scroll.contentView.bounds
            scroll.contentView.scroll(to: CGPoint(x: spot.x - seen.width / 2, y: spot.y - seen.height / 2))
        }
        let style = editor.style(of: .measure)
        lens.show(
            document.source, end: at, down: ruler.down, high: end, color: style.color.cgColor,
            width: document.unit * CGFloat(style.weight), over: convert(spot, to: scroll), in: scroll)
    }

    private var pointed: CGPoint? {
        (pointer ?? window?.mouseLocationOutsideOfEventStream).map { base(convert($0, from: nil)) }
    }

    @objc private func letGo() {
        if let ruler { lapsed = (ruler, ProcessInfo.processInfo.systemUptime) }
        (ruler, holding) = (nil, nil)
    }

    /// keys while 1 or 2 is down: ⇧ arrow picks an end or leaves the other, an arrow jumps it an edge, ⌥ arrow a pixel, Esc fits afresh
    private func rule(_ event: NSEvent) {
        let down = holding == 19, forward: Bool
        switch event.keyCode {
        case 53:
            lapsed = nil
            return ruler = pointed.flatMap { fitted(at: $0, down: down) }
        case down ? 126 : 123: forward = false
        case down ? 125 : 124: forward = true
        default: return
        }
        guard !event.modifierFlags.contains(.shift) else {
            // from one end, the way to the other is through neither
            ruler?.end = ruler?.end == !forward ? nil : forward
            return
        }
        repeats = event.isARepeat ? repeats + 1 : 0
        let fine = event.modifierFlags.contains(.option), count = min(1 + repeats / 8, fine ? 16 : 4)
        ruler?.move(forward ? count : -count, fine: fine)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == holding { letGo() } else { super.keyUp(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        let other = holding != nil && event.keyCode != holding && (event.keyCode == 18 || event.keyCode == 19)
        if holding != nil, !other { return rule(event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty, event.keyCode == 18 || event.keyCode == 19, let point = pointed {
            holding = event.keyCode
            let down = event.keyCode == 19
            if let lapsed, lapsed.ruler.down == down, ProcessInfo.processInfo.systemUptime - lapsed.at < 1,
                hypot(point.x - lapsed.ruler.at.x, point.y - lapsed.ruler.at.y) <= Self.reach * document.scale / zoom
            {
                ruler = lapsed.ruler
            } else {
                ruler = fitted(at: point, down: down)
            }
            return
        }
        // ⌥ digit is an ink: 1 and 2 alone hold a ruler
        if let key = event.charactersIgnoringModifiers?.first, key.isNumber {
            if flags != .option || !editor.press(key) { super.keyDown(with: event) }
            return
        }
        guard flags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: editor.escape()
        case 36, 76: editor.cropToSelection()
        case 51, 117: if !removeKnot(knot) { editor.delete() }
        case 48:
            if let window { editor.copyColor(at: base(convert(window.mouseLocationOutsideOfEventStream, from: nil))) }
        case 123: editor.nudge(CGSize(width: -step, height: 0))
        case 124: editor.nudge(CGSize(width: step, height: 0))
        case 126: editor.nudge(CGSize(width: 0, height: -step))
        case 125: editor.nudge(CGSize(width: 0, height: step))
        default:
            guard let key = event.charactersIgnoringModifiers?.lowercased().first,
                editor.press(key, shift: event.modifierFlags.contains(.shift))
            else { return super.keyDown(with: event) }
        }
    }

    /// zoom and selection-resize keys; the menu bar's own ⌘+ and ⌘0 never see them here
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard window?.firstResponder === self, flags.subtracting(.shift) == .command else { return super.performKeyEquivalent(with: event) }
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: editor.resize(CGSize(width: -step, height: 0))
        case 124: editor.resize(CGSize(width: step, height: 0))
        case 126: editor.resize(CGSize(width: 0, height: -step))
        case 125: editor.resize(CGSize(width: 0, height: step))
        default:
            switch event.charactersIgnoringModifiers {
            case "=", "+": setZoom(zoom * 1.5)
            case "-", "_": setZoom(zoom / 1.5)
            case "0": setZoom(1)
            case "1": fit()
            case "2": zoomToSelection()
            default: return super.performKeyEquivalent(with: event)
            }
        }
        return true
    }

    // MARK: - Text

    private func type(at point: CGPoint) {
        let field = NSTextField(string: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = editor.style.font(size: document.unit * 8 * editor.style.weight / document.scale)
        field.textColor = NSColor(cgColor: editor.style.color.cgColor)
        field.delegate = self
        field.sizeToFit()
        let origin = view(CGRect(origin: point, size: .zero)).origin
        field.frame = CGRect(x: origin.x - 2, y: origin.y, width: 80, height: field.frame.height)
        addSubview(field)
        typing = (point, field)
        editor.isTyping = true
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = typing?.field else { return }
        let origin = field.frame.origin
        field.sizeToFit()
        field.frame = CGRect(origin: origin, size: CGSize(width: field.frame.width + 24, height: field.frame.height))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(cancelOperation(_:)) { typing?.field.stringValue = "" }
        guard command == #selector(insertNewline(_:)) || command == #selector(cancelOperation(_:)) else { return false }
        commitText()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { commitText() }

    /// turns what is typed into a mark; nothing typed leaves nothing
    func commitText() {
        guard let typing else { return }
        self.typing = nil
        editor.isTyping = false
        let text = typing.field.stringValue.trimmingCharacters(in: .whitespaces)
        typing.field.removeFromSuperview()
        if !text.isEmpty {
            document.add(CaptureMark(kind: .text(text), from: typing.at, to: typing.at, style: editor.style))
        }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }
}
