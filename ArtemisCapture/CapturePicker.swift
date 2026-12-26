// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit
import SwiftUI

/// starting a capture, and what happens to one once taken
@MainActor
enum PageCaptureFlow {
    /// puts the picker over `tab`'s page; a second call while one is up dismisses it
    static func pick(on tab: CapturePage) {
        let page = tab.webView
        if let showing = page.subviews.lazy.compactMap({ $0 as? CapturePicker }).first { return showing.finish(nil) }
        guard !page.bounds.isEmpty, let window = page.window else { return }
        let picker = CapturePicker(tab: tab)
        picker.frame = page.bounds
        picker.autoresizingMask = [.width, .height]
        page.addSubview(picker)
        window.makeFirstResponder(picker)
    }

    /// captures `area`, copies it, files it in the Library and opens it in the editor; a private
    /// page's capture stays out of the Library and forgets where it came from
    @discardableResult
    static func take(_ area: CaptureArea, of tab: CapturePage) async -> CaptureEditor? {
        guard let image = await tab.capture(area) else {
            NSSound.beep()
            return nil
        }
        let isPrivate = tab.isPrivate
        let file = CaptureLibrary.freshFile(
            named: tab.displayTitle, in: isPrivate ? FileManager.default.temporaryDirectory : CaptureLibrary.folder)
        let source = isPrivate ? nil : tab.url
        // a page longer than the pixel cap came back at less than the screen's scale
        let screen = tab.webView.window?.backingScaleFactor ?? 2
        var across = tab.webView.bounds.width
        if case .rect(let chosen) = area { across = chosen.integral.width }
        let scale = max(1, min(screen, CGFloat(image.width) / max(1, across)))
        // the default export is the plain PNG at `scale`
        async let matched = CaptureDocument.matched(image, to: (NSApp.keyWindow?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace)
        guard let data = await CaptureExport().data(for: image, scale: scale)?.data else {
            NotificationCenter.default.post(name: CaptureLibrary.released, object: file)
            NSSound.beep()
            return nil
        }
        // a redacting preset covers the text before anything reaches the disk or the clipboard; a private page's capture never reaches the disk
        let redacting = CapturePreset.standing?.redacts == true
        if !redacting {
            if !isPrivate {
                do {
                    try await CaptureLibrary.write(data, to: file, source: source)
                } catch {
                    NotificationCenter.default.post(name: CaptureLibrary.released, object: file)
                    if let window = tab.webView.window { window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil) }
                    return nil
                }
            }
            CaptureLibrary.copy(data)
        }
        Task { await CaptureEditor.sweep() }
        let shown = await matched
        let editor = CaptureEditor(image: image, scale: scale, file: file, source: source, isTemporary: isPrivate, copied: !redacting, written: !redacting)
        editor.document.matched = shown
        if let preset = CapturePreset.standing {
            await editor.apply(preset)
            await editor.copyImage()
            await editor.flush()
        }
        return editor
    }
}

/// the capture overlay over a page: hovering outlines the element under the pointer and a click
/// takes it, a drag takes a region, and its bar takes the visible area or the whole page
@MainActor
final class CapturePicker: NSView {
    private let tab: CapturePage
    private let dim = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let sizeLabel = CATextLayer()
    private var bar: NSView?
    private var probe: Task<Void, Never>?
    private var pointer: CGPoint?
    /// how many ancestors above the element under the pointer are outlined
    private var levels = 0
    private var dragStart: CGPoint?
    let loupe = CaptureLoupe()
    /// the page as it was when the drag began, for the loupe
    private(set) var still: CGImage?
    private(set) var hovered: CGRect?
    private(set) var dragged: CGRect?

