// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

extension Motion {
    /// hovers and quick toggles, in place of ArtemisKit's slower preset of the same name
    static var hoverSpring: Spring { Spring(duration: 0.11, bounce: 0) }
    static var hover: Animation { .spring(hoverSpring) }

    /// the Library sliding over the spaces and back; no bounce, so its edge and the page's land together
    static var librarySpring: Spring { Spring(duration: reduceMotion ? 0.12 : 0.3, bounce: 0) }
    static var library: Animation { .spring(librarySpring) }

    /// the agent panel sliding in beside the page
    static var panelSlideSpring: Spring { Spring(duration: reduceMotion ? 0.12 : 0.32, bounce: 0) }

    /// the sidebar or agent panel gliding to a stepped resize's next width
    static var resizeStepSpring: Spring { Spring(duration: reduceMotion ? 0.12 : 0.22, bounce: 0) }

    /// the rows below a closed tab moving up into its place
    static var tabClose: Animation { .spring(duration: reduceMotion ? 0.12 : 0.18, bounce: 0) }

    /// the carousel's settle after a swipe's release, the same however fast the fingers lifted
    static var carouselSnap: Spring {
        reduceMotion ? carouselSpring : Spring(duration: carouselSpring.duration / 2, bounce: carouselSpring.bounce)
    }

    /// the sidebar colour's ease to the space a swipe lands on, done before the snap comes to rest
    static var swipeColourSettle: Animation { .easeOut(duration: carouselSnap.duration) }

    /// how far ahead of the finger, in time, a swipe's switch sends the strip and its colour
    static let swipeAheadDuration = 0.06
    static let swipeAhead = Animation.linear(duration: swipeAheadDuration)
}

/// one move of a swipe: its cumulative translation (points, trailing positive), the finger's velocity
/// (points per second) and when it was made, on the media clock
struct SpaceSwipeMove {
    var translation: CGFloat
    var velocity: CGFloat
    var time: TimeInterval
}

/// a two-finger horizontal swipe over the backing view, whose moves are consumed once its axis locks:
/// `onChanged` streams them, `onEnded` gets the final translation and the release velocity, nil when the view
/// left its window mid-swipe
struct SpaceSwipeDetector: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    var onChanged: (SpaceSwipeMove) -> Void
    var onEnded: (CGFloat, CGFloat?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = SwipeView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? SwipeView else { return }
        let sign: CGFloat = context.environment.layoutDirection == .rightToLeft ? -1 : 1
        view.onChanged = { [onChanged] move in
            onChanged(.init(translation: move.translation * sign, velocity: move.velocity * sign, time: move.time))
        }
        view.onEnded = { [onEnded] translation, velocity in onEnded(translation * sign, velocity.map { $0 * sign }) }
    }

    private final class SwipeView: NSView {
        var onChanged: ((SpaceSwipeMove) -> Void)?
        var onEnded: ((CGFloat, CGFloat?) -> Void)?

        private enum Axis { case horizontal, vertical }

        /// travel before the gesture commits to an axis (so a near-vertical
        /// scroll never nudges the panels)
        private let deadzone: CGFloat = 6
        private var monitor: Any?
        private var accumX: CGFloat = 0
        private var accumY: CGFloat = 0
        private var axis: Axis?
        /// the horizontal moves of the last 80 ms, for the velocity
        private var recent: [(time: TimeInterval, x: CGFloat)] = []

        /// a finger that has rested has no moves left in the window
        private func velocity(at time: TimeInterval) -> CGFloat {
            recent.removeAll { time - $0.time > 0.08 }
            return recent.first.map { (accumX - $0.x) / max(time - $0.time, 0.001) } ?? 0
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) {
                    [weak self] event in
                    self?.handle(event) == true ? nil : event
                }
            } else if window == nil, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
                // a swipe whose sidebar leaves the window ends where it stands
                if axis == .horizontal { onEnded?(accumX, nil) }
                axis = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        /// whether the event was the swipe's alone; began and ended always pass
        /// through so the scroll view below sees every gesture close
        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window,
                event.hasPreciseScrollingDeltas  // trackpad / Magic Mouse only
            else { return false }
            // only when the pointer is over the sidebar, and a swipe it began always to its end
            guard axis == .horizontal || bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }

            switch event.phase {
            case .began:
                accumX = 0
                accumY = 0
                axis = nil
                recent = []
            case .changed:
                accumX += event.scrollingDeltaX
                accumY += event.scrollingDeltaY
                // lock the axis the first time motion clears the deadzone
                if axis == nil, max(abs(accumX), abs(accumY)) > deadzone {
                    axis = abs(accumX) > abs(accumY) ? .horizontal : .vertical
                }
                if axis == .horizontal {
                    recent.append((event.timestamp, accumX))
                    onChanged?(.init(
                        translation: accumX, velocity: velocity(at: event.timestamp), time: event.timestamp))
                    return true
                }
            case .ended, .cancelled:
                if axis == .horizontal { onEnded?(accumX, velocity(at: event.timestamp)) }
                recent = []
                accumX = 0
                accumY = 0
                axis = nil
            default:
                break
            }
            return false
        }
    }
}
