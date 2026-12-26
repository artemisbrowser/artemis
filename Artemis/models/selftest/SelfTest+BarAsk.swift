// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Observation
import WebKit

extension SelfTest {
    /// a typed address's load is asked about by WebKit before the ⌘L bar starts to close, so the ask
    /// never waits on the closing bar's render; notes when typed loads start and first paint
    static func testBarAsk(manager: TabManager) async {
        let name = "bar ask"
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("\(name): the window is up", false) }
        let heavy = String(repeating: "<div class=row><p>Some words in a paragraph</p><a href=#x>a link</a><span>more</span></div>", count: 12000)
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = "<html><head><title>\(path)</title></head><body><p>\(path)</p>\(path.hasPrefix("/heavy") ? heavy : "")</body></html>"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            })
        else { return record("\(name): the loopback server starts", false) }
        defer { server.close() }
        let base = "http://127.0.0.1:\(server.port)/"
        let tab = manager.newTab(url: URL(string: base + "light/0")!, select: true)
        defer { manager.close(tab) }
        await tab.settle()
        func timing() async -> [String: Double] {
            let js = """
                JSON.stringify((() => { const p = performance.getEntriesByType('paint').find(e => e.name === 'first-contentful-paint')
                  return { o: performance.timeOrigin, fcp: p ? p.startTime : -1 } })())
                """
            let text = (try? await tab.webView.evaluateJavaScript(js)) as? String ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Double] ?? [:]
        }
        var failures: [String] = []
        for kind in ["light", "heavy"] {
            var navs: [Double] = [], paints: [Double] = []
            for round in 1...6 {
                let url = URL(string: base + "\(kind)/\(round)")!
                window.makeFirstResponder(tab.webView)
                await settle(.seconds(2)) { !manager.isCommandBarVisible && manager.addressBarOrigin == nil }
                // a bar up without the keyboard takes it on a second ⌘L
                for _ in 0..<2 where !(window.firstResponder is NSTextView) {
                    manager.editAddress()
                    await settle(.seconds(2)) { manager.isCommandBarVisible && window.firstResponder is NSTextView }
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard let field = window.firstResponder as? NSTextView else {
                    failures.append("\(kind) \(round): no field")
                    continue
                }
                field.selectAll(nil)
                field.insertText(url.absoluteString, replacementRange: field.selectedRange())
                try? await Task.sleep(for: .milliseconds(700))
                let asked = Asked()
                withObservationTracking { _ = manager.isCommandBarVisible } onChange: {
                    MainActor.assumeIsolated {
                        let events = (tab.loadTrace?.lines ?? []).map { $0.dropFirst(13) }
                        asked.first = (events.lastIndex { $0.hasPrefix("action ") } ?? -1) > (events.lastIndex { $0.hasPrefix("load ") } ?? .max)
                    }
                }
                let epoch = Date().timeIntervalSince1970 * 1000
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                        isARepeat: false, keyCode: 36
                    ).map { NSApp.postEvent($0, atStart: false) }
                }
                await settle(.seconds(10)) { tab.url == url && !tab.isLoading && !manager.isCommandBarVisible }
                var page: [String: Double] = [:]
                for _ in 0..<20 where (page["fcp"] ?? -1) < 0 {
                    page = await timing()
                    if (page["fcp"] ?? -1) < 0 { try? await Task.sleep(for: .milliseconds(50)) }
                }
                guard tab.url == url, let o = page["o"], o > epoch, let fcp = page["fcp"], fcp >= 0 else {
                    failures.append("\(kind) \(round): at \(tab.url?.absoluteString ?? "none"), \(page)")
                    continue
                }
                if !asked.first { failures.append("\(kind) \(round): the bar closed before the ask") }
                navs.append(o - epoch)
                paints.append(o - epoch + fcp)
            }
            let median = { (values: [Double]) in values.isEmpty ? -1 : values.sorted()[values.count / 2] }
            note(String(format: "\(name): typed \(kind) page: nav start %.1f, first paint %.1f ms (medians of %d)", median(navs), median(paints), navs.count))
        }
        record(
            "\(name): WebKit's ask about a typed address is answered before the bar closes, and the page lands and paints",
            failures.isEmpty, failures.joined(separator: "; "))
    }

    private final class Asked: @unchecked Sendable { var first = false }
}
#endif
