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
    /// an outside client's reading tools on a visible tab: snapshot options, same-site frames, waits,
    /// screenshot forms and the page's HTTP status
    static func testAgentTools(manager: TabManager) async {
        let page = """
            <html><head><title>Tools</title></head><body>
            <h1>Tools page</h1><p>Plain paragraph one.</p><p>Plain paragraph two.</p>
            <form><label>Name <input name=name></label><button type=button>Go</button></form>
            <section aria-label="Panel"><button>Inner</button><p>Panel text</p></section>
            <iframe srcdoc="<label>Frame field <input name=ff></label><button onclick=&quot;document.title='framed'&quot;>Frame button</button>"></iframe>
            <div id=out></div><p id=spin>Spinning wheel</p><div style="height:3000px"></div>
            </body></html>
            """
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, previous = manager.selectedTabID
        guard let served = serveLoopback(page), let missing = serveLoopback("<html><body>gone</body></html>", status: "404 Not Found") else {
            return record("agent tools: the pages are served", false)
        }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            for socket in [served.socket, missing.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            for opened in manager.currentSpace.tabs where opened === tab || opened.url?.port == Int(missing.port) { manager.close(opened) }
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
        }
        await tab.settle()
        guard let fd else { return record("agent tools: an outside client attaches", false) }
        let id = tab.id.uuidString
        func inPage(_ script: String) async -> Double {
            (try? await tab.webView.callAsyncJavaScript(script, contentWorld: .page)) as? Double ?? 0
        }

        let full = await agentCall(fd, "take_snapshot", ["tab": id]).text
        let controls = await agentCall(fd, "take_snapshot", ["tab": id, "interactive": true]).text
        let scoped = await agentCall(fd, "take_snapshot", ["tab": id, "uid": uidOf("Panel", in: full)]).text
        let budget = await agentCall(fd, "take_snapshot", ["tab": id, "max_chars": 200]).text
        record(
            "agent tools: a snapshot can hold only the controls, one element's part, or a set budget, and says when it is cut",
            !controls.contains("- text ") && controls.contains("button \"Go\"") && controls.count < full.count
                && scoped.contains("Panel text") && scoped.contains("\"Inner\"") && !scoped.contains("\"Go\"")
                && budget.count < full.count && budget.contains("truncated"),
            "full \(full.count) controls \(controls.count) scoped \(scoped.count) budget \(budget.count) chars | \(scoped)")

        _ = await agentCall(fd, "take_snapshot", ["tab": id])
        _ = await holdCall(tab, "document.getElementById('out').append(Object.assign(document.createElement('p'), { textContent: 'Added line' })); return '';")
        let changed = await agentCall(fd, "take_snapshot", ["tab": id, "diff": true]).text
        let same = await agentCall(fd, "take_snapshot", ["tab": id, "diff": true]).text
        record(
            "agent tools: a diff snapshot gives only the lines changed since this client's last one of the page, or says nothing changed",
            changed.split(separator: "\n").contains { $0.hasPrefix("+ ") && $0.contains("text \"Added line\"") }
                && !changed.contains("Plain paragraph one") && same.contains("No changes") && !same.contains("Plain paragraph one"),
            "\(changed) | \(same)")

        let framed = await agentCall(fd, "take_snapshot", ["tab": id]).text
        let filled = await agentCall(fd, "fill", ["tab": id, "uid": uidOf("Frame field", in: framed), "value": "hello"])
        let clicked = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Frame button", in: framed)])
        let inside = await holdCall(tab, "const d = document.querySelector('iframe').contentDocument; return d.title + ' ' + d.querySelector('input').value;")
        record(
            "agent tools: a same-site frame's controls are in the snapshot and take fills and clicks",
            !filled.failed && !clicked.failed && inside == "framed hello", "\(inside) | \(filled.text) | \(clicked.text)")

        var lags: [Double] = []
        for n in 0..<7 {
            _ = await holdCall(tab, "setTimeout(() => { document.getElementById('out').append(' late-\(n) '); window.__at = Date.now(); }, 300); return '';")
            let reply = await agentCall(fd, "wait_for", ["tab": id, "text": "late-\(n)", "timeout_ms": 5000])
            let now = Date().timeIntervalSince1970 * 1000
            let at = await inPage("return window.__at ?? 0;")
            if !reply.failed, at > 0 { lags.append(now - at) }
        }
        lags.sort()
        record(
            "agent tools: wait_for returns within 50 ms of the text arriving, at the median of seven",
            lags.count == 7 && lags[3] < 50, "ms \(lags.map { Int($0) })")
        _ = await holdCall(tab, "setTimeout(() => { document.getElementById('spin').remove(); window.__gone = Date.now(); }, 300); return '';")
        let gone = await agentCall(fd, "wait_for", ["tab": id, "text": "Spinning wheel", "gone": true, "timeout_ms": 5000])
        let goneAt = await inPage("return window.__gone ?? 0;")
        record("agent tools: wait_for with gone waits until the text has left the page", !gone.failed && goneAt > 0, "\(gone.text) \(goneAt)")

        func image(_ arguments: [String: Any]) async -> (mime: String, size: CGSize, bytes: Int) {
            AgentSocket.writeAll(fd, AgentSocket.line(["call": ["id": 1, "name": "screenshot", "arguments": arguments.merging(["tab": id]) { $1 }]]))
            let reply = (try? JSONSerialization.jsonObject(with: await agentLine(fd))) as? [String: Any]
            let result = (reply?["result"] as? [String: Any])?["result"] as? [String: Any]
            let part = (result?["content"] as? [[String: Any]])?.first
            let encoded = part?["data"] as? String ?? ""
            let size = Data(base64Encoded: encoded).flatMap(NSBitmapImageRep.init(data:)).map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
            return (part?["mimeType"] as? String ?? "", size ?? .zero, encoded.count)
        }
        let png = await image([:]), jpeg = await image(["format": "jpeg", "quality": 60])
        let crop = await image(["uid": uidOf("Go", in: framed)]), whole = await image(["full_page": true])
        record(
            "agent tools: a screenshot can be a smaller JPEG, one element, or the whole page",
            png.mime == "image/png" && jpeg.mime == "image/jpeg" && jpeg.bytes < png.bytes
                && crop.size.width > 0 && crop.size.width < png.size.width / 4 && whole.size.height > png.size.height * 2,
            "png \(png.bytes)B \(png.size) jpeg \(jpeg.bytes)B \(jpeg.size) crop \(crop.size) full \(whole.size)")

        let opened = await agentCall(fd, "open_tab", ["space": manager.currentSpace.id.uuidString, "url": "http://127.0.0.1:\(missing.port)/"])
        let reloaded = await agentCall(fd, "navigate", ["tab": id, "action": "reload"])
        record(
            "agent tools: open_tab and navigate say the page's HTTP status",
            opened.text.contains("\"status\" : 404") && reloaded.text.contains("\"status\" : 200"), "\(opened.text) | \(reloaded.text)")
    }
}
#endif
