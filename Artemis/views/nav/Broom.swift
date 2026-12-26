// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// Tidy's broom: a 14 pt template image, so it takes the ink of wherever it is drawn
enum Broom {
    /// stands for the broom wherever a system symbol's name is expected
    static let name = "broom"

    /// drawn upright with y down and the cap's foot at the origin, then leaned 30° right and centred in the box
    static let image: NSImage = {
        let handle = NSBezierPath(roundedRect: NSRect(x: -2.5, y: -26.5, width: 5, height: 20.5), xRadius: 2.5, yRadius: 2.5)
        let cap = NSBezierPath()
        cap.move(to: NSPoint(x: -10.5, y: 0))
        cap.line(to: NSPoint(x: -10.5, y: -3))
        cap.curve(to: NSPoint(x: -4, y: -9.5), controlPoint1: NSPoint(x: -10.5, y: -7), controlPoint2: NSPoint(x: -8, y: -9.5))
        cap.line(to: NSPoint(x: 4, y: -9.5))
        cap.curve(to: NSPoint(x: 10.5, y: -3), controlPoint1: NSPoint(x: 8, y: -9.5), controlPoint2: NSPoint(x: 10.5, y: -7))
        cap.line(to: NSPoint(x: 10.5, y: 0))
        cap.close()
        // the bristles: most sweep left, the last third right, with a notch between at their tips
        let left = NSBezierPath()
        left.move(to: NSPoint(x: -10.5, y: 1.8))
        left.line(to: NSPoint(x: 3.4, y: 1.8))
        left.line(to: NSPoint(x: 3.4, y: 8))
        left.curve(to: NSPoint(x: 1, y: 19.5), controlPoint1: NSPoint(x: 3, y: 12), controlPoint2: NSPoint(x: 1.8, y: 16))
        left.curve(to: NSPoint(x: -18.5, y: 15.5), controlPoint1: NSPoint(x: -5.8, y: 22.5), controlPoint2: NSPoint(x: -13.6, y: 20.5))
        left.curve(to: NSPoint(x: -10.5, y: 1.8), controlPoint1: NSPoint(x: -15.5, y: 11), controlPoint2: NSPoint(x: -12, y: 5.5))
        let right = NSBezierPath()
        right.move(to: NSPoint(x: 3.4, y: 1.8))
        right.line(to: NSPoint(x: 10.5, y: 1.8))
        right.curve(to: NSPoint(x: 16, y: 9), controlPoint1: NSPoint(x: 12, y: 3), controlPoint2: NSPoint(x: 14, y: 5))
        right.curve(to: NSPoint(x: 4.5, y: 19), controlPoint1: NSPoint(x: 14, y: 13), controlPoint2: NSPoint(x: 8, y: 18))
        right.curve(to: NSPoint(x: 3.4, y: 8), controlPoint1: NSPoint(x: 4.2, y: 14), controlPoint2: NSPoint(x: 3.7, y: 10))
        right.close()
        let lean = NSAffineTransform()
        lean.rotate(byDegrees: 30)
        lean.scale(by: 0.27)
        let ink = [handle, cap, left, right].map { lean.transform($0).bounds }.reduce(NSRect.null) { $0.union($1) }
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: true) { _ in
            let centre = NSAffineTransform()
            centre.translateX(by: 7 - ink.midX, yBy: 7 - ink.midY)
            centre.concat()
            lean.concat()
            NSColor.black.set()
            [handle, cap, left, right].forEach { $0.fill() }
            NSGraphicsContext.current?.compositingOperation = .clear
            let sweep = NSBezierPath()
            sweep.lineWidth = 2.2
            sweep.lineCapStyle = .round
            sweep.move(to: NSPoint(x: -13, y: 13))
            sweep.curve(to: NSPoint(x: -3, y: 15.5), controlPoint1: NSPoint(x: -9.5, y: 15.5), controlPoint2: NSPoint(x: -7, y: 16))
            sweep.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
