// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the app's status colours: a warning the person can act past, an error that stopped something,
/// and a good or live state
extension ShapeStyle where Self == Color {
    static var warning: Color { .orange }
    static var error: Color { .red }
    static var success: Color { .green }

    /// white in Dark, black in Light: the base for faint fills and rims over glass or window
    static var contrast: Color { Color(nsColor: contrastInk) }
}

private let contrastInk = NSColor(name: nil) {
    $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : .black
}
