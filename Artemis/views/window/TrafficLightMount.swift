// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import QuartzCore
import SwiftUI

/// AppKit's own traffic lights, made for this window and mounted in the sidebar so they move on its
/// exact frames; the window's set stays hidden in its titlebar except in fullscreen
struct TrafficLightMount: NSViewRepresentable {
    var isHidden: Bool = false

    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MountView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    /// close/minimise/zoom placement: 14pt buttons on a pitch of button + gap
    private static let buttonSize: CGFloat = 14
    private static let buttonGap: CGFloat = 9
    private static let leadingInset: CGFloat = 9
    private static var buttonPitch: CGFloat { buttonSize + buttonGap }

    /// wide enough that the last button ends inside the bounds, since hit-testing
    /// stops at the mount's edge
    static var width: CGFloat { leadingInset + 2 * buttonPitch + buttonSize + 1 }
    /// exact travel distance shared with `SidebarToggleButton` so lights and toggle
    /// glide across the top row in lockstep with a constant gap
    static var slideDistance: CGFloat { width + (12 - Sidebar.contentInset) }
    /// stock titlebar height; keeps the buttons' 9pt-from-bottom centring sane
    static let height: CGFloat = 32

    /// where button `index` (0 = close) sits inside the mount; mirrored right to left
    private static func buttonFrame(_ index: Int, mirrored: Bool) -> NSRect {
        let x = leadingInset + CGFloat(index) * buttonPitch
        return NSRect(x: mirrored ? width - x - buttonSize : x, y: 9, width: buttonSize, height: buttonSize)
    }

    func makeNSView(context: Context) -> MountView {
        let view = MountView()
        view.mirrored = context.environment.layoutDirection == .rightToLeft
        view.setButtonsHidden(isHidden)
        return view
    }

    func updateNSView(_ mount: MountView, context: Context) {
        let mirrored = context.environment.layoutDirection == .rightToLeft
        if mount.mirrored != mirrored {
            mount.mirrored = mirrored
            mount.needsLayout = true
        }
        mount.setButtonsHidden(isHidden)
    }

    /// dedicated container so AppKit window buttons stay cleanly grouped under `MountView`
    private final class ButtonGroupView: NSView {
        nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
            mainThreadHitTest { hitTestOnMainThread(point) }
        }

