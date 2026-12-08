// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

/// `ARTEMIS_LOADBAR_URLS=<file>`: each url (one a line) loads, sleeps and wakes, shown and behind;
/// `ARTEMIS_LOADBAR_LAUNCH=seed` saves them as the session and quits, `restore` shows each restored tab, `stress` runs redirects, stops, history, 204s, workers, a killed process and twelve tabs on loopback.
/// Timings, with the load trace of slow or stuck ones, go to artemis-loadbar-probe.log
extension SelfTest {
    static var isLoadBarProbeRequested: Bool { ProcessInfo.processInfo.environment["ARTEMIS_LOADBAR_URLS"] != nil }

    static func runLoadBarProbe(manager: TabManager) async {
        try? await Task.sleep(for: .seconds(3))
        let file = AppStorageLocation.devFile("artemis-loadbar-probe", "log")
        var out: [String] = ["load bar probe \(Date())"]
        func flush() { try? out.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        let list = ProcessInfo.processInfo.environment["ARTEMIS_LOADBAR_URLS"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        let urls = list.split(separator: "\n").compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let rounds = Int(ProcessInfo.processInfo.environment["ARTEMIS_LOADBAR_ROUNDS"] ?? "") ?? 2
        let start = Date()
        func at() -> String { String(format: "%7.2f", Date().timeIntervalSince(start)) }

        /// waits for the load to end, up to `limit` s; first commit and end times in s, nil if never
        func watch(_ tab: BrowserTab, limit: Double) async -> (commit: Double?, end: Double?) {
            let begun = Date()
            var commit: Double?
            try? await Task.sleep(for: .milliseconds(50))
            while Date().timeIntervalSince(begun) < limit {
                if commit == nil, tab.committedAt > begun { commit = tab.committedAt.timeIntervalSince(begun) }
                if !tab.isLoading, tab.webView.url != nil { return (commit, Date().timeIntervalSince(begun)) }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return (commit, nil)
        }
        func show(_ t: (commit: Double?, end: Double?)) -> String {
            "commit \(t.commit.map { String(format: "%.2f", $0) } ?? "-") end \(t.end.map { String(format: "%.2f", $0) } ?? "STUCK")"
        }

        switch ProcessInfo.processInfo.environment["ARTEMIS_LOADBAR_LAUNCH"] {
        case "seed":
            // a session of these tabs for the next launch to restore
            for url in urls { _ = await watch(manager.newTab(url: url, select: true), limit: 20) }
            manager.saveNow()
            try? await Task.sleep(for: .seconds(2))
            return NSApp.terminate(nil)
        case "restore":
            // each restored tab's first show, as after a relaunch
            for tab in manager.currentSpace.tabs {
                manager.focus(tab)
                let woke = await watch(tab, limit: 40)
                out.append("\(at()) \(tab.pendingURL?.host() ?? tab.url?.host() ?? "-") \(show(woke))")
                if woke.end == nil || (woke.commit ?? 0) > 3 {
                    out.append(contentsOf: (tab.loadTrace?.lines ?? []).suffix(16).map { "        " + $0 })
                }
                flush()
            }
            out.append("done")
            return flush()
        case "stress":
            // the brief's cases on a loopback server, one tab, then twelve at once
            guard
                let server = LiveLoopback(reply: { path, port in
                    func page(_ body: String, _ extra: String = "") -> Data {
                        let bytes = Data("<!doctype html><title>\(path)</title>\(body)".utf8)
                        return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\(extra)Cache-Control: no-store\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n".utf8) + bytes
                    }
                    func head(_ status: String, _ extra: String = "") -> Data {
                        Data("HTTP/1.1 \(status)\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    }
                    switch path {
                    case let isolated where isolated.hasPrefix("/coop"): return page("<h1>isolated</h1>", "Cross-Origin-Opener-Policy: same-origin\r\n")
                    case "/204": return head("204 No Content")
                    case "/r302": return head("302 Found", "Location: /plain/302\r\n")
                    case "/r302x": return head("302 Found", "Location: http://localhost:\(port)/plain/x\r\n")
                    case "/r302coop": return head("302 Found", "Location: /coop/r\r\n")
                    case "/rmeta": return page("<meta http-equiv=refresh content='0;url=/plain/meta'>")
                    case "/rjs": return page("<script>location.replace('/plain/js')</script>")
                    case "/slow":
                        Thread.sleep(forTimeInterval: 3)
                        return page("<h1>slow</h1>")
                    case "/sw": return page("<script>navigator.serviceWorker.register('/sw.js')</script>")
                    case "/sw.js":
                        let js = Data("self.addEventListener('fetch', e => e.respondWith(fetch(e.request)))".utf8)
                        return Data("HTTP/1.1 200 OK\r\nContent-Type: text/javascript\r\nContent-Length: \(js.count)\r\nConnection: close\r\n\r\n".utf8) + js
                    default: return page("<h1>plain</h1>")
                    }
                })
            else { return }
            let origin = "http://127.0.0.1:\(server.port)"
            func go(_ path: String) -> URL { URL(string: path.hasPrefix("http") ? path : origin + path)! }
            /// runs `act`, then waits up to 12 s for the tab's load to end; notes time the tab loaded while WebKit didn't
            func step(_ name: String, _ tab: BrowserTab, _ act: () -> Void) async {
                act()
                let begun = Date()
                var last = begun
                var mismatch = 0.0
                while Date().timeIntervalSince(begun) < 12 {
                    try? await Task.sleep(for: .milliseconds(20))
                    if tab.isLoading, tab.madeWebView?.isLoading != true { mismatch += Date().timeIntervalSince(last) }
                    last = Date()
                    if last.timeIntervalSince(begun) > 0.3, !tab.isLoading, !tab.isFinishingLoad { break }
                }
                let stuck = tab.isLoading
                out.append(
                    "\(at()) \(name): \(stuck ? "STUCK" : String(format: "ended %.2f", last.timeIntervalSince(begun)))"
                        + " on \(tab.url?.path() ?? "-") wk=\(tab.madeWebView?.isLoading == true)"
                        + (mismatch > 0 ? String(format: " MISMATCH %.2f s", mismatch) : ""))
                if stuck || mismatch > 0 { out.append(contentsOf: (tab.loadTrace?.lines ?? []).suffix(12).map { "        " + $0 }) }
                flush()
            }
            let tab = manager.newTab(url: go("/plain/1"), select: true)
            await step("plain", tab) {}
            await step("to isolated", tab) { tab.load(go("/coop/2")) }
            await step("out of isolated", tab) { tab.load(go("/plain/3")) }
            await step("back", tab) { tab.goBack() }
            await step("back again", tab) { tab.goBack() }
            await step("forward", tab) { tab.goForward() }
            await step("forward again", tab) { tab.goForward() }
            await step("isolated", tab) { tab.load(go("/coop/7")) }
            await step("isolated, then 204", tab) { tab.load(go("/204")) }
            await step("isolated page's own 204", tab) { tab.webView.evaluateJavaScript("location.href = '/204'", completionHandler: nil) }
            await step("302", tab) { tab.load(go("/r302")) }
            await step("302 cross-site", tab) { tab.load(go("/r302x")) }
            await step("302 to isolated", tab) { tab.load(go("/r302coop")) }
            await step("meta refresh", tab) { tab.load(go("/rmeta")) }
            await step("js redirect", tab) { tab.load(go("/rjs")) }
            await step("slow, stopped", tab) {
                tab.load(go("/slow"))
                Task { try? await Task.sleep(for: .milliseconds(500)); tab.stopLoading() }
            }
            await step("slow, replaced", tab) {
                tab.load(go("/slow"))
                Task { try? await Task.sleep(for: .milliseconds(300)); tab.load(go("/plain/after")) }
            }
            await step("same-document", tab) {
                tab.webView.evaluateJavaScript("history.pushState({}, '', '/pushed'); location.hash = 'x'", completionHandler: nil)
            }
            await step("service worker", tab) { tab.load(go("/sw")) }
            try? await Task.sleep(for: .seconds(1))
            await step("service worker reload", tab) { tab.reload() }
            await step("isolated again", tab) { tab.load(go("/coop/k")) }
            // SIGKILL, as a crash: `_killWebContentProcess` never tells the delegate, and WebKit drops the next load
            let pid = tab.webView.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0
            await step("process killed", tab) { if pid > 0 { Darwin.kill(pid, SIGKILL) } }
            await step("reload after kill", tab) { tab.reload() }
            manager.close(tab)
            let paths = ["/plain/m", "/coop/m", "/slow", "/r302x"]
            let many = (0..<12).map { n in manager.newTab(url: go(paths[n % 4] + (n % 4 < 2 ? "\(n)" : "")), select: n == 11) }
            for (n, each) in many.enumerated() { await step("tab \(n) of 12", each) {} }
            many.forEach { manager.close($0) }
            server.close()
            out.append("done")
            return flush()
        default: break
        }
        for round in 0..<rounds {
            for url in urls {
                for shown in [true, false] {
                    let tab = manager.newTab(url: url, select: true)
                    let fresh = await watch(tab, limit: 30)
                    try? await Task.sleep(for: .seconds(1))
                    let other = manager.newTab(select: true, opensBar: false)
                    try? await Task.sleep(for: .milliseconds(300))
                    tab.hibernate()
                    try? await Task.sleep(for: .seconds(1))
                    if shown { manager.focus(tab) }
                    tab.activateIfNeeded()
                    let woke = await watch(tab, limit: 30)
                    let line = "\(at()) r\(round) \(url.host() ?? "?") \(shown ? "shown" : "background"): fresh \(show(fresh)) | wake \(show(woke))"
                    out.append(line)
                    if woke.end == nil || (woke.commit ?? 0) > 3 {
                        out.append(contentsOf: (tab.loadTrace?.lines ?? []).suffix(16).map { "        " + $0 })
                    }
                    flush()
                    manager.close(other)
                    manager.close(tab)
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        out.append("done")
        flush()
    }
}
#endif
