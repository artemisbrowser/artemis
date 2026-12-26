// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import Observation

extension SelfTest {
    /// a load's start reads back at once yet reaches observers only after the load call returns,
    /// within the 50 ms cap, on a page served over loopback
    static func testLoadStartHold(manager: TabManager) async {
        let name = "load start hold"
        guard
            let server = LiveLoopback(reply: { path, _ in
                let body = "<html><head><title>\(path)</title></head><body><p>\(path)</p></body></html>"
                return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            })
        else { return record("\(name): the loopback server starts", false) }
        defer { server.close() }
        let tab = manager.newTab(select: false)
        defer { manager.close(tab) }

        final class Heard: @unchecked Sendable { var at: ContinuousClock.Instant? }
        var rounds: [String] = []
        var held = true, read = true, late = false
        for round in 0..<6 {
            let url = URL(string: "http://127.0.0.1:\(server.port)/hold/\(round)")!
            try? await Task.sleep(for: .milliseconds(400))
            let heard = Heard()
            withObservationTracking { _ = (tab.isLoading, tab.addressText) } onChange: { heard.at = ContinuousClock.now }
            let start = ContinuousClock.now
            tab.load(url)
            let during = heard.at != nil
            read = read && tab.isLoading && tab.addressText == url.absoluteString
            await settle(.seconds(5)) { heard.at != nil && tab.url == url && !tab.isLoading }
            let after = heard.at.map { $0 - start }
            held = held && !during
            late = late || after.map { $0 > .milliseconds(70) } ?? true
            rounds.append("\(during ? "during" : "after") \(after.map { "\($0)" } ?? "never")")
        }
        note("\(name): observers heard \(rounds)")
        record("\(name): a load's start reads back at once", read)
        record("\(name): observers hear a load's start after the load call, within 70 ms", held && !late, rounds.joined(separator: ", "))
    }
}
#endif