        private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
            let view = super.hitTest(point)
            return view === self ? nil : view
        }

        @objc func _mouseInGroup(_ button: NSButton) -> Bool {
            (superview as? MountView)?._mouseInGroup(button) ?? false
        }
    }

    /// the buttons' home: transparent to clicks outside them, and it answers
    /// AppKit's private group-hover question so the glyphs show on hover, as
    /// outside the titlebar there's no theme frame to answer it.
    /// Slide and opacity motion are driven by SwiftUI in lockstep with `SidebarToggleButton`
    /// while `buttonGroup.layer.transform` stays strictly `CATransform3DIdentity`.
    final class MountView: NSView {
        private static let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        private let buttonGroup = ButtonGroupView(
            frame: CGRect(x: 0, y: 0, width: TrafficLightMount.width, height: TrafficLightMount.height))
        /// close, minimise, zoom
        private(set) var buttons: [NSButton] = []
        /// the window's own set, hidden in its titlebar; held because once it's hidden,
        /// `standardWindowButton` answers with a visible copy
        private(set) var windowButtons: [NSButton] = []
        private var tracking: NSTrackingArea?
        private var mouseInside = false
        private var fullScreenObservers: [NSObjectProtocol] = []
        private var buttonsHidden = false
        private var windowButtonsShown = false
        var mirrored = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            buttonGroup.wantsLayer = true
            addSubview(buttonGroup)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            buttons.forEach { $0.removeFromSuperview() }
            fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
            guard let window else {
                buttons = []
                windowButtons = []
                fullScreenObservers = []
                return
            }
            let existingMount = window.standardWindowButton(.closeButton)?.superview as? MountView
                ?? window.standardWindowButton(.closeButton)?.superview?.superview as? MountView
            windowButtons = existingMount?.windowButtons ?? Self.types.compactMap(window.standardWindowButton)
            buttons = Self.types.compactMap { NSWindow.standardWindowButton($0, for: window.styleMask) }
            for button in buttons {
                button.isHidden = false
                button.target = window
                buttonGroup.addSubview(button)
            }
            window.setAccessibilityCloseButton(buttons.first)
            window.setAccessibilityMinimizeButton(buttons.dropFirst().first)
            window.setAccessibilityZoomButton(buttons.last)
            window.setAccessibilityFullScreenButton(buttons.last)
            showWindowButtons(window.styleMask.contains(.fullScreen))
            ensureIdentityLayerState()
            // fullscreen's auto-reveal titlebar shows the window's own set, from entry until the exit begins
            let center = NotificationCenter.default
            fullScreenObservers = [
                (NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false),
            ].map { name, shown in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.showWindowButtons(shown) }
                }
            }
            needsLayout = true
            updateTrackingAreas()
        }

        /// fullscreen can't minimise, so the sidebar's minimise button is off while the window's own set shows
        private func showWindowButtons(_ shown: Bool) {
            windowButtonsShown = shown
            for button in windowButtons { button.isHidden = !shown }
            applyButtonInteractionState(disableForHide: buttonsHidden)
        }

        private func applyButtonInteractionState(disableForHide: Bool) {
            for (index, button) in buttons.enumerated() {
                if disableForHide {
                    button.isEnabled = false
                } else {
                    button.isEnabled = (index == 1) ? !windowButtonsShown : true
                }
            }
        }

        private func ensureIdentityLayerState() {
            guard let groupLayer = buttonGroup.layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if groupLayer.opacity != 1 { groupLayer.opacity = 1 }
            if !CATransform3DIsIdentity(groupLayer.transform) {
                groupLayer.transform = CATransform3DIdentity
            }
            CATransaction.commit()
        }

        func setButtonsHidden(_ hidden: Bool) {
            guard buttonsHidden != hidden else { return }
            buttonsHidden = hidden
            if hidden {
                setMouseInside(false)
            }
            applyButtonInteractionState(disableForHide: hidden)
            ensureIdentityLayerState()
        }

        nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
            mainThreadHitTest { hitTestOnMainThread(point) }
        }

        private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
            guard !buttonsHidden else { return nil }
            let view = super.hitTest(point)
            return (view === self || view === buttonGroup) ? nil : view
        }

        override func layout() {
            super.layout()
            let targetSize = bounds.isEmpty
                ? CGSize(width: TrafficLightMount.width, height: TrafficLightMount.height)
                : bounds.size
            let targetFrame = CGRect(origin: .zero, size: targetSize)
            if buttonGroup.frame != targetFrame {
                buttonGroup.frame = targetFrame
            }
            ensureIdentityLayerState()
            for (index, button) in buttons.enumerated() {
                let frame = TrafficLightMount.buttonFrame(index, mirrored: mirrored)
                if button.frame != frame { button.frame = frame }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            // `.inVisibleRect` tracks the live bounds; SwiftUI sizes the view after
            // makeNSView, and a zero tracking rect never fires enter/exit
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard !buttonsHidden else { return }
            setMouseInside(true)
        }

        override func mouseExited(with event: NSEvent) {
            setMouseInside(false)
        }

        /// the glyph follows `_NSThemeWidget`'s internal state, not `_mouseInGroup:`
        /// at draw time; its private zero-argument `mouseEnteredOrExited` makes it
        /// re-ask, so all three are poked to light and dim as one
        func setMouseInside(_ inside: Bool) {
            guard mouseInside != inside else { return }
            mouseInside = inside
            let recompute = Selector(("mouseEnteredOrExited"))
            for button in buttons {
                if button.responds(to: recompute) {
                    button.perform(recompute)
                }
                button.needsDisplay = true
            }
        }

        /// AppKit's group-hover question, which the buttons ask their ancestors
        @objc func _mouseInGroup(_ button: NSButton) -> Bool {
            mouseInside
        }
    }
}
