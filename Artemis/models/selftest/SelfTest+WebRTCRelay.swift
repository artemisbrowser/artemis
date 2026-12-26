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

        /// `page`: an extension page, on the configuration WebKit makes that extension's popups and options from;
        /// `site`: where that page then sends itself before `js` runs
        func run(_ js: String, page: (WKWebViewConfiguration, URL)? = nil, leaving site: URL? = nil) async -> [String: Any] {
            let configuration = page?.0 ?? WKWebViewConfiguration()
            if page == nil { configuration.userContentController = SharedWebContent.userContentController(for: profile) }
            // the lab turns WebRTC off in extension pages (ExtensionLab.quiet); this copy alone gets it back
            if page != nil { configuration.preferences = WKPreferences() }
            configuration.websiteDataStore = ProfileStore.dataStore(for: profile)
            if configuration.preferences.responds(to: Selector(("_setICECandidateFilteringEnabled:"))) {
                unsafeBitCast(configuration.preferences, to: WKPreferencesICEFilteringSPI.self)
                    ._setICECandidateFilteringEnabled(false)
            }
            let webView = WKWebView(frame: .zero, configuration: configuration)
            if let page { webView.load(URLRequest(url: page.1)) } else {
                webView.loadHTMLString("<p>webrtc", baseURL: URL(string: "http://127.0.0.1/"))
            }
            await settle { !webView.isLoading }
            if let site {
                _ = try? await webView.callAsyncJavaScript("location.href = \"\(site.absoluteString)\"", contentWorld: .page)
                await settle(.seconds(8)) { webView.url?.host() == site.host() && !webView.isLoading }
            }
            let json: String
            do { json = try await webView.callAsyncJavaScript(js, contentWorld: .page) as? String ?? "{}" } catch {
                return ["error": "\(error)"]
            }
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        }
        func gather(
            turnHost: String, refused: [String] = [], page: (WKWebViewConfiguration, URL)? = nil, leaving site: URL? = nil
        ) async -> [String: Any] {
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
                  urls: config.iceServers.flatMap((s) => [].concat(s.urls)), at: location.host });
                """, page: page, leaving: site)
        }

        let probeRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-relayprobe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: probeRoot) }
        try? FileManager.default.createDirectory(at: probeRoot, withIntermediateDirectories: true)
        // MV2: the test drives the page with callAsyncJavaScript, which MV3's page CSP refuses as eval
        let probeManifest: [String: Any] = [
            "manifest_version": 2, "name": "Artemis Relay Probe", "version": "1.0",
            "content_security_policy": "script-src 'self' 'unsafe-eval'; object-src 'self'",
        ]
        try? JSONSerialization.data(withJSONObject: probeManifest).write(to: probeRoot.appendingPathComponent("manifest.json"))
        try? Data("<!doctype html><p>relay probe".utf8).write(to: probeRoot.appendingPathComponent("page.html"))
        let probe = try? await ExtensionManager.shared.installFromDisk(probeRoot)
        defer { if let probe { ExtensionManager.shared.remove(probe) } }
        let wasOn = ExtensionManager.shared.isMasterEnabled
        ExtensionManager.shared.isMasterEnabled = true
        defer { ExtensionManager.shared.isMasterEnabled = wasOn }
        if let probe { ExtensionManager.shared.setEnabled(probe, true) }
        let probeContext = probe?.context(in: profile)
        if let probeContext { await settle { probeContext.isLoaded } }

        let plain = await gather(turnHost: "127.0.0.1")
        let vpn: [String: Any] = [
            "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": Int(gate.port)]],
        ]
        _ = await ExtensionProxyBridge.shared.handle(
            ["artemisCompat": "setting.set", "name": "proxy", "value": vpn], from: "selftest", in: profile)
        let allowed = ExtensionProxyBridge.allowedInIncognito
        ExtensionProxyBridge.allowedInIncognito = { _ in false }
        ExtensionProxyBridge.shared.incognitoAccessChanged()
        let kept = ProfileStore.makePrivate(parent: profile)
        let direct = kept.proxyConfigurations.count + ProfileStore.makePrivate(parent: profile).proxyConfigurations.count
        ExtensionProxyBridge.allowedInIncognito = { _ in true }
        ExtensionProxyBridge.shared.incognitoAccessChanged()
        let through = kept.proxyConfigurations.count + ProfileStore.makePrivate(parent: profile).proxyConfigurations.count
        ExtensionProxyBridge.allowedInIncognito = allowed
        ExtensionProxyBridge.shared.incognitoAccessChanged()
        record(
            "webrtc relay: a VPN's proxy reaches incognito only while the VPN is allowed there",
            direct == 0 && through == 2 && kept.proxyConfigurations.isEmpty && ProfileStore.dataStore(for: profile).proxyConfigurations.count == 1,
            "direct=\(direct) through=\(through) default=\(kept.proxyConfigurations.count)")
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
        let framed = await run("""
            const policy = (w) => { try { return new w.RTCPeerConnection({ iceTransportPolicy: "all" }).getConfiguration().iceTransportPolicy } catch (e) { return e.name } };
            const blank = document.createElement("iframe");
            document.body.append(blank);
            const atOnce = policy(blank.contentWindow);
            const written = document.createElement("iframe");
            written.srcdoc = "<p>frame";
            await new Promise((r) => { written.onload = r; document.body.append(written); });
            await new Promise((r) => setTimeout(r, 300));
            return JSON.stringify({ atOnce, later: policy(blank.contentWindow), srcdoc: policy(written.contentWindow) });
            """)
        var extensionPage: [String: Any] = ["probe": "not loaded"]
        if let probeContext, let made = probeContext.webViewConfiguration {
            extensionPage = await gather(
                turnHost: "turn3.selftest.example", page: (made, probeContext.baseURL.appendingPathComponent("page.html")))
        }
        // a side panel or offscreen document is a web view on this same configuration
        let sites = NoHTTPSProxy()
        var away: [String: Any] = ["probe": "not loaded"]
        if let probeContext, let made = probeContext.pageConfiguration, let port = await sites.start() {
            let through: [String: Any] = [
                "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": Int(port)]],
            ]
            _ = await ExtensionProxyBridge.shared.handle(
                ["artemisCompat": "setting.set", "name": "proxy", "value": through], from: "selftest", in: profile)
            away = await gather(
                turnHost: "turn4.selftest.example", page: (made, probeContext.baseURL.appendingPathComponent("page.html")),
                leaving: URL(string: "http://away.selftest.example/"))
        }
        sites.stop()
        ExtensionProxyBridge.shared.release(owner: "selftest", in: profile)
        let afterRelease = await gather(turnHost: "127.0.0.1")

        let relayedURLs = relayed["urls"] as? [String] ?? []
        record(
            "webrtc relay: under a VPN extension's proxy a page gathers nothing but relays, and its TURN server is reached through the proxy",
            relayed["policy"] as? String == "relay" && (relayed["types"] as? [String] ?? ["?"]).allSatisfy { $0 == "relay" }
                && !relayedURLs.isEmpty && relayedURLs.allSatisfy { $0.hasPrefix("turn:127.0.0.1:") }
                && gate.tunnelHeads.contains { $0.hasPrefix("CONNECT turn.selftest.example:3478 ") }
                && gate.tunnelHeads.contains { $0.hasPrefix("CONNECT turn.selftest.example:443 ") },
            "\(relayed) | \(gate.tunnelHeads.map { $0.prefix(50) })")
        record(
            "webrtc relay: a frame the page makes, blank or written, gets no unhooked WebRTC to gather with",
            ["atOnce", "later", "srcdoc"].allSatisfy { framed[$0] as? String == "relay" }, "\(framed)")
        record(
            "webrtc relay: an extension's own pages, and any site framed in them, gather nothing but relays under a VPN extension's proxy",
            extensionPage["policy"] as? String == "relay"
                && (extensionPage["types"] as? [String] ?? ["?"]).allSatisfy { $0 == "relay" }
                && gate.tunnelHeads.contains { $0.hasPrefix("CONNECT turn3.selftest.example:3478 ") },
            "\(extensionPage)")
        record(
            "webrtc relay: an extension page can't send itself to a website: it stays on its own page, fetching nothing, and gathers only through the VPN",
            (away["at"] as? String)?.lowercased() == probeContext?.baseURL.host()?.lowercased()
                && away["policy"] as? String == "relay"
                && (away["types"] as? [String] ?? ["?"]).allSatisfy { $0 == "relay" }
                && !sites.asked.contains("away.selftest.example:80") && sites.asked.contains("turn4.selftest.example:3478"),
            "\(away) | \(sites.asked)")
        record(
            "webrtc relay: TURN servers on loopback, private or local-network addresses or names, or on low ports, get no tunnel",
            relayedURLs.count == 2 && !gate.tunnelHeads.contains { head in refused.contains { head.contains($0) } },
            "\(relayedURLs)")
        record(
            "webrtc relay: a tunnel carries nothing but TURN, so a page can't use it for anything else",
            (probed["port"] as? String ?? "").isEmpty == false && !gate.tunnelHeads.contains { $0.contains("turn2.selftest.example") },
            "\(probed) | \(gate.tunnelHeads.map { $0.prefix(50) })")
        record(
            "webrtc relay: without a proxy a page's WebRTC keeps its own servers and policy",
            plain["policy"] as? String == "all" && (plain["types"] as? [String] ?? []).contains("host")
                && (plain["urls"] as? [String] ?? []).contains("stun:127.0.0.1:9")
                && afterRelease["policy"] as? String == "all",
            "\(plain) | \(afterRelease)")
    }
}
#endif
