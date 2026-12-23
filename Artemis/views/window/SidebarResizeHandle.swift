// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the resize strip between sidebar and web card, in AppKit: next to a WKWebView,
/// SwiftUI's onHover and cursor push/pop drop out where cursor rects don't
struct SidebarResizeHandle: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    @Binding var width: Double
    let range: ClosedRange<Double>
    /// when set (> 0), snaps drags to discrete increments above `range.lowerBound` with haptic detents
    var step: Double? = nil
    /// optional width that fires a single subtle alignment haptic on crossing without sticking
    var detent: Double? = nil
    /// when false, removes AppKit tracking areas, clears hover, and refuses hit-testing
    var isEnabled: Bool = true
    /// the gutter scroller's thumb in SwiftUI's global space, empty when there is none
    var scrollerThumb: () -> CGRect = { .zero }
    /// the list a scroll over the strip goes to
    var scroll: SidebarScroll?
    /// fires true on mouse-down, false on mouse-up so the overlay
    /// sidebar locks itself open while a resize is in flight
    var onDraggingChanged: ((Bool) -> Void)? = nil
    /// fires when the pointer enters or leaves the active strip (excluding `hole`)
    var onHoverChanged: ((Bool) -> Void)? = nil
    /// direct AppKit interactive callbacks: when `onInteractiveChange` is set, `mouseDragged`
    /// drives the shell directly and commits to `width` once on `mouseUp` (zero UserDefaults churn mid-drag)
    var onInteractiveStart: ((Double) -> Void)? = nil
    var onInteractiveChange: ((Double) -> Void)? = nil
    var onInteractiveCommit: ((Double) -> Void)? = nil

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.width = $width
        view.range = range
        view.step = step
        view.detent = detent
        view.scrollerThumb = scrollerThumb
        view.scroll = scroll
        view.mirrored = context.environment.layoutDirection == .rightToLeft
        view.onDraggingChanged = onDraggingChanged
        view.onHoverChanged = onHoverChanged
        view.onInteractiveStart = onInteractiveStart
        view.onInteractiveChange = onInteractiveChange
        view.onInteractiveCommit = onInteractiveCommit
        view.setEnabled(isEnabled)
    }

    final class HandleView: NSView {
        fileprivate var width: Binding<Double>?
        fileprivate var range: ClosedRange<Double> = 0...0
        fileprivate var step: Double?
        fileprivate var detent: Double?
        /// right to left, dragging left widens the sidebar
        fileprivate var mirrored = false
        fileprivate var onDraggingChanged: ((Bool) -> Void)?
        fileprivate var onHoverChanged: ((Bool) -> Void)?
        fileprivate var onInteractiveStart: ((Double) -> Void)?
        fileprivate var onInteractiveChange: ((Double) -> Void)?
        fileprivate var onInteractiveCommit: ((Double) -> Void)?
        fileprivate var scrollerThumb: () -> CGRect = { .zero }
        fileprivate weak var scroll: SidebarScroll?
        private var isEnabled = true
        /// window x and sidebar width at mouse-down: the drag moves the edge by the
        /// pointer's travel, wherever in the strip it was grabbed
        private var start: (x: CGFloat, width: Double)?
        private var lastWidth: Double = 0
        private var crossedDetentSide: Int = 0
        private var isHovered = false

        fileprivate func setEnabled(_ enabled: Bool) {
            guard isEnabled != enabled else { return }
            isEnabled = enabled
            if !enabled {
                for area in trackingAreas { removeTrackingArea(area) }
                setHovered(false)
            } else {
                updateTrackingAreas()
            }
        }

        /// the thumb's part of the strip, in the strip's space; SwiftUI's global space is the content view's, top down
        private var hole: CGRect {
            let thumb = scrollerThumb()
            guard !thumb.isEmpty, let content = window?.contentView else { return .null }
            let y = content.isFlipped ? thumb.minY : content.bounds.height - thumb.maxY
            return convert(CGRect(x: thumb.minX, y: y, width: thumb.width, height: thumb.height), from: content)
                .intersection(bounds)
        }

        private func isPointerInActiveStrip(at windowPoint: NSPoint) -> Bool {
            let point = convert(windowPoint, from: nil)
            return bounds.contains(point) && !hole.contains(point)
        }

        private func setHovered(_ hovering: Bool) {
            guard isHovered != hovering else { return }
            isHovered = hovering
            onHoverChanged?(hovering)
        }

        private func snap(_ value: Double, step: Double) -> Double {
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            let stepped = range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step
            return min(max(stepped, range.lowerBound), range.upperBound)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window == nil else { return }
            if isHovered {
                isHovered = false
                let notify = onHoverChanged
                Task { notify?(false) }
            }
            if start != nil {
                let finalWidth = lastWidth
                start = nil
                let binding = width
                let commit = onInteractiveCommit
                let usesDirect = onInteractiveChange != nil
                let notifyDrag = onDraggingChanged
                Task {
                    if usesDirect, let binding, binding.wrappedValue != finalWidth {
                        binding.wrappedValue = finalWidth
                    }
                    commit?(finalWidth)
                    notifyDrag?(false)
                }
            }
        }

        /// the hosting view overrides cursor rects, so the strip claims the pointer through its own tracking area
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // skip tearing down/rebuilding NSTrackingArea 120 times/sec while dragging; refreshed on mouseUp
            guard start == nil else { return }
            for area in trackingAreas { removeTrackingArea(area) }
            guard isEnabled else {
                setHovered(false)
                return
            }
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero,
                    options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                    owner: self))
            if isHovered {
                let stillInside = window.map { isPointerInActiveStrip(at: $0.mouseLocationOutsideOfEventStream) } ?? false
                if !stillInside {
                    isHovered = false
                    let notify = onHoverChanged
                    Task { notify?(false) }
                }
            }
        }

        override func cursorUpdate(with event: NSEvent) {
            guard isEnabled else { return }
            let active = isPointerInActiveStrip(at: event.locationInWindow)
            setHovered(active)
            if active {
                pointer()
            }
        }

        override func mouseEntered(with event: NSEvent) {
            guard isEnabled else { return }
            let active = isPointerInActiveStrip(at: event.locationInWindow)
            let wasHovered = isHovered
            setHovered(active)
            if active && (!wasHovered || NSCursor.current !== NSCursor.resizeLeftRight) {
                pointer()
            }
        }

        override func mouseMoved(with event: NSEvent) {
            guard isEnabled else { return }
            let active = isPointerInActiveStrip(at: event.locationInWindow)
            let transitioned = active != isHovered
            if transitioned {
                setHovered(active)
            }
            if active {
                if transitioned || NSCursor.current !== NSCursor.resizeLeftRight {
                    pointer()
                }
            } else if transitioned, start == nil {
                NSCursor.arrow.set()
            }
        }

        override func mouseExited(with event: NSEvent) {
            if start == nil {
                setHovered(false)
            }
        }

        private func pointer() {
            guard isEnabled else { return }
            DragCursor.claim(.resizeLeftRight) { [weak self] in
                guard let self, self.isEnabled, let window else { return false }
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                return bounds.contains(point) && !hole.contains(point)
            }
        }

        nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
            mainThreadHitTest { hitTestOnMainThread(point) }
        }

        private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
            guard isEnabled else { return nil }
            return hole.contains(convert(point, from: superview)) ? nil : super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) { scroll?.wheel(event) }

        override func mouseDown(with event: NSEvent) {
            DragCursor.hold(.resizeLeftRight)
            guard let width else { return }
            let raw = width.wrappedValue
            let initial = if let step, step > 0 {
                snap(raw, step: step)
            } else {
                min(max(raw.rounded(), range.lowerBound), range.upperBound)
            }
            start = (event.locationInWindow.x, initial)
            lastWidth = initial
            if let detent {
                crossedDetentSide = initial < detent ? -1 : (initial > detent ? 1 : 0)
            } else {
                crossedDetentSide = 0
            }
            onInteractiveStart?(initial)
            onDraggingChanged?(true)
        }

        override func mouseUp(with event: NSEvent) {
            let wasDragging = start != nil
            let finalWidth = lastWidth
            start = nil
            if wasDragging {
                if onInteractiveChange != nil, let width, width.wrappedValue != finalWidth {
                    width.wrappedValue = finalWidth
                }
                onInteractiveCommit?(finalWidth)
            }
            onDraggingChanged?(false)
            updateTrackingAreas()
            if let window {
                setHovered(isPointerInActiveStrip(at: window.mouseLocationOutsideOfEventStream))
            } else {
                setHovered(false)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let width else { return }
            let travel = Double(event.locationInWindow.x - start.x)
            let asked = start.width + (mirrored ? -travel : travel)
            let clamped = min(max(asked, range.lowerBound), range.upperBound)
            if let step, step > 0 {
                let snapped = snap(clamped, step: step)
                if snapped != lastWidth {
                    lastWidth = snapped
                    if let onInteractiveChange {
                        onInteractiveChange(snapped)
                    } else {
                        width.wrappedValue = snapped
                    }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
            } else {
                let rounded = clamped.rounded()
                guard rounded != lastWidth else { return }
                if let detent {
                    let side = rounded < detent ? -1 : (rounded > detent ? 1 : 0)
                    if side == 0 || (crossedDetentSide != 0 && side != crossedDetentSide) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    if side != 0 { crossedDetentSide = side }
                }
                lastWidth = rounded
                if let onInteractiveChange {
                    onInteractiveChange(rounded)
                } else {
                    width.wrappedValue = rounded
                }
            }
        }
    }
}
