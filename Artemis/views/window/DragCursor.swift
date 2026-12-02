// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// the pointer for a drag the app tracks itself: the closed hand for anything carried, a resize arrow for an edge.
/// it holds over whatever the pointer crosses and lets go when the button comes up; meanwhile no view can change it
enum DragCursor {
    private static var held: NSCursor?
    private static var monitor: Any?
    private static weak var window: NSWindow?

    static func hold(_ cursor: NSCursor = .closedHand) {
        held = cursor
        claim()
        guard monitor == nil else { return }
        window = NSApp.currentEvent?.window ?? NSApp.keyWindow
        window?.disableCursorRects()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .mouseMoved, .leftMouseUp, .cursorUpdate]) { event in
            switch event.type {
            case .leftMouseUp: DispatchQueue.main.async(execute: release)
            case .cursorUpdate:
                claim()
                return nil
            default: claim()
            }
            return event
        }
    }

    /// views under the pointer set their own cursor on the same event, so it is set again once that is through
    static func claim(_ cursor: NSCursor, while holds: @escaping () -> Bool) {
        if holds() { cursor.set() }
        DispatchQueue.main.async { if holds() { cursor.set() } }
    }

    private static func claim() {
        if let cursor = held { claim(cursor) { held === cursor } }
    }

    private static func release() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        window?.enableCursorRects()
        window?.resetCursorRects()
        window = nil
        guard held != nil else { return }
        held = nil
        NSCursor.arrow.set()
    }
}
