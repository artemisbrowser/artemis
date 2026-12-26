// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    private struct SearchFieldProbe: View {
        @State private var query = ""
        var body: some View { SettingsSearchField(prompt: "Search", text: $query).frame(width: 220).padding(40) }
    }

    /// a letter that arrives with the click that focuses the field; the panel stays off screen and takes no focus
    static func testSearchFieldFirstLetter() async {
        let panel = NSPanel(
            contentRect: NSRect(x: -6000, y: 200, width: 300, height: 110), styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        func field(in view: NSView) -> NSSearchField? {
            view as? NSSearchField ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        var kept: [String] = []
        for _ in 0..<5 {
            let content = NSHostingView(rootView: SearchFieldProbe())
            panel.contentView = content
            panel.orderBack(nil)
            await settle { field(in: content) != nil }
            guard let search = field(in: content) else { break }
            try? await Task.sleep(for: .milliseconds(150))
            let middle = search.convert(CGPoint(x: search.bounds.midX, y: search.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            // `settle` looks every 40 ms: by then the redraw the letter has to survive is over
            for _ in 0..<1000 where !(panel.firstResponder is NSTextView) { try? await Task.sleep(for: .milliseconds(1)) }
            (panel.firstResponder as? NSTextView)?.insertText("t", replacementRange: NSRange(location: NSNotFound, length: 0))
            try? await Task.sleep(for: .milliseconds(300))
            kept.append(search.stringValue)
        }
        record("settings search: a letter typed as a search field gains focus stays", kept == Array(repeating: "t", count: 5), "\(kept)")
    }
}
#endif
