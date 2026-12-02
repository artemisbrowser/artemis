// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreGraphics

/// Where the tab strip's items sit along x, in content space (0 = the run's leading edge,
/// before scrolling). Tabs share the strip equally; past `minTab` the run scrolls instead of shrinking.
struct StripLayout {
    enum Item {
        case tab
        case split
        /// a chip drawn at its own measured width
        case fixed(CGFloat)
    }

    static let minTab: CGFloat = 104
    static let gap: CGFloat = 4
    /// kept clear at each end of an overflowing run for the edge fade and its count
    static let edgeInset: CGFloat = 28
    static let splitWidthFactor: CGFloat = 1.5

    struct Frame {
        var x: CGFloat
        var width: CGFloat
    }

    let viewport: CGFloat
    let tabWidth: CGFloat
    let frames: [Frame]
    let contentWidth: CGFloat
    let overflows: Bool
    private var inset: CGFloat { overflows ? Self.edgeInset : 0 }

    /// `frozen`, the layout from before a close, holds its tab width and edge insets while the
    /// pointer stays in the strip
    init(items: [Item], viewport: CGFloat, frozen: StripLayout? = nil) {
        self.viewport = viewport
        var fixed = Self.gap * CGFloat(max(items.count - 1, 0))
        var flex: CGFloat = 0
        for item in items {
            switch item {
            case .tab: flex += 1
            case .split: flex += Self.splitWidthFactor
            case .fixed(let width): fixed += width
            }
        }
        let fitted = flex > 0 ? (viewport - fixed) / flex : Self.minTab
        let width = frozen?.tabWidth ?? max(fitted, Self.minTab)
        let overflows = frozen?.overflows ?? (fixed + flex * width > viewport)
        var x = overflows ? Self.edgeInset : 0
        var frames: [Frame] = []
        frames.reserveCapacity(items.count)
        for item in items {
            let w: CGFloat =
                switch item {
                case .tab: width
                case .split: width * Self.splitWidthFactor
                case .fixed(let w): w
                }
            frames.append(Frame(x: x, width: w))
            x += w + Self.gap
        }
        tabWidth = width
        self.frames = frames
        self.overflows = overflows
        contentWidth = x - (frames.isEmpty ? 0 : Self.gap) + (overflows ? Self.edgeInset : 0)
    }

    /// pins the run's end to the viewport's end once the content stops reaching it
    func clamped(_ offset: CGFloat) -> CGFloat { min(max(offset, 0), max(contentWidth - viewport, 0)) }

    /// the nearest offset that shows item `index` whole with half a neighbour on each side
    func offset(revealing index: Int, from current: CGFloat) -> CGFloat {
        guard frames.indices.contains(index) else { return clamped(current) }
        let item = frames[index]
        let lead = index > 0 ? frames[index - 1].width / 2 + Self.gap : 0
        let trail = index < frames.count - 1 ? frames[index + 1].width / 2 + Self.gap : 0
        let low = item.x - lead - inset
        let high = item.x + item.width + trail + inset - viewport
        return clamped(current > low ? low : current < high ? high : current)
    }

    /// items whose centre lies outside the visible run, past the edge insets
    func hidden(at offset: CGFloat) -> (before: Int, after: Int) {
        let low = offset + inset, high = offset + viewport - inset
        var before = 0, after = 0
        for frame in frames {
            let mid = frame.x + frame.width / 2
            if mid < low { before += 1 } else if mid > high { after += 1 }
        }
        return (before, after)
    }

    /// indices with any part on screen at `offset`
    func visible(at offset: CGFloat) -> Range<Int> {
        let low = firstIndex { $0.x + $0.width > offset }
        let high = firstIndex { $0.x >= offset + viewport }
        return low..<max(low, high)
    }

    /// the item under a viewport-space x
    func index(at x: CGFloat, offset: CGFloat) -> Int? {
        let content = x + offset
        let i = firstIndex { $0.x + $0.width > content }
        return frames.indices.contains(i) && frames[i].x <= content ? i : nil
    }

    private func firstIndex(where past: (Frame) -> Bool) -> Int {
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if past(frames[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
