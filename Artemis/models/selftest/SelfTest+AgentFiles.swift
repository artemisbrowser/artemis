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
    static func testAgentFiles(manager: TabManager) async {
        let html = """
            <html><head><title>Files</title></head><body>
            <input type="file" aria-label="Attach">
            <a href="/get" download="report.txt">Get report</a>
            <a href="/swap" download="asked.txt" onclick="event.preventDefault(); document.getElementById('other').click()">Swap</a>
            <a id="other" href="/other" download="other.txt" hidden>Other</a>
            <script>
            document.querySelector('input').onchange = async e => window.__u = e.target.files[0].name + ':' + await e.target.files[0].text()
            </script>
            </body></html>
            """
        let bridge = AgentBridge.shared, core = BrowserCore.shared, disk = FileManager.default
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, folder = bridge.filesFolder, previous = manager.selectedTabID
        let files = labFiles("selftest-agent-files"), outside = labFiles("selftest-agent-outside.txt")
        let linked = labFiles("selftest-agent-linked"), planted = labFiles("selftest-agent-planted.txt")
        try? disk.removeItem(at: files)
        try? disk.createDirectory(at: files, withIntermediateDirectories: true)
        try? Data("hello upload".utf8).write(to: files.appendingPathComponent("hello.txt"))
        try? Data("not for agents".utf8).write(to: outside)
        try? disk.createSymbolicLink(at: files.appendingPathComponent("link.txt"), withDestinationURL: outside)
        guard let served = serveLoopback(html) else { return record("agent files: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.filesFolder = nil
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            while let index = core.permissionQueue.firstIndex(where: { $0.tabID == tab.id }) { core.permissionQueue.remove(at: index).answer(.deny) }
            manager.close(tab)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.filesFolder = folder
            try? disk.removeItem(at: files)
            try? disk.removeItem(at: outside)
            try? disk.removeItem(at: linked)
            try? disk.removeItem(at: planted)
        }
        await tab.settle()
        guard let fd, let profile = tab.profileID else { return record("agent files: an outside client attaches", false) }
        bridge.powers = [profile: AgentPower.stops[4]]
        let id = tab.id.uuidString
        func call(_ name: String, _ label: String, _ more: [String: Any] = [:]) async -> (text: String, failed: Bool) {
            let uid = uidOf(label, in: await agentCall(fd, "take_snapshot", ["tab": id]).text)
            let arguments: [String: Any] = ["tab": id, "uid": uid]
            return await agentCall(fd, name, arguments.merging(more) { $1 })
        }

        let unset = await call("upload_files", "Attach", ["files": ["hello.txt"]])
        bridge.filesFolder = files
        let link = await call("upload_files", "Attach", ["files": ["link.txt"]])
        let dots = await call("upload_files", "Attach", ["files": ["../selftest-agent-outside.txt"]])
        let two = await call("upload_files", "Attach", ["files": ["hello.txt", "hello.txt"]])
        let up = await call("upload_files", "Attach", ["files": ["hello.txt"]])
        await settle { await holdCall(tab, "return String(window.__u);") != "undefined" }
        let got = await holdCall(tab, "return String(window.__u);")
        record(
            "agent files: upload_files chooses only a file in the user's agent folder, never one reached through a link or .. out of it, and opens no picker",
            unset.failed && link.failed && dots.failed && two.failed && !up.failed && got == "hello.txt:hello upload" && !tab.isChoosingFile,
            "\(unset.text.prefix(90)) | \(link.text.prefix(90)) | \(dots.text.prefix(90)) | \(two.text.prefix(60)) | \(up.text) \(got)")

        let cut = await call("upload_files", "Attach", ["files": ["hello.txt\u{0}.png"]])
        record(
            "agent files: upload_files refuses a name with a control character in it",
            cut.failed && cut.text.contains("isn't a file of its own"), String(cut.text.prefix(90)))

        let saved = await call("download", "Get report")
        let listed = await agentCall(fd, "list_downloads", ["tab": id])
        let landed = disk.fileExists(atPath: files.appendingPathComponent("report.txt").path)
        let unasked = !core.permissionQueue.contains { $0.tabID == tab.id }
        let plain = await call("click", "Get report")
        let asked = core.permissionQueue.contains { $0.tabID == tab.id }
        record(
            "agent files: download saves a page's file into the agent folder unasked, once, and list_downloads reports it",
            !saved.failed && saved.text.contains("report.txt") && saved.text.contains("finished") && landed && unasked
                && listed.text.contains("report.txt") && asked && plain.text.contains("Next time, download works without asking"),
            "\(saved.text) | on disk \(landed) | asked \(!unasked) | \(listed.text) | then asked \(asked): \(plain.text.suffix(140))")

        while let index = core.permissionQueue.firstIndex(where: { $0.tabID == tab.id }) { core.permissionQueue.remove(at: index).answer(.deny) }
        try? disk.createSymbolicLink(at: linked, withDestinationURL: files)
        bridge.filesFolder = linked
        let viaLink = await call("upload_files", "Attach", ["files": ["hello.txt"]])
        bridge.filesFolder = disk.homeDirectoryForCurrentUser
        let atHome = await call("upload_files", "Attach", ["files": ["Library"]])
        bridge.filesFolder = files
        try? disk.linkItem(at: outside, to: files.appendingPathComponent("hard.txt"))
        let hard = await call("upload_files", "Attach", ["files": ["hard.txt"]])
        let copied = await call("upload_files", "Attach", ["files": ["hello.txt"]])
        try? Data("changed later".utf8).write(to: files.appendingPathComponent("hello.txt"))
        let reread = await holdCall(tab, "return await document.querySelector('input').files[0].text();")
        try? disk.removeItem(at: files.appendingPathComponent("report.txt"))
        try? disk.createSymbolicLink(at: files.appendingPathComponent("report.txt.download"), withDestinationURL: planted)
        let again = await call("download", "Get report")
        let wrote = disk.fileExists(atPath: planted.path)
        let swapped = await call("download", "Swap")
        let other = (try? disk.contentsOfDirectory(atPath: files.path))?.contains { $0.hasPrefix("other") } == true
        let askedOther = core.permissionQueue.contains { $0.tabID == tab.id }
        record(
            "agent files: tools refuse a folder that became a link or is the home folder and a hard-linked file, upload a private copy, never download through a link already at the name, and take no download but the clicked link's",
            viaLink.failed && atHome.failed && hard.failed && !copied.failed && reread == "hello upload"
                && !again.failed && again.text.contains("finished") && !wrote && swapped.failed && !other && askedOther,
            "\(viaLink.text.prefix(70)) | \(atHome.text.prefix(70)) | \(hard.text.prefix(70)) | \(copied.text.prefix(50)) '\(reread)' | \(again.text) wrote \(wrote) | \(swapped.text.prefix(80)) other \(other) asked \(askedOther)")

        while let index = core.permissionQueue.firstIndex(where: { $0.tabID == tab.id }) { core.permissionQueue.remove(at: index).answer(.deny) }
        let (sent, arrived) = await interruptedWrite()
        record("agent files: a write that a signal cuts short goes on to the end", sent && arrived, "said \(sent), whole \(arrived)")

        let uploads = AppStorageLocation.directory.appendingPathComponent("Agent uploads")
        let partials = AppStorageLocation.directory.appendingPathComponent("Agent downloads")
        let temporary = disk.temporaryDirectory.appendingPathComponent("Agent uploads")
        func count(_ folder: URL) -> Int { (try? disk.contentsOfDirectory(atPath: folder.path))?.count ?? 0 }
        try? disk.createDirectory(at: files.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try? Data("in a subfolder".utf8).write(to: files.appendingPathComponent("sub/inner.txt"))
        let nested = await call("upload_files", "Attach", ["files": ["sub/inner.txt"]])
        let inTemp = count(temporary)
        let kept = await call("upload_files", "Attach", ["files": ["hello.txt"]])
        let held = count(uploads), tempAfter = count(temporary)
        let slowly = #"<html><body><a href="/slow" download="slow.txt">Slow</a>\#(String(repeating: "<!-- padding -->", count: 400))</body></html>"#
        guard let slow = serveLoopback(slowly, trickle: 2) else { return record("agent files: the slow page is served", false) }
        defer {
            shutdown(slow.socket, SHUT_RDWR)
            close(slow.socket)
        }
        tab.load(URL(string: "http://127.0.0.1:\(slow.port)/")!)
        await tab.settle()
        let left = count(uploads)
        let slowUID = uidOf("Slow", in: await agentCall(fd, "take_snapshot", ["tab": id]).text)
        AgentSocket.writeAll(fd, AgentSocket.line(["call": ["id": 1, "name": "download", "arguments": ["tab": id, "uid": slowUID]]]))
        try? await Task.sleep(for: .seconds(1))
        let partialHere = (try? disk.contentsOfDirectory(atPath: files.path))?.contains { $0.hasPrefix("slow") } == true
        let partialAway = (try? disk.contentsOfDirectory(atPath: partials.path))?.contains { $0.hasSuffix(".download") } == true
        let slowSaved = await agentReply(fd)
        let landedSlow = disk.fileExists(atPath: files.appendingPathComponent("slow.txt").path)
        record(
            "agent files: no file name reaches into a subfolder, upload copies sit in Artemis's own folder until the page that took them is gone, and a download is written outside the agent folder until it is moved in whole",
            nested.failed && !kept.failed && held > 0 && tempAfter == inTemp && left == 0
                && !partialHere && partialAway && slowSaved.text.contains("finished") && landedSlow,
            "\(nested.text.prefix(80)) | \(kept.text.prefix(40)) held \(held) temp \(inTemp)→\(tempAfter) left \(left) | partial here \(partialHere) away \(partialAway) | \(slowSaved.text.prefix(80)) landed \(landedSlow)")
    }

    /// writes more than a pipe holds and signals the blocked writer, which cuts its write short
    @concurrent private nonisolated static func interruptedWrite() async -> (sent: Bool, arrived: Bool) {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return (false, false) }
        var quiet = sigaction(), before = sigaction()
        quiet.__sigaction_u.__sa_handler = { _ in }
        sigaction(SIGUSR2, &quiet, &before)
        defer { sigaction(SIGUSR2, &before, nil) }
        let data = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0) }), into = ends[1]
        let writer = OSAllocatedUnfairLock<UInt?>(initialState: nil), sent = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        Thread.detachNewThread {
            writer.withLock { $0 = UInt(bitPattern: pthread_self()) }
            let isWhole = AgentSocket.writeAll(into, data)
            sent.withLock { $0 = isWhole }
            close(into)
        }
        try? await Task.sleep(for: .milliseconds(300))
        if let thread = writer.withLock({ $0 }).flatMap({ pthread_t(bitPattern: $0) }) { pthread_kill(thread, SIGUSR2) }
        try? await Task.sleep(for: .milliseconds(100))
        let got = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true).readDataToEndOfFile()
        return (sent.withLock { $0 } == true, got == data)
    }

    /// the uid on the outline line naming `label`
    static func uidOf(_ label: String, in outline: String) -> String {
        outline.split(separator: "\n").first { $0.contains("\"\(label)\"") && $0.contains("uid=") }?.firstMatch(of: /uid=(e\d+)/).map { String($0.1) } ?? "missing"
    }

    /// one tool call through `Artemis mcp` as an agent launches it; the reply's text
    @concurrent nonisolated static func shimCall(_ name: String, via launcher: URL? = nil) async -> String {
        guard let reply = await shim("tools/call", ["name": name, "arguments": [String: Any]()], via: launcher) else { return "no reply" }
        let content = (reply["result"] as? [String: Any])?["content"] as? [[String: Any]]
        return content?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "\(reply)"
    }

    /// `method` sent to a fresh `Artemis mcp` after its handshake; the JSON-RPC reply.
    /// `launcher` is a shell that starts it as its child
    @concurrent nonisolated static func shim(_ method: String, _ params: [String: Any] = [:], via launcher: URL? = nil) async -> [String: Any]? {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = launcher ?? Bundle.main.executableURL
        process.arguments = launcher == nil ? ["mcp"] : ["-c", "\"$0\" mcp; true", Bundle.main.executablePath ?? ""]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let calls = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "Shim test"]]],
            ["jsonrpc": "2.0", "id": 2, "method": method, "params": params],
        ]
        for call in calls { input.fileHandleForWriting.write(AgentSocket.line(call)) }
        let killer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: killer)
        var data = Data(), reply: [String: Any]?
        while reply == nil, case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            data.append(chunk)
            reply = data.split(separator: 0x0A).compactMap { (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any] }
                .first { $0["id"] as? Int == 2 }
        }
        killer.cancel()
        process.terminate()
        return reply
    }

    static func testAgentSpriteClickThrough(manager: TabManager) async {
        let tab = manager.newTab(url: URL(string: "about:blank"), select: true)
        defer { manager.close(tab) }
        await tab.settle()
        tab.webView.loadHTMLString("<html><body style='height:2000px'>mark</body></html>", baseURL: URL(string: "https://sprite.selftest.example/"))
        await settle { (try? await tab.webView.evaluateJavaScript("document.body?.innerText")) as? String == "mark" }
        guard let window = tab.webView.window, let frame = window.contentView?.superview else {
            return record("agent activity: the agent's mark is over a page in a window", false)
        }
        let count = "return document.querySelectorAll('*').length + ' ' + Object.keys(window).length;"
        let listen = "window.__clicks = []; document.addEventListener('click', e => { __clicks.push(e.isTrusted); e.preventDefault(); e.stopImmediatePropagation(); }, true);"
        let before = (try? await tab.webView.callAsyncJavaScript(listen + count, contentWorld: .page)) as? String
        _ = try? await tab.webView.callAsyncJavaScript(AgentPage.library + "return A.aim('');", contentWorld: AgentPage.world)
        AgentSprite.aim(over: tab.webView, at: CGPoint(x: 40, y: 40))
        try? await Task.sleep(for: .milliseconds(AgentBridge.dwell))
        guard let sprite = AgentSprite.on(tab.webView), let face = sprite.subviews.first else {
            return record("agent activity: the agent's mark is over a page in a window", false)
        }
        let after = (try? await tab.webView.callAsyncJavaScript(count, contentWorld: .page)) as? String
        let point = face.convert(NSPoint(x: face.bounds.midX, y: face.bounds.midY), to: nil)
        let hit = frame.hitTest(frame.convert(point, from: nil))
        /// a window that isn't key spends the first click on taking focus, and a second lab can take it back
        var clicks = "", keyed: [Bool] = []
        for _ in 0..<3 where clicks.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            becomeKey(window)
            await settle { NSApp.isActive && window.isKeyWindow }
            var held = 0
            for _ in 0..<50 where held < 10 {
                held = NSApp.isActive && window.isKeyWindow ? held + 1 : 0
                try? await Task.sleep(for: .milliseconds(40))
            }
            keyed.append(held >= 10)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            await settle(.seconds(2)) {
                clicks = (try? await tab.webView.callAsyncJavaScript("return String(__clicks);", contentWorld: .page)) as? String ?? ""
                return !clicks.isEmpty
            }
        }
        record(
            "agent activity: the agent's mark is nowhere in the page, and the user's click on it reaches the page",
            before == after && hit.map { !$0.isDescendant(of: sprite) && $0.isDescendant(of: tab.webView) } == true && clicks == "true",
            "\(before ?? "nil") \(after ?? "nil") \(hit.map { "\(type(of: $0))" } ?? "nil") \(clicks) key \(keyed)")
    }
}
#endif
