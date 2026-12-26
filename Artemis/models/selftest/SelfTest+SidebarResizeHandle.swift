// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// a real, grabbable resize handle exists in the live window where the sidebar ends:
    /// with a flush card, the overlay straddling the seam
    static func testSidebarResizeHandle() async {
        guard let window = mainWindow() else {
            record("resize: browser window found", false)
            return
        }
        func handles(in view: NSView) -> [NSView] {
            var found: [NSView] = []
            if String(describing: type(of: view)).contains("HandleView") { found.append(view) }
            for child in view.subviews { found += handles(in: child) }
            return found
        }
        guard let root = window.contentView else { return }
        let rim = UserDefaults.standard.object(forKey: WindowChrome.edgeInsetKey)
        UserDefaults.standard.set(0.0, forKey: WindowChrome.edgeInsetKey)
        defer {
            if let rim { UserDefaults.standard.set(rim, forKey: WindowChrome.edgeInsetKey) } else {
                UserDefaults.standard.removeObject(forKey: WindowChrome.edgeInsetKey)
            }
        }
        await settle { handles(in: root).contains { $0.bounds.width >= 12 } }
        let found = handles(in: root)
        let frames = found.map { $0.convert($0.bounds, to: nil) }
        for frame in frames {
            note("resize: handle at x=\(Int(frame.minX)) width=\(Int(frame.width))")
        }
        let grabbable = frames.filter {
            $0.width >= WindowChrome.minGrabWidth && $0.height > 100
        }
        record(
            "resize: a grabbable handle exists at any rim",
            !grabbable.isEmpty,
            "\(found.count) handles, \(grabbable.count) grabbable, rim \(WindowChrome.edgeInset)")

        // and it has to be at the sidebar's edge, not stranded somewhere else
        let sidebarWidth = UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 250
        guard let handle = grabbable.first else { return }
        // it covers the seam itself, not just the page side: the sidebar's own edge is where
        // the hand goes
        record(
            "resize: the handle covers the seam from both sides",
            handle.minX < sidebarWidth && handle.maxX > sidebarWidth,
            "handle \(Int(handle.minX))…\(Int(handle.maxX)) vs edge \(Int(sidebarWidth))")
        record(
            "resize: the target is big enough to find",
            handle.width >= 12, "\(Int(handle.width))pt wide")

        // with a flush card the strip lies over the web view, and whichever view answers a
        // click there gets the drag: ask the window, on the seam and a few points either side
        func hitName(_ offset: CGFloat) -> String {
            let probe = NSPoint(x: sidebarWidth + offset, y: handle.midY)
            return root.hitTest(root.convert(probe, from: nil)).map { String(describing: type(of: $0)) } ?? "nothing"
        }
        await settle { hitName(0).contains("HandleView") }
        for offset in [-4.0, 0, 4] {
            record("resize: a click \(Int(offset))pt from the seam grabs the handle", hitName(offset).contains("HandleView"), hitName(offset))
        }

        // grabbed off-centre, the edge moves by the pointer's travel and no more
        guard let grip = found.first(where: { $0.convert($0.bounds, to: nil) == handle }) else { return }
        let stored = UserDefaults.standard.object(forKey: "sidebarWidth")
        let travel: CGFloat = sidebarWidth > 300 ? -20 : 20
        func press(_ type: NSEvent.EventType, at x: CGFloat) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: handle.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let grab = handle.minX + 1
        guard let down = press(.leftMouseDown, at: grab), let drag = press(.leftMouseDragged, at: grab + travel),
            let up = press(.leftMouseUp, at: grab + travel)
        else { return }
        grip.mouseDown(with: down)
        grip.mouseDragged(with: drag)
        let midDrag = UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 250
        grip.mouseUp(with: up)
        let dragged = UserDefaults.standard.double(forKey: "sidebarWidth")
        if let stored { UserDefaults.standard.set(stored, forKey: "sidebarWidth") } else {
            UserDefaults.standard.removeObject(forKey: "sidebarWidth")
        }
        record(
            "resize: a drag grabbed off-centre moves the edge by the pointer's travel",
            abs(dragged - (sidebarWidth + travel)) <= 0.5 && dragged == dragged.rounded(),
            "\(sidebarWidth) → \(dragged)")
        record("resize: the width is stored once, as the drag ends", midDrag == sidebarWidth, "\(midDrag) mid-drag")

        func storedWidth() -> Double { UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 250 }
        let spoken = grip.isAccessibilityElement() && grip.accessibilityRole() == .splitter
        // the width the strip itself holds, which a default written behind it reaches a turn later
        let before = grip.accessibilityValue() as? Double ?? -1
        _ = grip.accessibilityPerformIncrement()
        let wider = storedWidth()
        _ = grip.accessibilityPerformDecrement()
        let back = storedWidth()
        for _ in 0..<12 { _ = grip.accessibilityPerformIncrement() }
        let widest = storedWidth()
        if let stored { UserDefaults.standard.set(stored, forKey: "sidebarWidth") } else {
            UserDefaults.standard.removeObject(forKey: "sidebarWidth")
        }
        let step = SidebarResizeHandle.step
        record(
            "resize: VoiceOver finds the strip as a splitter named for the sidebar, and its steps move the edge up to the widest",
            spoken && grip.accessibilityLabel() == "Resize sidebar" && wider == min(before + step, 450)
                && back == max(wider - step, 160) && widest == 450,
            "splitter \(spoken), \(grip.accessibilityLabel() ?? "no label"), \(before) → \(wider) → \(back), widest \(widest)")
        let empty = found.filter { $0.bounds.isEmpty }
        record(
            "resize: a strip with no room is not spoken", empty.allSatisfy { !$0.isAccessibilityElement() },
            "\(empty.count) with no room")

        // a 10 x 300 strip whose scroller thumb covers x 4 and on, from 40 to 100 down from the top
        let strip = NSRect(x: 0, y: 0, width: 10, height: 300)
        let host = NSHostingView(
            rootView: SidebarResizeHandle(
                width: .constant(250), dragged: .constant(nil), range: 100...400, scrollerThumb: { CGRect(x: 4, y: 40, width: 12, height: 60) }))
        host.frame = strip
        let lone = NSWindow(contentRect: strip, styleMask: [.borderless], backing: .buffered, defer: false)
        lone.contentView = host
        lone.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        lone.orderFront(nil)
        defer { lone.orderOut(nil) }
        await settle { !handles(in: host).isEmpty }
        func grabs(_ x: CGFloat, _ y: CGFloat) -> Bool {
            host.hitTest(NSPoint(x: x, y: y)).map { String(describing: type(of: $0)).contains("HandleView") } ?? false
        }
        record("resize: the strip gives way to the scroller's thumb", !grabs(6, 230) && !grabs(9, 201) && !grabs(5, 259))
        record("resize: the strip still grabs beside, above and below the thumb", grabs(2, 230) && grabs(6, 270) && grabs(6, 190))
    }
}
#endif