    init(tab: CapturePage) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(gray: 0, alpha: 0.32)
        outline.fillColor = nil
        outline.strokeColor = NSColor.controlAccentColor.cgColor
        outline.lineWidth = 2
        sizeLabel.fontSize = 11
        sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.alignmentMode = .center
        sizeLabel.backgroundColor = CGColor(gray: 0, alpha: 0.7)
        sizeLabel.cornerRadius = 9
        sizeLabel.isHidden = true
        [dim, outline, sizeLabel].forEach { layer?.addSublayer($0) }
        let hosted = NSHostingView(
            rootView: CapturePickerBar(take: { [weak self] in self?.finish($0) }, cancel: { [weak self] in self?.finish(nil) }))
        hosted.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosted)
        NSLayoutConstraint.activate([
            hosted.centerXAnchor.constraint(equalTo: centerXAnchor),
            hosted.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
        bar = hosted
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    /// the page gets nothing while the picker is up; only the bar's buttons take their own clicks
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let bar, let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: bar) ? hit : self
    }

    override func layout() {
        super.layout()
        dim.frame = bounds
        outline.frame = bounds
        sizeLabel.contentsScale = window?.backingScaleFactor ?? 2
        show(dragged ?? hovered, animated: false)
    }

    /// removes the picker, then takes `area` if there is one
    func finish(_ area: CaptureArea?) {
        probe?.cancel()
        if window?.firstResponder === self { window?.makeFirstResponder(tab.webView) }
        removeFromSuperview()
        guard let area else { return }
        Task { [tab] in await PageCaptureFlow.take(area, of: tab) }
    }

    private func show(_ selection: CGRect?, animated: Bool) {
        let whole = CGMutablePath(rect: bounds, transform: nil)
        let hole = selection.map { CGPath(roundedRect: $0, cornerWidth: 3, cornerHeight: 3, transform: nil) }
        if let hole { whole.addPath(hole) }
        for (layer, path) in [(dim, whole as CGPath), (outline, hole ?? CGPath(rect: .zero, transform: nil))] {
            if animated, !Motion.reduceMotion, let from = layer.presentation()?.path ?? layer.path {
                let move = CASpringAnimation(perceptualDuration: Motion.hoverSpring.duration, bounce: Motion.hoverSpring.bounce)
                move.keyPath = "path"
                move.fromValue = from
                move.toValue = path
                layer.add(move, forKey: "path")
            } else {
                layer.removeAnimation(forKey: "path")
            }
            layer.path = path
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sizeLabel.isHidden = selection == nil
        if let selection {
            let text = "\(Int(selection.width)) × \(Int(selection.height))"
            let width = (text as NSString).size(withAttributes: [.font: sizeLabel.font as! NSFont]).width + 16
            let below = selection.maxY + 26 < bounds.maxY - 70
            sizeLabel.string = text
            sizeLabel.frame = CGRect(
                x: min(max(selection.midX - width / 2, 6), bounds.maxX - width - 6),
                y: below ? selection.maxY + 8 : max(selection.minY - 26, 6), width: width, height: 18)
        }
        CATransaction.commit()
    }

    private func outlineElement() {
        probe?.cancel()
        guard let pointer else { return }
        probe = Task { [tab, levels] in
            let found = await tab.elementRect(at: pointer, levels: levels)
            guard !Task.isCancelled, dragged == nil, found != hovered else { return }
            hovered = found
            show(found, animated: true)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        levels = 0
        outlineElement()
    }

    /// the page still scrolls under the picker
    override func scrollWheel(with event: NSEvent) {
        tab.webView.scrollWheel(with: event)
        outlineElement()
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        Task { [tab] in still = await tab.capture(.visible) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let now = convert(event.locationInWindow, from: nil)
        guard dragged != nil || hypot(now.x - dragStart.x, now.y - dragStart.y) > 4 else { return }
        probe?.cancel()
        dragged = CGRect(
            x: min(dragStart.x, now.x), y: min(dragStart.y, now.y), width: abs(now.x - dragStart.x),
            height: abs(now.y - dragStart.y)
        ).intersection(bounds)
        show(dragged, animated: false)
        guard let still, bounds.width > 0 else { return }
        let scale = CGFloat(still.width) / bounds.width
        loupe.show(still, at: CGPoint(x: now.x * scale, y: now.y * scale), label: "\(Int(now.x)), \(Int(now.y))", beside: now, in: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        still = nil
        loupe.removeFromSuperview()
        if let dragged, dragged.width >= 4, dragged.height >= 4 { return finish(.rect(dragged)) }
        dragged = nil
        if let hovered { finish(.rect(hovered)) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish(nil)
        case 36, 76: if let hovered { finish(.rect(hovered)) }
        case 126:
            levels += 1
            outlineElement()
        case 125:
            levels = max(0, levels - 1)
            outlineElement()
        default:
            switch event.charactersIgnoringModifiers {
            case "v": finish(.visible)
            case "f": finish(.fullPage)
            default: super.keyDown(with: event)
            }
        }
    }
}

private struct CapturePickerBar: View {
    let take: (CaptureArea) -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text("Click an element or drag an area")
                .font(.system(size: 12, weight: .medium))
                .padding(.leading, 12)
                .padding(.trailing, 6)
            Capture.host.design.infoButton("↑ widens the outline to the enclosing element and ↓ narrows it. Return takes it; the page still scrolls.")
            choice("Visible Area", "macwindow", key: "V") { take(.visible) }
            choice("Full Page", "arrow.up.and.down.text.horizontal", key: "F") { take(.fullPage) }
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tooltip("Cancel", keys: ["esc"])
        }
        .padding(5)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
    }

    private func choice(_ title: String, _ symbol: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(.primary.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tooltip("Capture the \(title.lowercased())", keys: [key])
    }
}
