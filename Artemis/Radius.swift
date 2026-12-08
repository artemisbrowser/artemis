// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreGraphics

/// the app's corner radii, in points. a shape nested in another by `padding` is concentric
/// with it: `inner(outer, padding)`. the web card's rule stays in `WindowChrome.cardRadius`
enum Radius {
    /// favicons, thumbnails, keycaps
    static let glyph: CGFloat = 4
    /// inline buttons and chips
    static let control: CGFloat = 6
    /// text fields, buttons, grid cells, swatches
    static let field: CGFloat = 8
    /// sidebar and list rows, tiles
    static let row: CGFloat = 10
    /// cards, sheets, popover-sized glass
    static let card: CGFloat = 14
    /// what macOS clips a window to; Peek and the sidebar overlay share it
    static let window = CGFloat(WindowChrome.outerWindowRadius)
    /// floating glass panels: the command bar, the tab switcher, Quick Launch
    static let panel: CGFloat = 22
    /// the onboarding and What's New stage cards
    static let stage: CGFloat = 32

    static func inner(_ outer: CGFloat, padding: CGFloat) -> CGFloat { max(outer - padding, 0) }
}
