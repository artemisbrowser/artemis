// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit
import SwiftUI

/// the bar's Drag button: pressing and pulling it carries the capture out as a card under the pointer
struct CaptureDragHandle: NSViewRepresentable {
    let editor: CaptureEditor

    func makeNSView(context: Context) -> CaptureDragSource { CaptureDragSource(editor: editor) }
    func updateNSView(_ view: CaptureDragSource, context: Context) {}
}

final class CaptureDragSource: NSView, NSDraggingSource {
    private let editor: CaptureEditor
    private var down: NSEvent?
    private var card: CaptureDragCard?
    /// the export this press wrote, once it is on disk
    private var ready: (image: CGImage, light: CGImage, file: URL)?

    init(editor: CaptureEditor) {
        self.editor = editor
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// a press that never became a drag takes its file with it
    override func mouseUp(with event: NSEvent) {
        down = nil
        ready.map { try? FileManager.default.removeItem(at: $0.file.deletingLastPathComponent()) }
        ready = nil
    }

    /// a real file is what every app takes, so the press writes one; once dragged it outlives the editor for places that read it late
    override func mouseDown(with event: NSEvent) {
        (down, ready) = (event, nil)
        guard !editor.isTyping, !editor.asksBeforeDrag else { return }
        Task { await CaptureEditor.sweep() }
        let folder = CaptureEditor.exports().appending(path: UUID().uuidString), file = folder.appending(path: editor.exportName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if editor.isTemporary { CaptureEditor.lent.insert(folder) }
        Task {
            guard let image = await editor.document.rendered() else { return }
            async let light = CaptureDragCard.light(image)
            guard (try? await editor.lend(to: file)) != nil else { return }
            let drawn = await light
            if down === event { ready = (image, drawn, file) } else { try? FileManager.default.removeItem(at: folder) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, card == nil, hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 3
        else { return }
        if !editor.isTyping, editor.asksBeforeDrag {
            self.down = nil
            return editor.askBeforeDrag()
        }
        guard let ready else { return }
        (self.down, self.ready) = (nil, nil)
        let item = NSDraggingItem(pasteboardWriter: ready.file as NSURL)
        item.setDraggingFrame(CGRect(origin: convert(event.locationInWindow, from: nil), size: CGSize(width: 1, height: 1)), contents: nil)
        card = CaptureDragCard(image: ready.image, light: ready.light, from: editor.canvas)
        let session = beginDraggingSession(with: [item], event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        session.draggingFormation = .none
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        card?.end(dropped: !operation.isEmpty)
        card = nil
    }
}

/// the capture lifted out of the editor as a small card hanging from the pointer, the editor's window faded out behind it.
/// A drop that lands closes the editor; any other release sets the card back down where it was lifted from
final class CaptureDragCard: NSObject {
    private let editor: NSWindow
    /// the editor's bars, and its own showing of the capture, which the card stands in for
    private let bars: NSView?, room: NSView?
    private let overlay: NSWindow
    private let card = CALayer()
    private let face = CALayer()
    /// over a light face, the part of the capture that showed in the editor, whole: what the card is while it is still there
    private let sharp = CALayer()
    /// the editor's blurred backing, standing in for its window and shrinking with the card
    private let pane = NSVisualEffectView()
    private var link: CADisplayLink?
    /// where the capture shows in the editor, in screen points, and the part of it that shows there, in unit layer space
    private let home: CGRect, crop: CGRect
    private let small: CGSize
    /// 0 the capture in its window, 1 the card in hand
    private var lift = 0.0, liftSpeed = 0.0, target = 1.0
    /// radians off hanging straight down, counter-clockwise
    private var swing = 0.0, swingSpeed = 0.0
    private var pointer = NSEvent.mouseLocation, speed = CGVector.zero, pull = CGVector.zero
    private var last = CACurrentMediaTime()
    /// seconds since a drop landed
    private var gone: Double?

    /// `image` no more than 2880 px a side: what a card of over 16 MP is drawn from
    @concurrent static func light(_ image: CGImage) async -> CGImage {
        let width = min(image.width, 2880), height = min(image.height, 2880), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let alpha = CGImageAlphaInfo.premultipliedLast.rawValue
        guard image.width * image.height > 16_000_000,
            let whole = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: alpha),
            let memory = whole.data
        else { return image }
        nonisolated(unsafe) let rows = memory
        // eight bands at once, each drawn into its own rows of the one bitmap, the first at the image's head
        DispatchQueue.concurrentPerform(iterations: 8) { band in
            let top = height * band / 8, tall = height * (band + 1) / 8 - top, from = image.height * band / 8
            guard let part = image.cropping(to: CGRect(x: 0, y: from, width: image.width, height: image.height * (band + 1) / 8 - from)),
                let context = CGContext(
                    data: rows + top * width * 4, width: width, height: tall, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: alpha)
            else { return }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: tall))
        }
        return whole.makeImage() ?? image
    }

    init(image: CGImage, light: CGImage, from canvas: NSView) {
        editor = canvas.window ?? NSWindow()
        (bars, room) = (editor.contentView?.subviews.first, canvas.enclosingScrollView)
        // a capture smaller than its room is centred in a clip that reaches past it
        let whole = canvas.bounds, shown = canvas.visibleRect.intersection(whole)
        home = editor.convertToScreen(canvas.convert(shown, to: nil))
        crop = CGRect(
            x: (shown.minX - whole.minX) / max(whole.width, 1), y: (whole.maxY - shown.maxY) / max(whole.height, 1),
            width: shown.width / max(whole.width, 1), height: shown.height / max(whole.height, 1))
        let fit = min(190 / CGFloat(image.width), 140 / CGFloat(image.height))
        small = CGSize(width: max(CGFloat(image.width) * fit, 56), height: max(CGFloat(image.height) * fit, 56))
        overlay = NSWindow(contentRect: editor.screen?.frame ?? editor.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true
        overlay.animationBehavior = .none
        overlay.isReleasedWhenClosed = false
        overlay.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)))
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: overlay.frame)
        view.wantsLayer = true
        overlay.contentView = view
        card.anchorPoint = CGPoint(x: 0.5, y: 1)
        card.shadowRadius = 22
        card.shadowOffset = CGSize(width: 0, height: -8)
        face.contents = light
        // `crop` is measured from the capture's foot, an image's rows from its head
        let wide = CGFloat(image.width), tall = CGFloat(image.height)
        if light !== image, crop.width * wide * crop.height * tall <= 16_000_000 {
            sharp.contents = image.cropping(to: CGRect(x: crop.minX * wide, y: (1 - crop.maxY) * tall, width: crop.width * wide, height: crop.height * tall))
            face.addSublayer(sharp)
        }
        face.contentsGravity = .resize
        face.masksToBounds = true
        face.cornerCurve = .continuous
        face.borderColor = CGColor(gray: 1, alpha: 0.3)
        card.addSublayer(face)
        pane.material = .hudWindow
        pane.blendingMode = .behindWindow
        pane.state = .active
        pane.appearance = NSAppearance(named: .darkAqua)
        let corner = NSImage(size: CGSize(width: 33, height: 33), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16).fill()
            return true
        }
        corner.capInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        pane.maskImage = corner
        view.addSubview(pane)
        let top = CALayer()
        top.zPosition = 1
        top.addSublayer(card)
        view.layer?.addSublayer(top)
        place()
        overlay.orderFrontRegardless()
        editor.ignoresMouseEvents = true
        room?.isHidden = true
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func end(dropped: Bool) {
        if dropped { gone = 0 } else { target = 0 }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime(), step = min(max(now - last, 1.0 / 240), 1.0 / 30)
        last = now
        let at = NSEvent.mouseLocation, blend = 1 - exp(-step / 0.025)
        let moved = CGVector(dx: (at.x - pointer.x) / step, dy: (at.y - pointer.y) / step)
        let fresh = CGVector(dx: speed.dx + (moved.dx - speed.dx) * blend, dy: speed.dy + (moved.dy - speed.dy) * blend)
        var tug = CGVector(dx: (fresh.dx - speed.dx) / step, dy: (fresh.dy - speed.dy) / step)
        let size = hypot(tug.dx, tug.dy)
        if size > 25000 { tug = CGVector(dx: tug.dx * 25000 / size, dy: tug.dy * 25000 / size) }
        pull = CGVector(dx: pull.dx + (tug.dx - pull.dx) * blend, dy: pull.dy + (tug.dy - pull.dy) * blend)
        (pointer, speed) = (at, fresh)

        // a damped pendulum of the card's length, its pin carried by the pointer
        let rate = 2 * Double.pi * 1.15, length = Double(small.height) * 0.67 + 30
        let turn = -rate * rate * sin(swing) - 0.12 * (pull.dx * cos(swing) + pull.dy * sin(swing)) / length - 2 * 0.5 * rate * swingSpeed
        swingSpeed += turn * step
        swing += swingSpeed * step
        if abs(swing) > 0.3 { (swing, swingSpeed) = (swing < 0 ? -0.3 : 0.3, 0) }

        // a spring: a little past the hand on the way out, and no further than its place on the way back
        let stiff = target == 1 ? 210.0 : 260.0, damp = target == 1 ? 0.78 : 1.0
        liftSpeed += (stiff * (target - lift) - 2 * damp * stiff.squareRoot() * liftSpeed) * step
        lift = max(lift + liftSpeed * step, 0)
        if let gone { self.gone = gone + step }
        if (gone ?? 0) > 0.22 || (target == 0 && lift < 0.004 && abs(liftSpeed) < 0.05) { return close() }
        place()
    }

    private func place() {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }), screen.frame != overlay.frame, lift > 0.9 {
            overlay.setFrame(screen.frame, display: false)
        }
        // the first `swap` of the way is the bars' alone: the card and the pane leave after it and are home before it, together
        let swap = 0.12, raw = max((lift - swap) / (1 - swap), 0), mix = CGFloat(raw < 1 ? raw * raw * (2 - raw) : raw)
        let origin = overlay.frame.origin, held = min(mix, 1), left = gone.map { CGFloat(max(1 - $0 / 0.22, 0)) } ?? 1
        func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * mix }
        let size = CGSize(width: max(between(home.width, small.width), 1), height: max(between(home.height, small.height), 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.bounds = CGRect(origin: .zero, size: size)
        card.position = CGPoint(x: between(home.midX, pointer.x) - origin.x, y: between(home.maxY, pointer.y - 12) - origin.y)
        let scale = 0.6 + 0.4 * left
        card.transform = CATransform3DScale(CATransform3DMakeRotation(swing * min(max((mix - 0.8) / 0.2, 0), 1), 0, 0, 1), scale, scale, 1)
        card.opacity = Float(left)
        card.shadowOpacity = Float(0.4 * held)
        face.frame = card.bounds
        face.contentsRect = CGRect(
            x: crop.minX * (1 - held), y: crop.minY * (1 - held), width: crop.width + (1 - crop.width) * held, height: crop.height + (1 - crop.height) * held)
        let part = face.contentsRect
        if sharp.superlayer != nil, !part.isEmpty {
            sharp.frame = CGRect(
                x: (crop.minX - part.minX) / part.width * size.width, y: (crop.minY - part.minY) / part.height * size.height,
                width: crop.width / part.width * size.width, height: crop.height / part.height * size.height)
            sharp.opacity = Float(1 - min(held / 0.3, 1))
        }
        face.cornerRadius = 12 * held
        face.borderWidth = 0.5 * held
        card.shadowPath = CGPath(roundedRect: card.bounds, cornerWidth: face.cornerRadius, cornerHeight: face.cornerRadius, transform: nil)
        CATransaction.commit()
        // the pane stands in for the window once its bars are out, and is under the card by 0.8, where it can go unseen.
        // A blurred view at part alpha draws black: it is whole or hidden
        let near = min(mix / 0.8, 1), window = editor.frame.offsetBy(dx: -origin.x, dy: -origin.y)
        let under = CGRect(x: card.position.x - size.width / 2, y: card.position.y - size.height, width: size.width, height: size.height).insetBy(dx: 3, dy: 3)
        pane.frame = CGRect(
            x: window.minX + (under.minX - window.minX) * near, y: window.minY + (under.minY - window.minY) * near,
            width: max(window.width + (under.width - window.width) * near, 34), height: max(window.height + (under.height - window.height) * near, 34))
        let stands = lift >= swap && gone == nil
        pane.isHidden = !stands || near >= 1
        bars?.alphaValue = max(1 - lift / swap, 0)
        editor.alphaValue = stands || gone != nil ? 0 : 1
    }

    private func close() {
        link?.invalidate()
        link = nil
        // a drop that landed is an export: the editor closes, its capture kept
        if gone != nil { editor.close() }
        editor.alphaValue = 1
        editor.ignoresMouseEvents = false
        bars?.alphaValue = 1
        room?.isHidden = false
        overlay.close()
    }
}
