// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// where a tab dragged out of today's strip lands on row 1, and what the bar draws for it
@Observable
final class BarDrop {
    enum Target: Equatable {
        case favourites
        /// a slot among the pinned section's top-level entries
        case pinned(Int)
    }

    /// window x, measured by the bar
    var spaceBall: ClosedRange<CGFloat> = 0...0
    var pinMids: [String: CGFloat] = [:]
    var target: Target?

    /// left of the space ball favourites; between it and the strip pins
    func target(atWindowX x: CGFloat, pinnedOrder: [String]) -> Target? {
        if x < spaceBall.lowerBound { return .favourites }
        guard x > spaceBall.upperBound else { return nil }
        return .pinned(pinnedOrder.filter { (pinMids[$0] ?? .infinity) < x }.count)
    }
}
