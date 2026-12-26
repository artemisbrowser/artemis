// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

/// a service worker's WebSocket, run natively on a compat port of its own: WebKit deadlocks the
/// extension's process when its service worker constructs one
@MainActor
final class ExtensionSocket: NSObject, URLSessionWebSocketDelegate {
    private let port: WKWebExtension.MessagePort
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    /// the close the worker asked for, which URLSession reports as a cancelled task
    private var asked: [String: Any]?

    /// nil for a url that is no WebSocket's; cookies ride only to a site the extension can reach
    init?(_ message: [String: Any], on port: WKWebExtension.MessagePort, for context: WKWebExtensionContext) {
        guard let raw = message["url"] as? String, let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
            let profile = ExtensionAPIBridge.profile(of: context)
        else { return nil }
        self.port = port
        super.init()
        var request = URLRequest(url: url)
        let protocols = (message["protocols"] as? [String]) ?? []
        if !protocols.isEmpty {
            request.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }
        let base = context.baseURL
        request.setValue("\(base.scheme ?? "")://\(base.host() ?? "")", forHTTPHeaderField: "Origin")
        request.httpShouldHandleCookies = false
        var page = URLComponents(url: url, resolvingAgainstBaseURL: false)
        page?.scheme = scheme == "wss" ? "https" : "http"
        let reachable = page?.url.flatMap { context.hasAccess(to: $0) ? $0 : nil }

        port.messageHandler = { [weak self] message, _ in
            guard let self, let message = message as? [String: Any] else { return }
            if let text = message["text"] as? String {
                self.task?.send(.string(text)) { _ in }
            } else if let data = (message["base64"] as? String).flatMap({ Data(base64Encoded: $0) }) {
                self.task?.send(.data(data)) { _ in }
            } else if let close = message["close"] as? [String: Any] {
                let code = close["code"] as? Int ?? 1000, reason = close["reason"] as? String ?? ""
                self.asked = ["socket": "close", "code": code, "reason": reason, "clean": true]
                self.task?.cancel(
                    with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure,
                    reason: reason.data(using: .utf8))
            }
        }
        // the handler holds the socket for as long as the port lives
        port.disconnectHandler = { _ in self.finish(nil) }

        Task {
            if let reachable, let cookies = await ExtensionProxyBridge.cookieHeader(for: reachable, in: profile) {
                request.setValue(cookies, forHTTPHeaderField: "Cookie")
            }
            guard !port.isDisconnected, !ProfileStore.isDeleted(profile) else { return }
            let session = URLSession(
                configuration: ExtensionProxyBridge.sessionConfiguration(in: profile), delegate: self,
                delegateQueue: .main)
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = 64 << 20
            self.session = session
            self.task = task
            task.resume()
            self.receive()
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, case .success(let message) = result else { return }
                switch message {
                case .string(let text): self.tell(["socket": "message", "text": text])
                case .data(let data): self.tell(["socket": "message", "base64": data.base64EncodedString()])
                @unknown default: break
                }
                self.receive()
            }
        }
    }

    private func tell(_ event: [String: Any]) {
        if !port.isDisconnected { port.sendMessage(event, completionHandler: nil) }
    }

    /// tells the worker how the socket ended, once, and lets go of the session
    private func finish(_ event: [String: Any]?) {
        guard let session else { return }
        self.session = nil
        if let event { tell(event) }
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session.invalidateAndCancel()
        port.messageHandler = nil
        port.disconnectHandler = nil
        if !port.isDisconnected { port.disconnect() }
    }

    nonisolated func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in self.tell(["socket": "open", "protocol": `protocol` ?? ""]) }
    }

    nonisolated func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        let reason = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        Task { @MainActor in
            self.finish(["socket": "close", "code": closeCode.rawValue, "reason": reason, "clean": true])
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            self.finish(self.asked ?? ["socket": "close", "code": 1006, "reason": "", "clean": false])
        }
    }
}
