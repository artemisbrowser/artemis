// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import JavaScriptCore
import Network
import WebKit

extension SelfTest {
    /// the SameSite fetch bridge: its answer follows the jar, its fetches share a connection,
    /// and a burst of fetches to one host asks once
    static func recordFetchBridge() async {
        let bridge = ExtensionProxyBridge.shared
        let store = WKWebsiteDataStore.default().httpCookieStore
        func asks(_ url: String) async -> Bool {
            await bridge.handle(["artemisCompat": "fetch.needsBridge", "url": url], from: "selftest", in: Profile.defaultID)[
                "bridge"] as? Bool == true
        }
        func cookie(_ domain: String, _ path: String, _ policy: HTTPCookieStringPolicy?) -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: domain, .path: path, .name: "bridgeask", .value: "1", .expires: Date().addingTimeInterval(600),
            ]
            if let policy { properties[.sameSitePolicy] = policy.rawValue }
            return HTTPCookie(properties: properties)!
        }
        let deep = cookie("a.bridgeask.example", "/deep/", .sameSiteLax)
        let parent = cookie(".bridgeask.example", "/", .sameSiteStrict)
        let unrestricted = cookie("open.bridgeopen.example", "/", nil)
        let notices = CookieNotices(store)
        var answers = [await asks("https://a.bridgeask.example/")], atOnce: [Bool] = [], lags: [String] = []
        // asked at once after the write, then again once the jar's change notice is in
        func step(_ url: String, _ write: () async -> Void) async {
            let before = notices.count
            await write()
            let written = ContinuousClock.now
            atOnce.append(await asks(url))
            await settle(.seconds(2)) { notices.count > before }
            lags.append(notices.count > before ? String(Int(written.duration(to: notices.last) / .milliseconds(1))) : "none")
            answers.append(await asks(url))
        }
        await step("https://a.bridgeask.example/") { await store.setCookie(deep) }
        await step("https://a.bridgeask.example/") { await store.deleteCookie(deep) }
        await step("https://b.bridgeask.example/x") {
            await store.setCookie(parent)
            await store.setCookie(unrestricted)
        }
        for url in ["https://notbridgeask.example/", "https://open.bridgeopen.example/"] { answers.append(await asks(url)) }
        await store.deleteCookie(parent)
        await store.deleteCookie(unrestricted)
        record("compat: the fetch bridge's answer follows a Lax or Strict cookie set or removed once the jar reports it, by host whatever the cookie's path",
            answers == [false, true, false, true, false, false],
            "\(answers); asked at once \(atOnce); notice after the write in \(lags) ms")

        let server = CountingServer()
        if let port = await server.start(),
            let context = await throwawayContext(["host_permissions": ["http://127.0.0.1/*"]])
        {
            var statuses: [Int] = []
            for path in ["a", "b"] {
                let reply = await ExtensionProxyBridge.performBridgedFetch(
                    ["url": "http://127.0.0.1:\(port)/\(path)"], for: context, in: Profile.defaultID)
                statuses.append(reply["status"] as? Int ?? 0)
            }
            server.stop()
            record("compat: two bridged fetches to one server share its connection",
                statuses == [200, 200] && server.connections == 1, "statuses \(statuses), connections \(server.connections)")
            let bridge = ExtensionProxyBridge.shared
            let made = bridge.hasBridgeSession(of: context.uniqueIdentifier, in: Profile.defaultID)
            bridge.release(owner: context.uniqueIdentifier, in: Profile.defaultID)
            let kept = bridge.hasBridgeSession(of: context.uniqueIdentifier, in: Profile.defaultID)
            record("compat: an extension gone from a profile leaves no bridged-fetch session behind",
                made && !kept, "session after its fetches \(made), after it went \(kept)")
        } else {
            record("compat: two bridged fetches to one server share its connection", false, "no local server")
        }

        let burst = JSContext()!
        burst.evaluateScript("""
            globalThis.asks = 0;
            globalThis.Request = class { constructor(input, init) { this.url = String(input); this.method = "GET";
                this.credentials = (init && init.credentials) || "same-origin"; } clone() { return this; } };
            if (typeof URL === "undefined") globalThis.URL = class { constructor(url) { this.host = url.split("/")[2]; } };
            globalThis.fetch = (input) => Promise.resolve("plain");
            globalThis.chrome = { runtime: { getManifest: () => ({}), sendNativeMessage: (id, message) => {
                if (message.artemisCompat === "fetch.needsBridge") asks++;
                return Promise.resolve({ bridge: false });
            } } };
            """)
        burst.evaluateScript(ExtensionCompat.compatJS)
        burst.evaluateScript("""
            Promise.all(["a", "b", "c", "d", "e", "f", "g", "h"].map((path) => fetch("https://burst.example/" + path)))
              .then((replies) => fetch("https://burst.example/later")
                .then((later) => fetch("https://omit.example/", { credentials: "omit" })
                  .then((omitted) => { globalThis.out = asks + " " + replies.join(",") + " " + later + " " + omitted; })));
            """)
        let out = burst.evaluateScript("String(globalThis.out)").toString() ?? ""
        record("compat: eight fetches at once to one host ask the bridge once, and a fetch that omits credentials never asks",
            out == "1 plain,plain,plain,plain,plain,plain,plain,plain plain plain", out + " " + (burst.exception?.toString() ?? ""))

        let wire = JSContext()!
        wire.evaluateScript("""
            globalThis.slow = 0;
            globalThis.atob = (s) => { slow++; let t = ""; for (const c of Uint8Array.fromBase64(s)) t += String.fromCharCode(c); return t; };
            globalThis.btoa = (s) => { slow++; const b = new Uint8Array(s.length);
                for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i); return b.toBase64(); };
            globalThis.body = new Uint8Array(2621441).map((_, i) => (i * 31) & 255);
            body.set([0xff, 0xc3, 0x28]);
            globalThis.Request = class { constructor(input, init) { this.url = String(input); this.method = (init && init.method) || "GET";
                this.credentials = "same-origin"; this.body = init && init.body; this.headers = new Map(); }
                clone() { return this; } arrayBuffer() { return Promise.resolve(this.body.buffer); } };
            globalThis.Response = class { constructor(bytes, init) { this.bytes = bytes; this.status = init.status; } };
            if (typeof URL === "undefined") globalThis.URL = class { constructor(url) { this.host = url.split("/")[2]; } };
            globalThis.fetch = (input) => Promise.resolve("plain");
            globalThis.chrome = { runtime: { getManifest: () => ({}), sendNativeMessage: (id, message) => Promise.resolve(
                message.artemisCompat === "fetch.needsBridge" ? { bridge: true }
                : message.artemisCompat === "fetch.perform" ? { status: 200, bodyBase64: message.bodyBase64 } : {}) } };
            """)
        wire.evaluateScript(ExtensionCompat.compatJS)
        wire.evaluateScript("""
            fetch("https://wire.example/echo", { method: "POST", body }).then((reply) => {
                const back = reply.bytes;
                globalThis.out = slow + " " + !!(back && back.length === body.length && back.every((b, i) => b === body[i]));
            }, (error) => { globalThis.out = "threw " + error; });
            """)
        let echoed = wire.evaluateScript("String(globalThis.out)").toString() ?? ""
        record("compat: a bridged fetch's 2.5 MB body, not valid UTF-8, goes and comes back byte for byte without atob or btoa",
            echoed == "0 true", "atob/btoa calls, intact: " + echoed + " " + (wire.exception?.toString() ?? ""))

        let asked = ["compat.js": ExtensionCompat.compatJS, "compat-content.js": ExtensionCompat.contentJS]
            .mapValues { $0.contains("\"trace.enabled\"") }
        record("compat: only extension pages ask whether tracing is on; content scripts, which can't ask, carry no such call",
            asked == ["compat.js": true, "compat-content.js": false], "\(asked)")
    }
}

/// counts a jar's change notices, with when the last came
private final class CookieNotices: NSObject, WKHTTPCookieStoreObserver {
    private(set) var count = 0
    private(set) var last = ContinuousClock.now

    init(_ store: WKHTTPCookieStore) {
        super.init()
        store.add(self)
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        count += 1
        last = .now
    }
}

/// an HTTP/1.1 server on 127.0.0.1 that answers every request "ok" on a connection it keeps open
final class CountingServer {
    var status = "200 OK"
    /// everything received, in order
    private(set) var received = ""
    private var listener: NWListener?
    private(set) var connections = 0

    func start() async -> UInt16? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                self.connections += 1
                connection.start(queue: .main)
                self.serve(connection)
            }
        }
        return await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled: continuation.resume(returning: nil)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener?.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
            MainActor.assumeIsolated {
                guard let data, !data.isEmpty, error == nil else { return connection.cancel() }
                self.received += String(decoding: data, as: UTF8.self)
                connection.send(
                    content: Data("HTTP/1.1 \(self.status)\r\nContent-Length: 2\r\nContent-Type: text/plain\r\n\r\nok".utf8),
                    completion: .contentProcessed { _ in })
                if !done { self.serve(connection) }
            }
        }
    }
}
#endif
