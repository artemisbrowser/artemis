// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the empty space's app-icon mark, swelling while held. a drag from near its middle moves it and a let-go springs it
/// home; from anywhere else it turns with the pointer, and a flick coasts on to an upright
struct HeldMark: View {
    let side: CGFloat
    /// the two tones to draw in; nil takes the app icon's
    var glyph: (light: Color, base: Color)? = nil
    @AppStorage(AppIconChoice.storageKey) private var icon = AppIconChoice.bundled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = MarkSpin()
    @State private var isMoving = false

    var body: some View {
        TimelineView(.animation(paused: !isMoving)) { context in
            MarkFace(pose: spin.pose(at: context.date.timeIntervalSinceReferenceDate), side: side, glyph: glyph ?? icon.glyph, dark: scheme == .dark)
                .sensoryFeedback(.alignment, trigger: spin.clicks)
                .sensoryFeedback(.levelChange, trigger: spin.ticks)
                .onChange(of: context.date) { if spin.isAtRest { isMoving = false } }
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if drag.translation != .zero { DragCursor.hold() }
                    let point = CGPoint(x: drag.location.x - side / 2, y: drag.location.y - side / 2)
                    // the timeline's clock: a drag's own `time` counts from boot on macOS
                    let time = Date.now.timeIntervalSinceReferenceDate
                    if !spin.isHeld {
                        spin.grab(point, side: side, at: time)
                        isMoving = true
                    }
                    spin.move(to: point, at: time)
                }
                .onEnded { _ in spin.release(at: Date.now.timeIntervalSinceReferenceDate) }
        )
        .onChange(of: reduceMotion, initial: true) { spin.reduceMotion = reduceMotion }
        #if ARTEMIS_LAB
        .onChange(of: RGBA((glyph ?? icon.glyph).base), initial: true) { _, base in EmptyCardProbe.markBase = base }
        #endif
        .accessibilityElement()
        .accessibilityLabel("No open tabs")
        .accessibilityAdjustableAction { direction in
            spin.flick(direction == .decrement ? -1 : 1)
            isMoving = true
        }
    }
}
