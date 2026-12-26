// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import QuartzCore
import SwiftUI

/// `base` counted from `start`, on the media clock, for a fade first drawn after the one it goes with;
/// at least what `base` has left after `limit` is always drawn
struct JoinedFade: CustomAnimation {
    let base: Animation
    let start: CFTimeInterval
    let limit: TimeInterval

    /// how far into `base` a fade first drawn now begins
    var lead: TimeInterval { min(CACurrentMediaTime() - start, limit) }

    private struct Shift: AnimationStateKey {
        static var defaultValue: TimeInterval? { nil }
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        // set at the first frame drawn: the layout before it counts as time gone by
        if time > 0, context.state[Shift.self] == nil { context.state[Shift.self] = lead - time }
        return base.animate(value: value, time: time + (context.state[Shift.self] ?? 0), context: &context)
    }
}

extension Animation {
    /// as if begun at `start`, but no further along than `limit` when first drawn; unchanged without a `start`
    func joined(at start: CFTimeInterval?, limit: TimeInterval) -> Animation {
        start.map { Animation(JoinedFade(base: self, start: $0, limit: limit)) } ?? self
    }
}
