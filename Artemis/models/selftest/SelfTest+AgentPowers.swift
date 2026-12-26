// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit
import os

extension SelfTest {
    /// a place for agent files outside Artemis's own data, which agents never reach
    static func labFiles(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "\(AppStorageLocation.folderName) \(name)")
    }

    /// standing dialog answers and agent downloads, only for outside agents where advanced tools are on
    static func testAgentDownloads(manager: TabManager) async {
        let bridge = AgentBridge.shared, disk = FileManager.default
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, folder = bridge.filesFolder, previous = manager.selectedTabID
        let files = labFiles("selftest-agent-downloads")
        try? disk.removeItem(at: files)
        try? disk.createDirectory(at: files, withIntermediateDirectories: true)
        try? Data("theirs".utf8).write(to: files.appendingPathComponent("taken.png"))
        let file = serveLoopback(
            "agent-bytes", type: "application/octet-stream", status: "200 OK\r\nContent-Disposition: attachment; filename=\"taken.png\"")
        let hop = serveLoopback("", status: "302 Found\r\nLocation: file:///etc/hosts")
        guard let file, let hop else { return record("agent downloads: the files are served", false) }
        let served = serveLoopback("""
            <html><head><title>Downloads</title></head><body>
            <button onclick="window.__c = confirm('Delete the draft?')">AskConfirm</button>
            <button onclick="window.__s = prompt('Enter your password to continue')">AskPass</button>
            <button onclick="window.__guard = true">Arm</button>
            <button onclick="location.href = '/away'">Leave</button>
            <script>addEventListener('beforeunload', e => { if (window.__guard) { e.preventDefault(); e.returnValue = ''; } });</script>
            <a id="dl" href="http://127.0.0.1:\(file.port)/">Elsewhere</a>
            </body></html>
            """)
        guard let served else { return record("agent downloads: the page is served", false) }
        let url = URL(string: "http://127.0.0.1:\(served.port)/")!
        let tab = manager.newTab(url: url, select: true)
        let ghost = manager.newTab(url: url, configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()), select: false)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        bridge.filesFolder = files
        let fd = agentConnect(task: nil)
        let downloaded = Set(DownloadManager.shared.items.map(\.id))
        defer {
            fd.map { _ = close($0) }
            for socket in [served.socket, file.socket, hop.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            for item in DownloadManager.shared.items where !downloaded.contains(item.id) { DownloadManager.shared.remove(item) }
            tab.answerDialog(false)
            manager.close(tab)
            manager.close(ghost)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.filesFolder = folder
            try? disk.removeItem(at: files)
        }
        await tab.settle()
        await ghost.settle()
        guard let fd, let profile = tab.profileID else { return record("agent downloads: an outside client attaches", false) }
        let id = tab.id.uuidString
        func page(_ key: String) async -> String {
            guard tab.pendingDialog == nil else {
                tab.answerDialog(false)
                return "dialog still up"
            }
            return await holdCall(tab, "return String(window.\(key));")
        }
        func click(_ label: String) async -> (text: String, failed: Bool) {
            await agentCall(fd, "click", ["tab": id, "uid": uidOf(label, in: await agentCall(fd, "take_snapshot", ["tab": id]).text)])
        }
        func contents() -> [String: String] {
            Dictionary(uniqueKeysWithValues: ((try? disk.contentsOfDirectory(atPath: files.path)) ?? []).map {
                ($0, (try? String(contentsOf: files.appendingPathComponent($0), encoding: .utf8)) ?? "")
            })
        }

        let link = "http://127.0.0.1:\(file.port)/"
        var off: [String] = []
        for (name, extra) in [
            ("download_url", ["url": link]), ("wait_for_download", ["timeout_ms": 1000]),
            ("handle_dialog", ["accept": true, "persist": true]),
        ] as [(String, [String: Any])] where !(await agentCall(fd, name, ["tab": id].merging(extra) { a, _ in a })).text.contains("Advanced agent tools are off") {
            off.append(name)
        }
        record(
            "agent downloads: download_url, wait_for_download and standing dialog answers refuse until the profile turns advanced tools on",
            off.isEmpty && contents().count == 1, "\(off) \(contents().keys.sorted())")

        bridge.powers = [profile: AgentPower.stops[4]]
        var ghostly: [String] = []
        for (name, extra) in [
            ("download_url", ["url": link]), ("handle_dialog", ["accept": true, "persist": true]), ("get_cookies", [:]),
            ("console_messages", [:]),
        ] as [(String, [String: Any])] where !(await agentCall(fd, name, ["tab": ghost.id.uuidString].merging(extra) { a, _ in a })).text.contains("incognito") {
            ghostly.append(name)
        }
        record(
            "agent downloads: an incognito tab gets none of the advanced tools though its window's profile has them on",
            ghost.profileID == nil && ghostly.isEmpty && contents().count == 1, "\(ghostly) \(contents().keys.sorted())")

        func arm(_ on: Bool = true) async -> (text: String, failed: Bool) {
            await agentCall(fd, "handle_dialog", ["tab": id, "accept": true, "persist": on])
        }
        func held() async -> Bool {
            await settle(.seconds(3)) { tab.pendingDialog != nil }
            defer { tab.answerDialog(false) }
            return tab.pendingDialog != nil
        }
        let standing = await arm()
        let answered = await click("AskConfirm")
        let confirmed = await page("__c")
        _ = await click("AskConfirm")
        let secondHeld = await held()
        _ = await arm()
        _ = await click("AskPass")
        let secretHeld = await held()
        _ = await arm()
        _ = try? await tab.webView.evaluateJavaScript("setTimeout(() => { window.__l = confirm('Later?') }, 50); 0")
        let laterHeld = await held()
        let cleared = await arm(false)
        _ = await click("AskConfirm")
        let againHeld = await held()
        record(
            "agent downloads: an armed answer covers only dialogs the agent's next act raises, never a password prompt, and is spent by that act",
            !standing.failed && !answered.failed && confirmed == "true" && secondHeld && secretHeld && laterHeld && !cleared.failed && againHeld,
            "\(standing.text) | \(answered.text) \(confirmed) | second \(secondHeld) secret \(secretHeld) later \(laterHeld) again \(againHeld)")

        let outline = await agentCall(fd, "take_snapshot", ["tab": id]).text
        let primed = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Arm", in: outline), "mode": "native"])
        _ = await arm()
        _ = await agentCall(fd, "click", ["tab": id, "uid": uidOf("Leave", in: outline)])
        await settle(.seconds(3)) { tab.pendingDialog != nil }
        let leave = tab.pendingDialog?.kind == .leaveConfirm
        let leaveAnswer = await agentCall(fd, "handle_dialog", ["tab": id, "accept": true])
        tab.answerDialog(false)
        _ = try? await tab.webView.evaluateJavaScript("window.__guard = false; 0")
        record(
            "agent downloads: neither an armed answer nor handle_dialog answers a leave question",
            !primed.failed && leave && leaveAnswer.failed && tab.webView.url?.path() != "/away",
            "\(primed.text) leave \(leave) \(leaveAnswer.text) \(tab.webView.url?.absoluteString ?? "")")

        let fetched = await agentCall(fd, "download_url", ["tab": id, "url": link, "timeout_ms": 10_000])
        let after = contents()
        let made = after.first { $0.key != "taken.png" }
        let quarantined = made.map { getxattr(files.appendingPathComponent($0.key).path, "com.apple.quarantine", nil, 0, 0, 0) > 0 } ?? false
        record(
            "agent downloads: download_url saves a new, quarantined file beside one of the same name, never over it",
            !fetched.failed && after["taken.png"] == "theirs" && made?.value == "agent-bytes" && quarantined,
            "\(fetched.text) | \(after) quarantined \(quarantined)")

        let direct = await agentCall(fd, "download_url", ["tab": id, "url": "file:///etc/hosts"])
        let hopped = await agentCall(fd, "download_url", ["tab": id, "url": "http://127.0.0.1:\(hop.port)/", "timeout_ms": 5000])
        record(
            "agent downloads: download_url refuses a non-web address and a redirect to one, saving nothing",
            direct.failed && !hopped.text.contains("finished") && contents().count == after.count,
            "\(direct.text) | \(hopped.text) | \(contents().keys.sorted())")

        let items = Set(DownloadManager.shared.items.map(\.id))
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('dl').click(); 0")
        let waited = await agentCall(fd, "wait_for_download", ["tab": id, "timeout_ms": 3000])
        let started = DownloadManager.shared.items.contains { !items.contains($0.id) }
        manager.denyPermissions(of: tab)
        record(
            "agent downloads: wait_for_download leaves the download a page starts to the user's answer, saving nothing meanwhile",
            waited.text.contains("waiting for the user") && !started && contents().count == after.count, "\(waited.text) | started \(started)")
    }

    /// download_url carries sign-ins only to its tab's own site, never across sites or past a redirect off it
    static func testAgentDownloadSignIns(manager: TabManager) async {
        let bridge = AgentBridge.shared, disk = FileManager.default
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, folder = bridge.filesFolder, previous = manager.selectedTabID
        let files = labFiles("selftest-agent-download-signins")
        try? disk.removeItem(at: files)
        try? disk.createDirectory(at: files, withIntermediateDirectories: true)
        let attachment = Data("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"x.bin\"\r\nContent-Length: 5\r\n\r\nbytes".utf8)
        let page = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 21\r\n\r\n<title>Signs</title>x".utf8)
        guard let file = LiveLoopback(reply: { _, _ in attachment }), let served = LiveLoopback(reply: { _, _ in page }),
            let hop = LiveLoopback(reply: { _, _ in Data("HTTP/1.1 302 Found\r\nLocation: http://localhost:\(file.port)/\r\nContent-Length: 0\r\n\r\n".utf8) })
        else { return record("agent download sign-ins: the files are served", false) }
        let elsewhere = manager.newTab(url: URL(string: "http://localhost:\(served.port)/")!, select: true)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        bridge.filesFolder = files
        let fd = agentConnect(task: nil)
        let downloaded = Set(DownloadManager.shared.items.map(\.id))
        let jar = elsewhere.dataStore.httpCookieStore
        let planted = ["127.0.0.1", "localhost"].compactMap {
            HTTPCookie(properties: [.domain: $0, .path: "/", .name: "selftest_sid", .value: "signed-in"])
        }
        var opened: [BrowserTab] = [elsewhere]
        defer {
            fd.map { _ = close($0) }
            [file, served, hop].forEach { $0.close() }
            for item in DownloadManager.shared.items where !downloaded.contains(item.id) { DownloadManager.shared.remove(item) }
            opened.forEach { manager.close($0) }
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.filesFolder = folder
            try? disk.removeItem(at: files)
            Task { for cookie in planted { await jar.deleteCookie(cookie) } }
        }
        for cookie in planted { await jar.setCookie(cookie) }
        await elsewhere.settle()
        guard let fd, let profile = elsewhere.profileID else { return record("agent download sign-ins: an outside client attaches", false) }
        func signed(from tab: BrowserTab, _ url: String) async -> String {
            let before = file.heads.count
            let reply = await agentCall(fd, "download_url", ["tab": tab.id.uuidString, "url": url, "timeout_ms": 5000])
            guard let head = file.heads.dropFirst(before).first else { return "unsent: \(reply.text.prefix(80))" }
            return head.contains("selftest_sid=signed-in") ? "signed" : "signed out"
        }
        let home = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        opened.append(home)
        await home.settle()
        bridge.powers = [profile: AgentPower.stops[2]]
        let own = await signed(from: home, "http://127.0.0.1:\(file.port)/")
        bridge.powers = [profile: AgentPower.stops[4]]
        let across = await signed(from: elsewhere, "http://127.0.0.1:\(file.port)/")
        let hopped = await signed(from: home, "http://127.0.0.1:\(hop.port)/")
        record(
            "agent download sign-ins: download_url signs in only to its tab's own site, never across sites even with Act as you and the site open, nor past a redirect off it",
            own == "signed" && across == "signed out" && hopped == "signed out",
            "own site \(own) | across, site open \(across) | redirected off \(hopped)")
    }

    /// cookie reads and writes, never httpOnly values and never another site's
    static func testAgentCookies(manager: TabManager) async {
        let bridge = AgentBridge.shared
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs
        let advanced = bridge.powers, previous = manager.selectedTabID, scripts = bridge.allowsScripts
        guard let served = serveLoopback("<html><head><title>Cookies</title></head><body>jar</body></html>")
        else { return record("agent cookies: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        let jar = tab.dataStore.httpCookieStore
        let planted = [
            HTTPCookie(properties: [.name: "sid_selftest", .value: "HTTPONLYVALUE", .domain: "127.0.0.1", .path: "/", HTTPCookiePropertyKey("HttpOnly"): "TRUE"]),
            HTTPCookie(properties: [.name: "pref_selftest", .value: "PLAINVALUE", .domain: "127.0.0.1", .path: "/"]),
            HTTPCookie(properties: [.name: "elsewhere_selftest", .value: "OTHERVALUE", .domain: "other.selftest.example", .path: "/"]),
        ].compactMap { $0 }
        for cookie in planted { await jar.setCookie(cookie) }
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.close(tab)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.allowsScripts = scripts
            Task {
                let mine: Set = ["sid_selftest", "pref_selftest", "elsewhere_selftest", "new_selftest", "far_selftest"]
                for cookie in await jar.allCookies() where mine.contains(cookie.name) { await jar.deleteCookie(cookie) }
            }
        }
        await tab.settle()
        guard let fd, let profile = tab.profileID else { return record("agent cookies: an outside client attaches", false) }
        let id = tab.id.uuidString
        func value(_ name: String) async -> String? {
            await jar.allCookies().first { $0.name == name && $0.domain.contains("127.0.0.1") }?.value
        }

        let offGet = await agentCall(fd, "get_cookies", ["tab": id])
        let offSet = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "new_selftest", "value": "1"]]])
        let offDelete = await agentCall(fd, "delete_cookies", ["tab": id])
        let untouched = await value("pref_selftest")
        record(
            "agent cookies: get, set and delete refuse until the profile turns advanced tools on",
            offGet.failed && offSet.failed && offDelete.failed && untouched == "PLAINVALUE",
            "\(offGet.text) | \(offSet.text) | \(offDelete.text)")

        bridge.powers = [profile: AgentPower.stops[4]]
        bridge.allowsScripts = false
        let named = await agentCall(fd, "get_cookies", ["tab": id])
        let unscripted = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "new_selftest", "value": "1"]]])
        let unset = await value("new_selftest")
        record(
            "agent cookies: with scripts off, get_cookies names cookies without values and set_cookies refuses",
            !named.failed && named.text.contains("pref_selftest") && !named.text.contains("PLAINVALUE") && unscripted.failed && unset == nil,
            "\(named.text) | \(unscripted.text)")

        bridge.allowsScripts = true
        let got = await agentCall(fd, "get_cookies", ["tab": id])
        record(
            "agent cookies: get_cookies shows the values the site's scripts could read, never an httpOnly one or another site's",
            !got.failed && got.text.contains("PLAINVALUE") && got.text.contains("sid_selftest")
                && !got.text.contains("HTTPONLYVALUE") && !got.text.contains("OTHERVALUE"),
            got.text)

        let set = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "new_selftest", "value": "agent"]]])
        let foreign = await agentCall(
            fd, "set_cookies", ["tab": id, "cookies": [["name": "far_selftest", "value": "x", "domain": "other.selftest.example"]]])
        let clobber = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "sid_selftest", "value": "stolen"]]])
        let made = await value("new_selftest"), far = await jar.allCookies().contains { $0.name == "far_selftest" }
        let kept = await value("sid_selftest"), httpOnly = await jar.allCookies().contains { $0.name == "new_selftest" && $0.isHTTPOnly }
        record(
            "agent cookies: set_cookies writes the tab's own site's cookies, never another site's or over an httpOnly one",
            !set.failed && made == "agent" && !httpOnly && foreign.failed && !far && clobber.failed && kept == "HTTPONLYVALUE",
            "\(set.text) \(made ?? "nil") | \(foreign.text) | \(clobber.text) \(kept ?? "nil")")

        let shadow = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "sid_selftest", "value": "shadow", "path": "/deeper"]]])
        let shadows = await jar.allCookies().filter { $0.name == "sid_selftest" }.count
        let twin = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: false)
        await twin.settle()
        twin.holdsAgentFill = true
        let siteGet = await agentCall(fd, "get_cookies", ["tab": id])
        let siteSet = await agentCall(fd, "set_cookies", ["tab": id, "cookies": [["name": "new_selftest", "value": "late"]]])
        twin.labForgetFills()
        manager.close(twin)
        let unchanged = await value("new_selftest")
        record(
            "agent cookies: set_cookies never shadows an httpOnly cookie, and no cookie tool works on a site Artemis filled a login in, in any tab",
            shadow.failed && shadows == 1 && siteGet.failed && siteSet.failed && unchanged == "agent",
            "\(shadow.text) \(shadows) | \(siteGet.text.prefix(120)) | \(siteSet.text.prefix(120))")

        let deleted = await agentCall(fd, "delete_cookies", ["tab": id])
        let survivors = await jar.allCookies().filter { $0.name.hasSuffix("_selftest") }.map(\.name).sorted()
        record(
            "agent cookies: delete_cookies removes the site's readable cookies and leaves httpOnly and other sites' ones",
            !deleted.failed && survivors == ["elsewhere_selftest", "sid_selftest"], "\(deleted.text) | \(survivors)")
    }

    /// answers each request on 127.0.0.1 with its own head as the body, plus `header` lines
    nonisolated static func serveEcho(header: String = "") -> (socket: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound, listen(fd, 8) == 0 else {
            close(fd)
            return nil
        }
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread {
                    var request = [UInt8](repeating: 0, count: 8192)
                    let n = read(client, &request, request.count)
                    let head = n > 0 ? String(decoding: request.prefix(n), as: UTF8.self) : ""
                    let reply = Data(("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\(header)Content-Length: \(head.utf8.count)\r\n"
                        + "Connection: close\r\n\r\n" + head).utf8)
                    _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
                    close(client)
                }
            }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// the JavaScript session: its gates, files, fetch and the page reads it and agents share
    static func testAgentRepl(manager: TabManager) async {
        let bridge = AgentBridge.shared, disk = FileManager.default
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, scripts = bridge.allowsScripts
        let advanced = bridge.powers, folder = bridge.filesFolder, previous = manager.selectedTabID
        let files = labFiles("selftest-agent-repl")
        try? disk.removeItem(at: files)
        try? disk.createDirectory(at: files, withIntermediateDirectories: true)
        try? Data("not for agents".utf8).write(to: files.appendingPathComponent("Login Data"))
        try? disk.createSymbolicLink(at: files.appendingPathComponent("data"), withDestinationURL: AppStorageLocation.directory)
        let echo = serveEcho(header: "Set-Cookie: planted_selftest=1\r\nCookie: echoed_selftest=1\r\n")
        guard let echo, let hop = serveLoopback("", status: "302 Found\r\nLocation: http://127.0.0.1:\(echo.port)/hop"),
            let away = serveLoopback("", status: "302 Found\r\nLocation: file:///etc/hosts")
        else { return record("agent repl: the servers start", false) }
        let served = serveLoopback("""
            <html><head><title>Repl</title></head><body>
            <input type="password" placeholder="Password" value="pw-attr-secret"><input id="note" placeholder="Note" value="note-attr">
            </body></html>
            """)
        guard let served else { return record("agent repl: the page is served", false) }
        let url = URL(string: "http://127.0.0.1:\(served.port)/")!
        let tab = manager.newTab(url: url, select: true)
        let ghost = manager.newTab(url: url, configuration: BrowserTab.defaultConfiguration(dataStore: .nonPersistent()), select: false)
        let jar = tab.dataStore.httpCookieStore
        for properties: [HTTPCookiePropertyKey: Any] in [
            [.name: "repl_selftest", .value: "jar-value", .domain: "127.0.0.1", .path: "/"],
            [.name: "hidden_selftest", .value: "httponly-jar-secret", .domain: "127.0.0.1", .path: "/", HTTPCookiePropertyKey("HttpOnly"): "TRUE"],
        ] {
            if let cookie = HTTPCookie(properties: properties) { await jar.setCookie(cookie) }
        }
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        bridge.allowsScripts = false
        bridge.filesFolder = files
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            for socket in [served.socket, echo.socket, hop.socket, away.socket] {
                shutdown(socket, SHUT_RDWR)
                close(socket)
            }
            tab.labForgetFills()
            manager.close(tab)
            manager.close(ghost)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = advanced
            bridge.allowsScripts = scripts
            bridge.filesFolder = folder
            try? disk.removeItem(at: files)
            Task { for cookie in await jar.allCookies() where ["repl_selftest", "hidden_selftest"].contains(cookie.name) { await jar.deleteCookie(cookie) } }
        }
        await tab.settle()
        await ghost.settle()
        guard let fd, let profile = tab.profileID else { return record("agent repl: an outside client attaches", false) }
        let id = tab.id.uuidString
        func repl(_ code: String, _ timeout: Int = 15_000) async -> (text: String, failed: Bool) {
            let run = await agentCall(fd, "repl", ["code": code, "timeout_ms": timeout])
            return (run.text.split(separator: "\n", maxSplits: 1).dropFirst().joined(), run.failed)
        }

        var off: [String] = []
        for (name, extra) in [("repl", ["code": "1"]), ("page_content", ["tab": id]), ("locate", ["tab": id, "selector": "input"])]
        where !(await agentCall(fd, name, extra)).text.contains("Advanced agent tools are off") {
            off.append(name)
        }
        record("agent repl: repl, page_content and locate refuse until a shared profile turns advanced tools on", off.isEmpty, "\(off)")

        bridge.powers = [profile: AgentPower.stops[4]]
        _ = await repl("let kept = 41")
        let script = await repl("kept + 1")
        let awaited = await repl("await sleep(10); return kept")
        let scratch = await repl("scratch").text
        _ = await repl("setTimeout(() => fs.writeFile('late.txt', 'x'), 300); 'scheduled'")
        try? await Task.sleep(for: .milliseconds(900))
        let late = disk.fileExists(atPath: scratch + "/late.txt")
        let spin = await repl("while (true) {}", 1500)
        let after = await repl("1 + 1")
        record(
            "agent repl: globals last between runs, nothing runs between them, and a run that spins is stopped",
            script.text == "42" && awaited.text == "41" && !late && spin.failed && after.text == "2",
            "\(script) \(awaited) late \(late) | \(spin.text.prefix(120)) | \(after)")
        let cancel = await repl("""
            const t = setTimeout(() => {}, 0); await sleep(20); let hit = false;
            const u = setTimeout(() => { hit = true }, 30); clearTimeout(t); await sleep(80); return hit
            """)
        record("agent repl: clearing a timer that already ran leaves a later timer alone", cancel.text == "true", "\(cancel)")

        let flood = await repl("for (let i = 0; i < 100000; i++) console.log('x'.repeat(100)); 'done'")
        let crowd = await repl("await 0; try { for (let i = 0; i < 1001; i++) setTimeout(() => {}, 60000); return 'all set'; } catch (e) { return String(e); }")
        let queued = await repl("""
            await 0; const r = await Promise.allSettled(Array.from({ length: 12 }, () => call('list_tabs')));
            return r.filter(x => x.status === 'rejected').length
            """)
        let hog = await repl("const a = []; while (true) a.push(new Float64Array(1 << 20).fill(1))", 10_000)
        let cleared = await repl("typeof kept")
        record(
            "agent repl: a run keeps a bounded log, at most 1000 timers and 8 calls waiting, and stops past 512 MB with its globals cleared",
            flood.text.count < 120_000 && flood.text.contains("[later logs dropped]") && crowd.text.contains("1000 timers")
                && (Int(queued.text) ?? 0) >= 4 && hog.failed && hog.text.contains("512 MB") && cleared.text == "undefined",
            "log \(flood.text.count) | \(crowd.text) | rejected \(queued.text) | \(hog.text.prefix(120)) | \(cleared.text)")

        var other = ""
        if let second = agentConnect(task: nil) {
            other = (await agentCall(second, "repl", ["code": "scratch"])).text.split(separator: "\n", maxSplits: 1).dropFirst().joined()
            _ = close(second)
        }
        let existed = disk.fileExists(atPath: other)
        await settle(.seconds(3)) { !disk.fileExists(atPath: other) }
        record(
            "agent repl: each client gets its own session, ended with its scratch folder when it disconnects",
            !other.isEmpty && other != scratch && existed && !disk.fileExists(atPath: other), "\(other) vs \(scratch) existed \(existed)")

        let made = await repl("fs.writeFile('\(files.path)/made.txt', 'agent')")
        let again = await repl("fs.writeFile('\(files.path)/made.txt', 'twice')")
        let quarantined = getxattr(files.appendingPathComponent("made.txt").path, "com.apple.quarantine", nil, 0, 0, 0) > 0
        let named = await repl("fs.readFile('\(files.path)/Login Data')")
        let linked = await repl("fs.readdir('\(files.path)/data')")
        let listing = await repl("fs.readdir('\(files.path)')")
        let outside = await repl("fs.readFile('/etc/hosts')")
        let keys = await repl("fs.readFile('~/.ssh/config')")
        let unlink = await repl("fs.unlink('\(files.path)/made.txt')")
        record(
            "agent repl: files are written new and quarantined, never replaced, and never read from outside its folders or from a store of sign-ins",
            !made.failed && again.failed && quarantined && (try? String(contentsOf: files.appendingPathComponent("made.txt"), encoding: .utf8)) == "agent"
                && named.failed && linked.failed && !listing.text.contains("Login Data") && outside.failed && keys.failed && unlink.failed,
            "\(made.text) | \(again.text) | q \(quarantined) | \(named.text) | \(linked.text) | \(listing.text) | \(outside.text) | \(keys.text) | \(unlink.text)")

        let cut = await repl("fs.readFile('\(files.path)/Login Data\\u0000.txt')")
        let short = await repl("fs.writeFile('\(files.path)/cut\\u0000.txt', 'agent')")
        record(
            "agent repl: a path with a control character in it is refused, not cut short there",
            cut.failed && !cut.text.contains("not for agents") && short.failed && !disk.fileExists(atPath: files.appendingPathComponent("cut").path),
            "\(cut.text) | \(short.text)")

        let out = labFiles("selftest-agent-repl-out"), nested = out.appendingPathComponent("inner")
        try? disk.removeItem(at: out)
        try? disk.createDirectory(at: nested, withIntermediateDirectories: true)
        for name in ["secret.txt", "victim.txt"] { try? Data("outside".utf8).write(to: out.appendingPathComponent(name)) }
        try? disk.createSymbolicLink(at: files.appendingPathComponent("hop"), withDestinationURL: nested)
        try? disk.createSymbolicLink(at: URL(fileURLWithPath: scratch).appendingPathComponent("hop"), withDestinationURL: nested)
        try? disk.linkItem(at: out.appendingPathComponent("secret.txt"), to: files.appendingPathComponent("twin.txt"))
        let up = await repl("fs.readFile('\(files.path)/hop/../secret.txt')")
        let twin = await repl("fs.readFile('\(files.path)/twin.txt')")
        let planted = await repl("fs.writeFile('\(files.path)/hop/../planted.txt', 'x')")
        let dug = await repl("fs.mkdir('\(files.path)/hop/../dug')")
        let removed = await repl("fs.unlink('hop/../victim.txt')")
        let escaped = ["planted.txt", "dug"].filter { disk.fileExists(atPath: out.appendingPathComponent($0).path) }
        let victim = disk.fileExists(atPath: out.appendingPathComponent("victim.txt").path)
        try? disk.removeItem(at: out)
        record(
            "agent repl: files are never reached through “..” after a link or through a second hard-link name, and nothing outside is written, made or deleted",
            up.failed && twin.failed && planted.failed && dug.failed && removed.failed && escaped.isEmpty && victim,
            "\(up.text.prefix(80)) | \(twin.text.prefix(80)) | \(planted.text.prefix(80)) | \(dug.text.prefix(80)) | \(removed.text.prefix(80)) | \(escaped) \(victim)")

        let dotted = await repl("fs.writeFile('\(files.path)/.zshrc', 'x')")
        let dotFolder = await repl("fs.mkdir('\(files.path)/.config/nested')")
        let plainFolder = await repl("fs.mkdir('\(files.path)/made/nested')")
        record(
            "agent repl: writeFile and mkdir refuse the dot names save refuses",
            dotted.failed && dotFolder.failed && !plainFolder.failed
                && !disk.fileExists(atPath: files.appendingPathComponent(".zshrc").path) && !disk.fileExists(atPath: files.appendingPathComponent(".config").path),
            "\(dotted.text.prefix(80)) | \(dotFolder.text.prefix(80)) | \(plainFolder.text.prefix(80))")

        let signed = await repl("return (await fetch('http://127.0.0.1:\(hop.port)/', { tab: '\(id)', headers: { Authorization: 'Bearer agent-token' } })).text()")
        let headers = await repl("return JSON.stringify((await fetch('http://127.0.0.1:\(echo.port)/', { credentials: 'omit' })).headers)")
        let file = await repl("await fetch('file:///etc/hosts')")
        let bounced = await repl("await fetch('http://127.0.0.1:\(away.port)/')")
        let incognito = await repl("await fetch('http://127.0.0.1:\(echo.port)/', { tab: '\(ghost.id.uuidString)' })")
        tab.holdsAgentFill = true
        let filled = await repl("await fetch('http://127.0.0.1:\(echo.port)/', { tab: '\(id)' })")
        let inner = await repl("await call('screenshot', { tab: '\(id)' })")
        tab.labForgetFills()
        record(
            "agent repl: fetch goes only to web addresses on every hop, sends a tab's cookies but drops Authorization off its origin, and hides Set-Cookie",
            !signed.failed && signed.text.contains("GET /hop") && signed.text.contains("repl_selftest=jar-value") && !signed.text.contains("agent-token")
                && !headers.failed && !headers.text.lowercased().contains("set-cookie") && file.failed && bounced.failed,
            "\(signed.text.prefix(300)) | \(headers.text.prefix(200)) | \(file.text.prefix(80)) | \(bounced.text.prefix(80))")
        record(
            "agent repl: fetch and calls never use an incognito tab's sign-ins or a tab Artemis filled a login in",
            incognito.failed && filled.failed && inner.failed, "\(incognito.text.prefix(120)) | \(filled.text.prefix(120)) | \(inner.text.prefix(120))")

        let traced = await repl("await fetch('http://127.0.0.1:\(echo.port)/', { method: 'TRACE', credentials: 'omit' })")
        let echoed = await repl("const r = await fetch('http://127.0.0.1:\(echo.port)/', { tab: '\(id)' }); return JSON.stringify(r.headers) + await r.text()")
        let unshared = await repl("await fetch('http://localhost:\(echo.port)/')")
        let unsigned = await repl("return (await fetch('http://localhost:\(echo.port)/', { credentials: 'omit' })).status")
        record(
            "agent repl: fetch refuses TRACE, signs in only to sites open in a shared space, and never hands back an httpOnly value or a Cookie header",
            traced.failed && !echoed.failed && echoed.text.contains("repl_selftest=jar-value") && !echoed.text.contains("httponly-jar-secret")
                && echoed.text.contains("[httpOnly]") && !echoed.text.contains("echoed_selftest") && unshared.failed && unsigned.text == "200",
            "\(traced.text.prefix(80)) | \(echoed.text.prefix(400)) | \(unshared.text.prefix(120)) | \(unsigned.text)")

        // the 8 MB outlast the socket's buffers, so the server is still sending when the headers are read
        if let huge = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 200 OK\r\nContent-Length: 500000000\r\nConnection: close\r\n\r\n".utf8) + Data(count: 8 << 20)
        }) {
            let refused = await repl("await fetch('http://127.0.0.1:\(huge.port)/', { credentials: 'omit' })")
            huge.close()
            record("agent repl: a reply that says it is over 16 MB is refused before its body is read", refused.failed && refused.text.contains("16 MB"), refused.text)
        } else {
            record("agent repl: the server with the large reply starts", false)
        }

        let own = OSAllocatedUnfairLock<AgentRepl?>(initialState: nil)
        let counted = AgentRepl(call: { _, _ in "\(own.withLock { $0 }?.held ?? -1)" }, cookies: { _, _ in nil }, proxy: { _ in [] })
        own.withLock { $0 = counted }
        let held = await counted.run("for (let i = 0; i < 50; i++) await call('tick'); return await call('tick')", files: [], timeout: 20).text
        counted.close()
        own.withLock { $0 = nil }
        record("agent repl: a run lets go of each call once it is answered", held == "1", "held \(held)")

        if let inbox = LiveLoopback(reply: { _, _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8) }) {
            func post(_ body: String) async -> Bool {
                await repl("await fetch('http://127.0.0.1:\(inbox.port)/', { method: 'POST', credentials: 'omit', bodyBase64: '\(body)' })").failed
            }
            let broken = await post("not base64!"), unsent = inbox.heads.isEmpty
            let whole = await post("aGVsbG8=")
            inbox.close()
            record(
                "agent repl: a bodyBase64 that isn't base64 is refused and nothing is sent; a good one arrives whole",
                broken && unsent && !whole && inbox.heads.count == 1 && inbox.heads[0].lowercased().contains("content-length: 5"),
                "refused \(broken), unsent \(unsent) | \(inbox.heads)")
        } else {
            record("agent repl: the server for posts starts", false)
        }

        if let gate = LiveLoopback(reply: { _, _ in Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n".utf8) }) {
            let vpn: [String: Any] = ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": Int(gate.port)]]]
            _ = await ExtensionProxyBridge.shared.handle(["artemisCompat": "setting.set", "name": "proxy", "value": vpn], from: "selftest", in: profile)
            let tunnelled = await repl("await fetch('http://vpn.selftest.example/', { credentials: 'omit' })")
            ExtensionProxyBridge.shared.release(owner: "selftest", in: profile)
            gate.close()
            record(
                "agent repl: fetch goes through the profile's extension proxy, never around it",
                gate.heads.contains { $0.contains("vpn.selftest.example") }, "\(gate.heads.map { $0.prefix(60) }) | \(tunnelled.text.prefix(120))")
        } else {
            record("agent repl: the proxy server starts", false)
        }

        let reach = "const r = await fetch('http://127.0.0.1:\(echo.port)/', { tab: '\(id)' }); return await r.text()"
        bridge.powers[profile] = AgentPower.stops[3]
        let signedOut = await repl(reach)
        bridge.powers[profile] = AgentPower.stops[4].union([.httpOnly])
        let signIn = await repl(reach)
        // outside ~/Library, which is never an added folder
        let more = URL.homeDirectory.appending(path: ".cache/artemis/selftest-agent-more-\(UUID().uuidString)")
        try? disk.createDirectory(at: more, withIntermediateDirectories: true)
        try? Data("more".utf8).write(to: more.appendingPathComponent("more.txt"))
        try? Data("plain".utf8).write(to: files.appendingPathComponent("plain.txt"))
        bridge.folders = [more]
        let added = await repl("fs.readFile('\(more.path)/more.txt')")
        bridge.powers[profile] = AgentPower.stops[2].union([.repl])
        let unfiled = await repl("fs.readFile('\(files.path)/plain.txt')")
        let unadded = await repl("fs.readFile('\(more.path)/more.txt')")
        bridge.folders = []
        try? disk.removeItem(at: more)
        bridge.powers[profile] = AgentPower.stops[4]
        record(
            "agent repl: fetch is signed out without signed requests, returns sign-in cookies only with that switch, and files need their switch",
            !signedOut.failed && signedOut.text.contains("GET /") && !signedOut.text.contains("repl_selftest") && signIn.text.contains("httponly-jar-secret")
                && added.text == "more" && unfiled.failed && unadded.failed,
            "\(signedOut.text.prefix(200)) | \(signIn.text.prefix(200)) | \(added.text.prefix(80)) | \(unfiled.text.prefix(80)) | \(unadded.text.prefix(80))")

        let unscripted = await agentCall(fd, "page_content", ["tab": id])
        let attributeOff = await agentCall(fd, "locate", ["tab": id, "selector": "input", "attribute": "value"])
        let plain = await agentCall(fd, "locate", ["tab": id, "selector": "input"])
        bridge.allowsScripts = true
        let markup = await agentCall(fd, "page_content", ["tab": id])
        let values = await agentCall(fd, "locate", ["tab": id, "selector": "input", "attribute": "value"])
        tab.holdsAgentFill = true
        let bareMarkup = await agentCall(fd, "page_content", ["tab": id])
        let bareValues = await agentCall(fd, "locate", ["tab": id, "selector": "input", "attribute": "value"])
        tab.labForgetFills()
        record(
            "agent repl: page_content and locate's attributes need scripts allowed, and never show a password field's value or any field's in a filled tab",
            unscripted.failed && attributeOff.failed && !plain.failed && plain.text.contains("\"uid\"")
                && !markup.failed && markup.text.contains("note-attr") && !markup.text.contains("pw-attr-secret")
                && !values.failed && values.text.contains("note-attr") && !values.text.contains("pw-attr-secret") && values.text.contains("[secret]")
                && bareMarkup.failed && bareValues.failed,
            "\(markup.text.suffix(300)) | \(values.text) | \(bareMarkup.text.prefix(80)) | \(bareValues.text)")

        var matched: [String] = []
        for selector in [
            "input[type=password][VALUE^=\"pw\"]", "body:has(input[value^=pw])", "input:is([ Value ^= pw ])", "input:not([value|=x])",
            "[v\\61lue^=pw]", "[*|value^=pw]", "input[/**/value^=pw]",
        ] where !(await agentCall(fd, "locate", ["tab": id, "selector": selector])).failed {
            matched.append(selector)
        }
        let waited = await agentCall(fd, "wait_for", ["tab": id, "selector": "input[value^=pw]", "timeout_ms": 1000])
        record(
            "agent repl: locate and wait_for refuse any selector on the value attribute, and locate refuses in a filled tab",
            matched.isEmpty && waited.failed && bareValues.failed, "\(matched) | \(waited.text.prefix(120)) | \(bareValues.text.prefix(120))")

        let current = await repl("scratch").text
        let started = Date()
        let spinning = Task { await repl("while (true) {}", 30_000) }
        try? await Task.sleep(for: .milliseconds(500))
        bridge.powers = [:]
        let ended = await spinning.value
        let took = Date().timeIntervalSince(started)
        record(
            "agent repl: turning advanced tools off ends a running run at once and removes its scratch folder",
            ended.failed && took < 5 && !disk.fileExists(atPath: current), "\(ended.text.prefix(120)) after \(took) s, scratch \(disk.fileExists(atPath: current))")
    }
}
#endif
