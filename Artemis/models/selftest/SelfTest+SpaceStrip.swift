// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

/// the sidebar's space strip, as its layers have it
struct SpaceStripProbe {
    let clip: NSView
    let pitch: CGFloat
    /// in a sidebar on the right the strip runs the other way
    let isMirrored: Bool

    /// the space strip sits inside the Library's, also a pager, so it comes last
    static func pagers(in view: NSView) -> [NSView] {
        let isPager = ["PagerHostView", "SpaceStripView"].contains(String(describing: type(of: view)))
        return (isPager ? [view] : []) + view.subviews.flatMap(pagers)
    }

    init?(in view: NSView) {
        guard let clip = Self.pagers(in: view).last, let pager = Mirror(reflecting: clip).superclassMirror,
            let pitch = pager.descendant("pitch") as? CGFloat, pitch > 0, let isMirrored = pager.descendant("mirrored") as? Bool
        else { return nil }
        (self.clip, self.pitch, self.isMirrored) = (clip, pitch, isMirrored)
    }

    /// in pages, on screen or as last set
    func position(set: Bool = false) -> Double {
        func read(_ layer: CALayer?) -> CALayer? { set ? layer : layer?.presentation() ?? layer }
        let shift = read(clip.layer)?.sublayerTransform.m41 ?? 0
        // one view holds every page and is itself framed off the clip, or each page has a view on the clip
        var lead: CGFloat = 0
        if clip.subviews.count == 1, !PerfFlags.hostsPanelsApart, let frame = read(clip.subviews[0].layer)?.frame {
            let bleed = RowHighlight.glassBleed
            lead = isMirrored ? frame.maxX - clip.bounds.width + bleed : frame.minX - bleed
        }
        return Double(lead + shift) / Double(isMirrored ? pitch : -pitch)
    }
}
#endif
