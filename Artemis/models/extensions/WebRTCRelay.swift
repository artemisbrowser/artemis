// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Network
import WebKit

/// Chrome's `disable_non_proxied_udp` for a profile whose VPN extension has a proxy on: pages' WebRTC
/// goes relay-only, and their TURN servers are reached through loopback tunnels that dial out via that
/// proxy. WebKit's WebRTC sockets ignore `proxyConfigurations`, so without this a page sees the real IP
final class WebRTCRelay: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = WebRTCRelay()

    /// unguessable per launch, so a page can't read "VPN on" off the handler's presence
    private let handlerName = "r" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var active: Set<UUID> = []
    private var tunnels: [UUID: [String: Tunnel]] = [:]
    /// pages that asked for a profile's tunnels; with none left alive the tunnels close
    private var requesters: [UUID: NSHashTable<WKWebView>] = [:]
    private var sweeping = false
    private static let tunnelsPerProfile = 32
    private static let idleLimit = Duration.seconds(180)
    private static let io = DispatchQueue(label: "WebRTCRelay")

    private final class Tunnel {
        let listener: NWListener
        let port: Task<UInt16?, Never>
        var open = 0
        var idleSince = ContinuousClock.now

        init(listener: NWListener, port: Task<UInt16?, Never>) {
            self.listener = listener
            self.port = port
        }
    }

    /// the hook goes into every controller; it stays inert unless its handler is there at document start
    func install(into controller: WKUserContentController) {
        controller.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        if let owner = SharedWebContent.owner(of: controller), active.contains(owner.profile) {
            controller.addScriptMessageHandler(self, contentWorld: .page, name: handlerName)
        }
    }

    /// a profile's pages and its incognito ones pick this up from their next load
    func setActive(_ on: Bool, in profile: UUID) {
        guard on != active.contains(profile) else { return }
        if on {
            active.insert(profile)
        } else {
            active.remove(profile)
            close(profile)
        }
        for controller in SharedWebContent.all where SharedWebContent.owner(of: controller)?.profile == profile {
            if on {
                controller.addScriptMessageHandler(self, contentWorld: .page, name: handlerName)
            } else {
                controller.removeScriptMessageHandler(forName: handlerName, contentWorld: .page)
            }
        }
    }

    /// body: TURN targets as "host:port", "tls:" first for turns; reply: target → loopback port
    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let webView = message.webView, let targets = message.body as? [String] else { return replyHandler(nil, "off") }
        let profile = ProfileStore.proxyProfile(of: webView.configuration.websiteDataStore)
        guard active.contains(profile) else { return replyHandler(nil, "off") }
        let pages = requesters[profile] ?? .weakObjects()
        pages.add(webView)
        requesters[profile] = pages
        Task {
            var ports: [String: Int] = [:]
            for target in Set(targets.prefix(Self.tunnelsPerProfile)) {
                if let port = await port(for: target, in: profile) { ports[target] = Int(port) }
            }
            replyHandler(ports, nil)
        }
    }

    private func port(for target: String, in profile: UUID) async -> UInt16? {
        if let tunnel = tunnels[profile]?[target] {
            tunnel.idleSince = .now
            return await tunnel.port.value
        }
        guard (tunnels[profile]?.count ?? 0) < Self.tunnelsPerProfile, Self.parse(target) != nil else { return nil }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        listener.newConnectionHandler = { [weak self] inbound in
            MainActor.assumeIsolated { self?.accept(inbound, to: target, in: profile) }
        }
        let port = Task {
            await withCheckedContinuation { continuation in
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
        tunnels[profile, default: [:]][target] = Tunnel(listener: listener, port: port)
        sweepWhileOpen()
        return await port.value
    }

    /// never direct: without the profile's proxy, or a live page that asked, the connection is dropped.
    /// the first bytes must be a STUN header, so a tunnel carries TURN and nothing else
    private func accept(_ inbound: NWConnection, to target: String, in profile: UUID) {
        guard active.contains(profile), let tunnel = tunnels[profile]?[target], let parsed = Self.parse(target),
            requesters[profile]?.allObjects.isEmpty == false,
            let proxy = ExtensionProxyBridge.shared.activeProxy(in: profile)
        else { return inbound.cancel() }
        let parameters = parsed.tls ? NWParameters(tls: .init()) : .tcp
        let privacy = NWParameters.PrivacyContext(description: "webrtc relay")
        privacy.proxyConfigurations = [proxy.config]
        parameters.setPrivacyContext(privacy)
        tunnel.open += 1
        inbound.stateUpdateHandler = { state in
            guard case .cancelled = state else { return }
            Task { @MainActor in WebRTCRelay.shared.closed(target, in: profile) }
        }
        inbound.start(queue: Self.io)
        inbound.receive(minimumIncompleteLength: 20, maximumLength: 20) { header, _, _, _ in
            guard let header, header.count == 20, (header.first ?? 0xFF) < 0x40,
                header.dropFirst(4).prefix(4).elementsEqual([0x21, 0x12, 0xA4, 0x42])
            else { return inbound.cancel() }
            let outbound = NWConnection(to: parsed.endpoint, using: parameters)
            outbound.stateUpdateHandler = { state in
                switch state {
                case .waiting, .failed: outbound.cancel(); inbound.cancel()
                default: return
                }
            }
            outbound.start(queue: Self.io)
            outbound.send(content: header, completion: .idempotent)
            Self.pipe(inbound, to: outbound)
            Self.pipe(outbound, to: inbound)
        }
    }

    private func closed(_ target: String, in profile: UUID) {
        guard let tunnel = tunnels[profile]?[target] else { return }
        tunnel.open -= 1
        tunnel.idleSince = .now
    }

    private func close(_ profile: UUID) {
        tunnels.removeValue(forKey: profile)?.values.forEach { $0.listener.cancel() }
        requesters[profile] = nil
    }

    /// a tunnel with no connections closes once idle, or at once when no page that asked is alive
    private func sweepWhileOpen() {
        guard !sweeping else { return }
        sweeping = true
        Task {
            while !tunnels.isEmpty {
                try? await Task.sleep(for: .seconds(30))
                for (profile, byTarget) in tunnels {
                    let pagesGone = requesters[profile]?.allObjects.isEmpty ?? true
                    for (target, tunnel) in byTarget
                    where tunnel.open == 0 && (pagesGone || tunnel.idleSince.duration(to: .now) > Self.idleLimit) {
                        tunnel.listener.cancel()
                        tunnels[profile]?[target] = nil
                    }
                    if tunnels[profile]?.isEmpty == true { close(profile) }
                }
            }
            sweeping = false
        }
    }

    private nonisolated static func pipe(_ from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
            let finished = isComplete || error != nil
            guard let data, !data.isEmpty else {
                if finished { from.cancel(); to.cancel() } else { pipe(from, to: to) }
                return
            }
            to.send(content: data, completion: .contentProcessed { sendError in
                if finished || sendError != nil { from.cancel(); to.cancel() } else { pipe(from, to: to) }
            })
        }
    }

    /// only public TURN servers: no private, loopback or local-network address or name the proxy could resolve
    /// to its own side, and no well-known port below 1024 other than 80 and 443
    private static func parse(_ target: String) -> (endpoint: NWEndpoint, tls: Bool)? {
        let tls = target.hasPrefix("tls:")
        let hostPort = target.dropFirst(tls ? 4 : 0)
        guard hostPort.count < 300, let colon = hostPort.lastIndex(of: ":"),
            let port = UInt16(hostPort[hostPort.index(after: colon)...]), port == 80 || port == 443 || port >= 1024
        else { return nil }
        let host = hostPort[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host.contains(":") {
            guard let v6 = IPv6Address(host), isPublic(v6: Array(v6.rawValue)) else { return nil }
        } else if host.split(separator: ".").count == 4, host.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard let v4 = IPv4Address(host), isPublic(v4: Array(v4.rawValue)) else { return nil }
        } else {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count > 1, let tld = labels.last, tld.first?.isLetter == true,
                !["localhost", "local", "internal", "arpa", "lan", "home"].contains(tld),
                labels.allSatisfy({ (1..<64).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } })
            else { return nil }
        }
        return (.hostPort(host: .init(host), port: .init(rawValue: port)!), tls)
    }

    private static func isPublic(v4 b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (224..., _), (100, 64...127), (172, 16...31), (198, 18...19):
            false
        default: true
        }
    }

    /// v4-mapped and NAT64 addresses are judged by the v4 address inside
    private static func isPublic(v6 b: [UInt8]) -> Bool {
        if b.prefix(12).elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF])
            || b.prefix(12).elementsEqual([0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0])
        {
            return isPublic(v4: Array(b.suffix(4)))
        }
        return !b.prefix(12).allSatisfy { $0 == 0 } && b[0] & 0xFE != 0xFC && !(b[0] == 0xFE && b[1] >= 0x80) && b[0] != 0xFF
    }

    /// the native constructor and setters never see a non-relay policy or a server outside the tunnels.
    /// gathering starts at setLocalDescription, which waits for the tunnelled servers
    private var script: String {
        """
        (() => {
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
          const Native = window.RTCPeerConnection;
          if (!handler || !Native) return;
          const post = handler.postMessage.bind(handler);
          const proto = Native.prototype;
          const nativeSetConfiguration = proto.setConfiguration;
          const nativeSetLocalDescription = proto.setLocalDescription;
          const ready = new WeakMap();
          const relayOnly = (config, iceServers) => Object.assign({}, config, { iceServers, iceTransportPolicy: "relay" });
          const tunnelled = async (config) => {
            const servers = [];
            for (const server of (config && config.iceServers) || []) {
              for (const url of [].concat(server.urls || server.url || [])) {
                const m = /^(turns?):(\\[[^\\]]+\\]|[^:?]+)(?::(\\d+))?/i.exec(String(url));
                if (!m) continue;
                const tls = m[1].toLowerCase() === "turns";
                const target = (tls ? "tls:" : "") + m[2] + ":" + (m[3] || (tls ? 5349 : 3478));
                servers.push({ target, username: server.username, credential: server.credential });
              }
            }
            const ports = servers.length ? await post(servers.map((s) => s.target)) : {};
            const seen = new Set();
            const iceServers = [];
            for (const s of servers) {
              const key = s.target + "\\n" + s.username;
              if (!ports[s.target] || seen.has(key)) continue;
              seen.add(key);
              iceServers.push({ urls: "turn:127.0.0.1:" + ports[s.target] + "?transport=tcp", username: s.username, credential: s.credential });
            }
            return relayOnly(config, iceServers);
          };
          const configure = (pc, config) => {
            ready.set(pc, tunnelled(config).then((c) => nativeSetConfiguration.call(pc, c)).catch(() => {}));
          };
          const RTCPeerConnection = new Proxy(Native, {
            construct(target, args, newTarget) {
              const pc = Reflect.construct(target, [relayOnly(args[0], [])].concat(args.slice(1)),
                newTarget === RTCPeerConnection ? target : newTarget);
              configure(pc, args[0]);
              return pc;
            },
          });
          Object.defineProperty(proto, "constructor", { value: RTCPeerConnection, writable: true, configurable: true });
          proto.setConfiguration = function setConfiguration(config) {
            nativeSetConfiguration.call(this, relayOnly(config, []));
            configure(this, config);
          };
          proto.setLocalDescription = async function setLocalDescription(...args) {
            await ready.get(this);
            return nativeSetLocalDescription.apply(this, args);
          };
          window.RTCPeerConnection = RTCPeerConnection;
        })();
        """
    }
}
