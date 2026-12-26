// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the resize strip between sidebar and web card, in AppKit: next to a WKWebView,
/// SwiftUI's onHover and cursor push/pop drop out where cursor rects don't
struct SidebarResizeHandle: NSViewRepresentable {
    /// a drag goes in steps and one with ⇧ follows the pointer; off, the other way round
    static let stepsKey = "resizeSidebarInSteps"
    static let step = 32.0

    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    @Binding var width: Double
    /// the width through a drag; `width` takes it as the drag ends
    @Binding var dragged: Double?
    let range: ClosedRange<Double>
    /// the gutter scroller's thumb in SwiftUI's global space, empty when there is none
    var scrollerThumb: () -> CGRect = { .zero }
    /// the list a scroll over the strip goes to
    var scroll: SidebarScroll?
    /// fires true on mouse-down, false on mouse-up — lets the overlay
    /// sidebar lock itself open while a resize is in flight
    var onDraggingChanged: ((Bool) -> Void)? = nil
    /// what VoiceOver calls the strip
    var label = "Resize sidebar"

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.width = $width
        view.dragged = $dragged
        view.range = range
        view.scrollerThumb = scrollerThumb
        view.scroll = scroll
        view.mirrored = context.environment.layoutDirection == .rightToLeft
        view.onDraggingChanged = onDraggingChanged
        view.label = label
    }

    final class HandleView: NSView {
        fileprivate var width: Binding<Double>?
        fileprivate var dragged: Binding<Double?>?
        fileprivate var range: ClosedRange<Double> = 0...0
        /// right to left, dragging left widens the sidebar
        fileprivate var mirrored = false
        fileprivate var onDraggingChanged: ((Bool) -> Void)?
        fileprivate var label = ""
        fileprivate var scrollerThumb: () -> CGRect = { .zero }
        fileprivate weak var scroll: SidebarScroll?
        /// window x and sidebar width at mouse-down: the drag moves the edge by the
        /// pointer's travel, wherever in the strip it was grabbed
        private var start: (x: CGFloat, width: Double)?
        /// the pointer's window x at its last move
        private var pointerX: CGFloat = 0
        private var inSteps = false
        /// the width on its way to a step. `dragged` takes it each frame, so the window lays out as in any other drag
        private var glide = Glide()
        private var link: CADisplayLink?
        private var shiftWatch: Any?
        /// the button is up and the last glide still runs
        private var isReleased = false

        /// the thumb's part of the strip, in the strip's space; SwiftUI's global space is the content view's, top down
        private var hole: CGRect {
            let thumb = scrollerThumb()
            guard !thumb.isEmpty, let content = window?.contentView else { return .null }
            let y = content.isFlipped ? thumb.minY : content.bounds.height - thumb.maxY
            return convert(CGRect(x: thumb.minX, y: y, width: thumb.width, height: thumb.height), from: content)
                .intersection(bounds)
        }

        /// the hosting view overrides cursor rects, so the strip claims the pointer through its own tracking area
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                    owner: self))
        }

        override func cursorUpdate(with event: NSEvent) { pointer() }
        /// all the strip hears of a pointer that stops on its first event over it
        override func mouseEntered(with event: NSEvent) { pointer() }
        override func mouseMoved(with event: NSEvent) { pointer() }

        private func pointer() {
            DragCursor.claim(.resizeLeftRight) { [weak self] in
                guard let self, let window else { return false }
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                return bounds.contains(point) && !hole.contains(point)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            hole.contains(convert(point, from: superview)) ? nil : super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) { scroll?.wheel(event) }

        /// a strip with no room is a stand-in for the one astride the seam, and stays unspoken
        override func isAccessibilityElement() -> Bool { !bounds.isEmpty }
        override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
        override func accessibilityLabel() -> String? { label }
        override func accessibilityOrientation() -> NSAccessibilityOrientation { .vertical }
        override func accessibilityValue() -> Any? { width?.wrappedValue }
        override func accessibilityPerformIncrement() -> Bool { nudge(SidebarResizeHandle.step) }
        override func accessibilityPerformDecrement() -> Bool { nudge(-SidebarResizeHandle.step) }

        private func nudge(_ delta: Double) -> Bool {
            guard let width, start == nil else { return false }
            width.wrappedValue = min(max(width.wrappedValue + delta, range.lowerBound), range.upperBound)
            return true
        }

        override func mouseDown(with event: NSEvent) {
            finish()
            guard let width else { return }
            DragCursor.hold(.resizeLeftRight)
            start = (event.locationInWindow.x, width.wrappedValue)
            glide = Glide()
            glide.set(width.wrappedValue, spring: nil, at: 0)
            inSteps = false
            shiftWatch = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let held = event.modifierFlags
                MainActor.assumeIsolated {
                    // a press before the first move leaves the width alone
                    if let self, self.dragged?.wrappedValue != nil { self.pull(held) }
                }
                return event
            }
            onDraggingChanged?(true)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            isReleased = true
            if link == nil { finish() }
        }

        /// a strip taken away mid-drag gets no mouse-up
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { finish() }
        }

        private func finish() {
            guard start != nil else { return }
            start = nil
            isReleased = false
            link?.invalidate()
            link = nil
            shiftWatch.map(NSEvent.removeMonitor)
            shiftWatch = nil
            if let dragged, dragged.wrappedValue != nil {
                width?.wrappedValue = glide.target
                dragged.wrappedValue = nil
            }
            onDraggingChanged?(false)
        }

        override func mouseDragged(with event: NSEvent) {
            pointerX = event.locationInWindow.x
            pull(event.modifierFlags)
        }

        /// aims at the pointer or the step nearest it. a step, and a change of mode, glides there from the width shown
        private func pull(_ modifiers: NSEvent.ModifierFlags) {
            guard let start, !isReleased else { return }
            let travel = Double(pointerX - start.x)
            var aim = min(max(start.width + (mirrored ? -travel : travel), range.lowerBound), range.upperBound).rounded()
            let wasInSteps = inSteps, now = CACurrentMediaTime()
            inSteps = modifiers.contains(.shift) != UserDefaults.standard.bool(forKey: SidebarResizeHandle.stepsKey)
            if inSteps {
                let last = ((range.upperBound - range.lowerBound) / SidebarResizeHandle.step).rounded(.down)
                aim = range.lowerBound + min(((aim - range.lowerBound) / SidebarResizeHandle.step).rounded(), last) * SidebarResizeHandle.step
                if aim != glide.target { Haptics.resizeStep() }
            }
            if inSteps || wasInSteps {
                glide.set(aim, spring: Motion.resizeStepSpring, at: now)
            } else {
                glide.shift(by: aim - glide.target)
            }
            show(at: now)
            if !glide.isSettled(at: now), link == nil {
                let link = displayLink(target: self, selector: #selector(glideOn))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }

        private func show(at now: CFTimeInterval) {
            let shown = min(max(glide.value(at: now), range.lowerBound), range.upperBound).rounded()
            if dragged?.wrappedValue != shown { dragged?.wrappedValue = shown }
        }

        @objc private func glideOn(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            show(at: now)
            guard glide.isSettled(at: now) else { return }
            link.invalidate()
            self.link = nil
            if isReleased { finish() }
        }
    }
}
