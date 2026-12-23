// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// CodeMirror from the Boosts add-on in a web view of its own: nothing stored, nothing fetched, and
/// only the add-on's verified script runs in it
@MainActor
final class BoostEditorHost: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private static let handler = "boostEditor"
    private static let page =
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>html, body { height: 100%; margin: 0; background: transparent } .cm-editor { outline: none !important }</style>
        """

    let webView: WKWebView
    private let language: String
    private var isReady = false
    private var isClosed = false
    /// what the editor holds, as it last said or was last told
    private(set) var text: String
    var changed: (String) -> Void = { _ in }

    /// `language` is "css" or "javascript"
    init(source: String, language: String, text: String) {
        self.language = language
        self.text = text
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: source + "\nBoostEditor.mount(\(Self.literal(language)), document.body)",
                injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: Self.handler)
        webView.navigationDelegate = self
        webView.uiDelegate = MediaRefusal.shared
        webView.setSPIValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    /// detaches the script message handler and delegates, and closes the underlying WebContent process
    func close() {
        guard !isClosed else { return }
        isClosed = true
        isReady = false
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handler)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        let closeSelector = Selector(("_close"))
        if webView.responds(to: closeSelector) {
            webView.perform(closeSelector)
        }
    }

    func set(_ new: String) {
        guard !isClosed, new != text || !isReady else { return }
        text = new
        push()
    }

    private func push() {
        guard isReady, !isClosed else { return }
        webView.evaluateJavaScript("BoostEditor.set(\(Self.literal(language)), \(Self.literal(text)))")
    }

    private static func literal(_ value: String) -> String {
        String(decoding: (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isClosed else { return }
        isReady = true
        push()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.scheme == "about" ? .allow : .cancel
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], body["lang"] as? String == language,
            let new = body["text"] as? String, new != text
        else { return }
        text = new
        changed(new)
    }
}

struct BoostCodeEditor: NSViewRepresentable {
    /// the add-on's editor bundle, nil when its file no longer matches the manifest
    static var source: String? { Addons.data(.boosts, "editor.js").map { String(decoding: $0, as: UTF8.self) } }

    let source: String
    let language: String
    @Binding var text: String

    func makeCoordinator() -> BoostEditorHost { BoostEditorHost(source: source, language: language, text: text) }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.webView }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.changed = { text = $0 }
        context.coordinator.set(text)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: BoostEditorHost) { coordinator.close() }
}
