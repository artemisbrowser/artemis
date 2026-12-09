// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import WebKit

/// with filtering off no mDNS name is registered for host candidates: registering one asks for Local Network
@objc private protocol WKPreferencesICEFilteringSPI {
    func _setICECandidateFilteringEnabled(_ enabled: Bool)
}

extension SelfTest {
    static func testWebRTCRelay() async {
        guard let gate = LiveLoopback(reply: { _, _ in Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n".utf8) })
        else { return record("webrtc relay: the proxy stand-in starts", false) }
        defer { gate.close() }
        let profile = Profile.defaultID

        func run(_ js: String) async -> [String: Any] {
            let configuration = WKWebViewConfiguration()
            configuration.userContentController = SharedWebContent.userContentController(for: profile)
            configuration.websiteDataStore = ProfileStore.dataStore(for: profile)
            if configuration.preferences.responds(to: Selector(("_setICECandidateFilteringEnabled:"))) {
                unsafeBitCast(configuration.preferences, to: WKPreferencesICEFilteringSPI.self)
                    ._setICECandidateFilteringEnabled(false)
            }
            let webView = WKWebView(frame: .zero, configuration: configuration)
            webView.loadHTMLString("<p>webrtc", baseURL: URL(string: "http://127.0.0.1/"))
            await settle { !webView.isLoading }
            let json = (try? await webView.callAsyncJavaScript(js, contentWorld: .page)) as? String ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        }
        func gather(turnHost: String, refused: [String] = []) async -> [String: Any] {
            let extra = refused.map { "\"turn:\($0)\"" }.joined(separator: ", ")
            return await run("""
                const pc = new RTCPeerConnection({ iceServers: [
                  { urls: "stun:127.0.0.1:9" },
                  { urls: ["turn:\(turnHost):3478?transport=udp", "turns:\(turnHost):443", \(extra)], username: "u", credential: "p" },
                ] });
                pc.createDataChannel("probe");
                const types = new Set();
                const done = new Promise((r) => {
                  pc.onicecandidate = (e) => e.candidate ? types.add(e.candidate.type) : r();
                  setTimeout(r, 3000);
                });
                await pc.setLocalDescription(await pc.createOffer());
                await done;
                const config = pc.getConfiguration();
                pc.close();
                return JSON.stringify({ types: [...types], policy: config.iceTransportPolicy,
                  urls: config.iceServers.flatMap((s) => [].concat(s.urls)) });
                """)
        }

        let plain = await gather(turnHost: "127.0.0.1")
        let vpn: [String: Any] = [
            "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": Int(gate.port)]],
        ]
        _ = await ExtensionProxyBridge.shared.handle(
            ["artemisCompat": "setting.set", "name": "proxy", "value": vpn], from: "selftest", in: profile)
        let refused = ["127.0.0.1:22", "10.0.0.1:3478", "[::ffff:10.0.0.1]:3478", "localhost:3478", "turn.example:25"]
        let relayed = await gather(turnHost: "turn.selftest.example", refused: refused)
        let probed = await run("""
            const pc = new RTCPeerConnection({ iceServers: [{ urls: "turn:turn2.selftest.example:3478", username: "u", credential: "p" }] });
            await new Promise((r) => setTimeout(r, 500));
            const url = [].concat(pc.getConfiguration().iceServers.flatMap((s) => s.urls))[0] || "";
            const port = (/:(\\d+)\\?/.exec(url) || [])[1];
            if (port) await fetch("http://127.0.0.1:" + port + "/", { signal: AbortSignal.timeout(1500) }).catch(() => {});
            await new Promise((r) => setTimeout(r, 1000));
            pc.close();
            return JSON.stringify({ port: port || "" });
            """)
        ExtensionProxyBridge.shared.release(owner: "selftest", in: profile)
        let afterRelease = await gather(turnHost: "127.0.0.1")

        let relayedURLs = relayed["urls"] as? [String] ?? []
        record(
            "webrtc relay: under a VPN extension's proxy a page gathers nothing but relays, and its TURN server is reached through the proxy",
            relayed["policy"] as? String == "relay" && (relayed["types"] as? [String] ?? ["?"]).allSatisfy { $0 == "relay" }
                && !relayedURLs.isEmpty && relayedURLs.allSatisfy { $0.hasPrefix("turn:127.0.0.1:") }
                && gate.heads.contains { $0.hasPrefix("CONNECT turn.selftest.example:3478 ") }
                && gate.heads.contains { $0.hasPrefix("CONNECT turn.selftest.example:443 ") },
            "\(relayed) | \(gate.heads.map { $0.prefix(50) })")
        record(
            "webrtc relay: TURN servers on loopback, private or local-network addresses or names, or on low ports, get no tunnel",
            relayedURLs.count == 2 && !gate.heads.contains { head in refused.contains { head.contains($0) } },
            "\(relayedURLs)")
        record(
            "webrtc relay: a tunnel carries nothing but TURN, so a page can't use it for anything else",
            (probed["port"] as? String ?? "").isEmpty == false && !gate.heads.contains { $0.contains("turn2.selftest.example") },
            "\(probed) | \(gate.heads.map { $0.prefix(50) })")
        record(
            "webrtc relay: without a proxy a page's WebRTC keeps its own servers and policy",
            plain["policy"] as? String == "all" && (plain["types"] as? [String] ?? []).contains("host")
                && (plain["urls"] as? [String] ?? []).contains("stun:127.0.0.1:9")
                && afterRelease["policy"] as? String == "all",
            "\(plain) | \(afterRelease)")
    }
}
#endif
