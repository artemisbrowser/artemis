// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// a load too quick to show the bar renders the hidden bar once per change of its target,
    /// with no animation frames between, on a page served over loopback
    static func testLoadBarHidden(manager: TabManager) async {
        let name = "load bar hidden"
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = "<html><head><title>\(path)</title></head><body><p>\(path)</p></body></html>"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            })
        else { return record("\(name): the loopback server starts", false) }
        defer { server.close() }
        let tab = manager.newTab(select: false)
        defer { manager.close(tab) }

        let hosting = Counting(rootView: PageLoadBar(tab: tab, accent: .blue).frame(width: 300, height: 8, alignment: .top))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 8)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        var renders: [Int] = []
        for round in 0..<8 {
            let url = URL(string: "http://127.0.0.1:\(server.port)/light/\(round)")!
            try? await Task.sleep(for: .milliseconds(600))
            hosting.layouts = 0
            let start = ContinuousClock.now
            tab.load(url)
            await settle(.seconds(5)) { tab.url == url && !tab.isLoading }
            // a load slower than the reveal delay shows the bar, which then animates by design
            guard ContinuousClock.now - start < PageLoadBar.revealDelay - .milliseconds(30) else {
                note("\(name): round \(round) took \(ContinuousClock.now - start), left out")
                continue
            }
            try? await Task.sleep(for: .milliseconds(500))
            renders.append(hosting.layouts)
        }
        let median = renders.sorted().dropFirst(renders.count / 2).first ?? -1
        note("\(name): hidden bar renders per quick load \(renders)")
        record(
            "\(name): a load too quick to show the bar renders it only when its target changes",
            renders.count >= 4 && median <= 8, "median \(median) over \(renders.count)")
    }

    private final class Counting<Content: View>: NSHostingView<Content> {
        var layouts = 0
        override func layout() {
            layouts += 1
            super.layout()
        }
    }
}
#endif
